--  SPARK Gold implementation of HTTP2_Webserver.Server (SPARK_Mode => On).
--  Drives HTTP2.Connection via Server_Core so raw request headers flow into
--  rate limiting and zero-allocation structured JSON access logging while
--  preserving exact HTTP2_Router semantics and two-phase GOAWAY SIGTERM drain.

with Ada.Unchecked_Deallocation;
with Interfaces.C;
with HTTP2.Frames;
with HTTP2.Connection;
with HTTP2_Router.Health;
with HTTP_Client.Types;
with Rate_Limiter.Types;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.POSIX;
with HTTP2_Webserver.PG_Driver;
with HTTP2_Webserver.HTTP_Client_Driver;
with HTTP2_Webserver.Server_Logic;
with HTTP2_Webserver.Server_Core;

package body HTTP2_Webserver.Server
  with SPARK_Mode => On
is
   use Interfaces;
   use HTTP2_Webserver.Config;
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use HTTP2_Webserver.Server_Logic;
   use HTTP2_Webserver.Server_Core;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Types.UInt24;
   use type HTTP2.Connection.Connection_State;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Dispatch.Match_Outcome;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;
   use type POSIX.FD_Type;

   subtype HTTP_Conn_Index is Positive range 1 .. Max_HTTP_Connections;

   type Field_List_Access is access HTTP2.HPACK.Field_List;
   type Field_List_Access_Array is
     array (Session_Slot_Index) of Field_List_Access;
   type Slot_Ctx_Array is array (Session_Slot_Index) of Stream_Context;
   type Slot_Time_Ms_Array is array (Session_Slot_Index) of Unsigned_64;

   type HTTP_Conn_Slot is record
      Core             : HTTP_Conn_Core;
      FD               : POSIX.FD_Type           := POSIX.Invalid_FD;
      Slot_Fields      : Field_List_Access_Array := [others => null];
      Slot_Ctx         : Slot_Ctx_Array          := [others => Empty_Context];
      Slot_Started_Ms  : Slot_Time_Ms_Array      := [others => 0];
      Last_Activity_Ms : Unsigned_64             := 0;
   end record;

   type HTTP_Conn_Access is access HTTP_Conn_Slot;
   type HTTP_Conn_Array is array (HTTP_Conn_Index) of HTTP_Conn_Access;

   type Server_State is record
      Cfg           : Runtime_Config := Default_Runtime_Config;
      Table         : HTTP2_Router.Dispatch.Route_Table :=
        HTTP2_Router.Dispatch.Empty_Route_Table;
      Limiter       : App.Client_Rate_Table.Rate_Table;
      Listen_FD     : POSIX.FD_Type := POSIX.Invalid_FD;
      Sig_FD        : POSIX.FD_Type := POSIX.Invalid_FD;
      Conns         : HTTP_Conn_Array := [others => null];
      PG            : PG_Driver.Driver_Access := null;
      Out_HTTP      : HTTP_Client_Driver.Driver_Access := null;
      Shutting_Down : Boolean := False;
      Deadline_Ms   : Unsigned_64 := 0;
      Scratch_Body  : HTTP2.Types.Octet_Array
        (1 .. Max_Inbound_Body_Bytes) := [others => 0];
      Scratch_Resp  : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Scratch_PG    : PG_Wire.Types.Octet_Array (1 .. Max_DB_Query_Bytes)
        := [others => 0];
      Scratch_Out   : HTTP2.Types.Octet_Array
        (1 .. Max_Outbound_HTTP_Body_Bytes) := [others => 0];
      Scratch_Next  : Next_Action := Default_Next_Action;
   end record;

   type Server_Access is access Server_State;

   procedure Free_Field_List is new Ada.Unchecked_Deallocation
     (Object => HTTP2.HPACK.Field_List, Name => Field_List_Access);

   procedure Free_HTTP_Conn is new Ada.Unchecked_Deallocation
     (Object => HTTP_Conn_Slot, Name => HTTP_Conn_Access);

   procedure Free_Server_State is new Ada.Unchecked_Deallocation
     (Object => Server_State, Name => Server_Access);

   function Conn_Slot_Valid (C : HTTP_Conn_Slot) return Boolean is
     (Conn_Core_Valid (C.Core)
      and then (if C.Core.Active then C.FD >= 0
                else C.FD = POSIX.Invalid_FD))
     with Ghost;

   function Server_State_Valid (Srv : Server_State) return Boolean is
     (PG_Driver.Driver_Valid (Srv.PG)
      and then HTTP_Client_Driver.Driver_Valid (Srv.Out_HTTP)
      and then App.Client_Rate_Table.Table_Invariant (Srv.Limiter)
      and then (for all I in Srv.Conns'Range =>
                  Srv.Conns (I) = null
                  or else Conn_Slot_Valid (Srv.Conns (I).all)))
     with Ghost;

   procedure Reset_Slot_With_Shell
     (C    : in out HTTP_Conn_Slot;
      Slot : Session_Slot_Index)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C)
                  and then C.Core.Active = C.Core.Active'Old
                  and then C.FD = C.FD'Old;

   procedure Emit_Access_Log
     (Meta         : App.Request_Metadata;
      Started_Ms   : Unsigned_64;
      Status       : Natural;
      Bytes_Sent   : Unsigned_64;
      Rate_Limited : Boolean := False;
      Retry_After  : Natural := 0)
     with Post => True;

   procedure Initialize_HTTP_Conn (C : in out HTTP_Conn_Slot)
     with Pre  => C.FD = POSIX.Invalid_FD,
          Post => Conn_Slot_Valid (C) and then not C.Core.Active;

   procedure Mint_Root_Trace (Ctx : out Traceparent.Trace_Context)
     with Post => True;

   procedure Notify_Response_Emit
     (SID             : HTTP2.Types.Non_Zero_Stream_ID;
      Method          : HTTP2_Router.Types.HTTP_Method;
      Path            : HTTP2_Router.Types.Bounded_Path;
      HTTP_Status     : HTTP2_Router.Types.HTTP_Status_Code;
      Bytes_Sent      : Unsigned_64;
      Short_Circuited : Boolean := False)
     with Post => True;

   procedure Flush_Pending_Responses (C : in out HTTP_Conn_Slot)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Handle_Headers_Event
     (Table      : HTTP2_Router.Dispatch.Route_Table;
      Timeout_Ms : Positive;
      C          : in out HTTP_Conn_Slot;
      Evt        : HTTP2.Connection.Inbound_Event)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Stream_Data_Payload
     (Slot_Core   : in out Stream_Slot_Core;
      Slot_Fields : access constant HTTP2.HPACK.Field_List;
      Slot_Ctx    : in out Stream_Context;
      Rx_Buf      : Rx_Buffer;
      Evt         : HTTP2.Connection.Inbound_Event;
      Pay_End     : Rx_Len_Type)
     with Post => True;

   procedure Handle_Data_Event
     (C       : in out HTTP_Conn_Slot;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
     with Pre  => Conn_Slot_Valid (C) and then Pay_End <= C.Core.Rx_Len,
          Post => Conn_Slot_Valid (C);

   procedure Apply_Slot_Reset_Core
     (C           : in out HTTP_Conn_Slot;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      Was_Found   : out Boolean;
      Cancel_DB   : out Boolean;
      Abort_Tx    : out Boolean;
      Cancel_HTTP : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Handle_Stream_Reset_Event
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null;

   procedure Dispatch_Inbound_Event
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Hdr      : HTTP2.Frames.Frame_Header;
      Evt      : HTTP2.Connection.Inbound_Event;
      Pay_End  : Rx_Len_Type)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null
                  and then Pay_End <= Srv.Conns (Conn_Idx).Core.Rx_Len,
          Post => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null;

   procedure Process_Buffered_Frames
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null;

   procedure Feed_Bytes
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null
                  and then Consumed <= Input'Length;

   function Active_HTTP_Count (Srv : Server_State) return Natural
     with Post => Active_HTTP_Count'Result <= Max_HTTP_Connections;

   procedure Flush_HTTP_Tx
     (C  : in out HTTP_Conn_Slot;
      OK : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Close_HTTP_Conn
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Send_Buffered
     (C        : in out HTTP_Conn_Slot;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Start_Streaming
     (C           : in out HTTP_Conn_Slot;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      HTTP_Status : HTTP2_Router.Types.HTTP_Status_Code;
      Headers     : HTTP2.HPACK.Field_List;
      Stream_Tag  : Interfaces.Unsigned_32;
      Head_Only   : Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Mark_Slot_Pending_DB
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Submit_DB_Action_To_Driver
     (PG        : PG_Driver.Driver_Access;
      Conn_Idx  : HTTP_Conn_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Next_Act  : Next_Action;
      PG_Buf    : PG_Wire.Types.Octet_Array;
      Q_Len     : Natural;
      Head_Only : Boolean;
      Rem_Ms    : Natural;
      Accepted  : out Boolean)
     with Pre  => PG_Driver.Driver_Valid (PG)
                  and then Q_Len <= PG_Buf'Length,
          Post => PG_Driver.Driver_Valid (PG);

   procedure Invoke_DB_Unavailable_Reply
     (C         : in out HTTP_Conn_Slot;
      Slot_Idx  : Session_Slot_Index;
      Q_Tag     : Interfaces.Unsigned_32;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Finish_DB_Action_On_Conn
     (C         : in out HTTP_Conn_Slot;
      Slot_Idx  : Session_Slot_Index;
      Accepted  : Boolean;
      Q_Tag     : Interfaces.Unsigned_32;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array;
      Done      : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Advance_Slot_Step
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index;
      Kind     : Action_Kind;
      Allowed  : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Execute_DB_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      Slot_Idx  : Session_Slot_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Head_Only : Boolean;
      Done      : out Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then (if not Done then Srv.Conns (Conn_Idx) /= null);

   procedure Execute_HTTP_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      Slot_Idx  : Session_Slot_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Meta      : App.Request_Metadata;
      Head_Only : Boolean;
      Done      : out Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then (if not Done then Srv.Conns (Conn_Idx) /= null);

   procedure Execute_Step_Limit_Response
     (Srv        : in out Server_State;
      Conn_Idx   : HTTP_Conn_Index;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_Ms : Unsigned_64;
      Head_Only  : Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Execute_Respond_Action
     (Srv        : in out Server_State;
      Conn_Idx   : HTTP_Conn_Index;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_Ms : Unsigned_64)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Execute_Stream_Response_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Head_Only : Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Execute_Next_Action
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Dispatch_Matched_Request
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index;
      Body_Len : Inbound_Body_Len_Type;
      Overflow : Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Cancel_Slot_Downstreams
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null;

   procedure Reset_And_Flush_Expired_Slot
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Send_OK  : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Expire_Stream_Slot
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Check_Stream_Deadlines (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Earliest_Stream_Deadline_Rem_Ms
     (Srv     : Server_State;
      Now_Ms  : Unsigned_64;
      Has_DL  : out Boolean;
      Best_Ms : out Natural);

   procedure Drain_Pending_Requests
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Deliver_DB_Replies (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Deliver_HTTP_Replies (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Accept_Pending_Clients (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Flush_Conn_Responses_And_Tx
     (C       : in out HTTP_Conn_Slot;
      Send_OK : out Boolean)
     with Pre  => Conn_Slot_Valid (C),
          Post => Conn_Slot_Valid (C);

   procedure Handle_HTTP_Write_Ready
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Closed   : out Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Srv.Conns (Conn_Idx) /= null,
          Post => Server_State_Valid (Srv);

   procedure Finalize_HTTP_Close
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Process_Read_Chunk
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Read_Buf : HTTP2.Types.Octet_Array;
      N_Read   : Positive;
      Closed   : out Boolean)
     with Pre  => Server_State_Valid (Srv)
                  and then Read_Buf'First = 1
                  and then N_Read <= Read_Buf'Length,
          Post => Server_State_Valid (Srv);

   procedure Handle_HTTP_Read_Loop
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Pump_Buffered_HTTP_Steps
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Handle_HTTP_IO
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Revents  : Interfaces.C.short)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Begin_Graceful_Shutdown (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   function All_Drained (Srv : Server_State) return Boolean
     with Pre => Server_State_Valid (Srv);

   Max_Poll_FDs : constant Positive :=
     2 + Max_HTTP_Connections + Max_PG_Servers
     + Max_Outbound_HTTP_Requests + 48;

   subtype Poll_FD_Table is POSIX.Poll_FD_Array (1 .. Max_Poll_FDs);
   subtype Poll_Map_Table is HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);

   procedure Run_Maintenance_Tick (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Build_Poll_Set
     (Srv        : in out Server_State;
      FDs        : out Poll_FD_Table;
      HTTP_Map   : out Poll_Map_Table;
      PG_Map     : out Poll_Map_Table;
      Out_Map    : out Poll_Map_Table;
      Count      : out Natural;
      Sig_Pos    : out Natural;
      Listen_Pos : out Natural;
      HTTP_First : out Natural;
      HTTP_Last  : out Natural;
      PG_First   : out Natural;
      PG_Last    : out Natural;
      Out_First  : out Natural;
      Out_Last   : out Natural)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv)
                  and then Count <= Max_Poll_FDs
                  and then (HTTP_Last < HTTP_First
                            or else (HTTP_First >= 1
                                     and then HTTP_Last <= Max_Poll_FDs))
                  and then (PG_Last < PG_First
                            or else (PG_First >= 1
                                     and then PG_Last <= Max_Poll_FDs))
                  and then (Out_Last < Out_First
                            or else (Out_First >= 1
                                     and then Out_Last <= Max_Poll_FDs));

   procedure Dispatch_Poll_Events
     (Srv        : in out Server_State;
      FDs        : Poll_FD_Table;
      HTTP_Map   : Poll_Map_Table;
      PG_Map     : Poll_Map_Table;
      Out_Map    : Poll_Map_Table;
      Sig_Pos    : Natural;
      Listen_Pos : Natural;
      HTTP_First : Natural;
      HTTP_Last  : Natural;
      PG_First   : Natural;
      PG_Last    : Natural;
      Out_First  : Natural;
      Out_Last   : Natural)
     with Pre  => Server_State_Valid (Srv)
                  and then (HTTP_Last < HTTP_First
                            or else (HTTP_First >= 1
                                     and then HTTP_Last <= Max_Poll_FDs))
                  and then (PG_Last < PG_First
                            or else (PG_First >= 1
                                     and then PG_Last <= Max_Poll_FDs))
                  and then (Out_Last < Out_First
                            or else (Out_First >= 1
                                     and then Out_Last <= Max_Poll_FDs)),
          Post => Server_State_Valid (Srv);

   procedure Shutdown_All_Conns (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Run_Event_Loop (Srv : in out Server_State)
     with Pre  => Server_State_Valid (Srv),
          Post => Server_State_Valid (Srv);

   procedure Free_All_Server_Memory (Srv : in out Server_Access)
     with Post => Srv = null;

   procedure Reset_Slot_With_Shell
     (C    : in out HTTP_Conn_Slot;
      Slot : Session_Slot_Index)
   is
   begin
      Reset_Stream_Slot (C.Core.Slots (Slot));
      C.Slot_Ctx (Slot)        := Empty_Context;
      C.Slot_Started_Ms (Slot) := 0;
   end Reset_Slot_With_Shell;

   procedure Emit_Access_Log
     (Meta         : App.Request_Metadata;
      Started_Ms   : Unsigned_64;
      Status       : Natural;
      Bytes_Sent   : Unsigned_64;
      Rate_Limited : Boolean := False;
      Retry_After  : Natural := 0)
   is
      Now_Ms : constant Unsigned_64 :=
        Unsigned_64 (POSIX.Current_Monotonic_Ms);
      Lat_Ms : constant Unsigned_64 :=
        (if Now_Ms > Started_Ms then Now_Ms - Started_Ms else 0);
      Sec    : Integer_64;
      Ms     : Natural;
      Item   : Logger.Access_Log_Entry;
   begin
      POSIX.Current_Wall_Time (Sec, Ms);
      Build_Access_Log_Entry
        (Meta         => Meta,
         Unix_Seconds => Sec,
         Millis       => Ms,
         Latency_Ms   => Lat_Ms,
         Status       => Status,
         Bytes_Sent   => Bytes_Sent,
         Rate_Limited => Rate_Limited,
         Retry_After  => Retry_After,
         Entry_Item   => Item);
      Logger.Log_Access (Item);
   end Emit_Access_Log;

   procedure Initialize_HTTP_Conn (C : in out HTTP_Conn_Slot) is
      Init_OK : Boolean;
   begin
      Initialize_Conn_Core (C.Core, Init_OK);
      pragma Unreferenced (Init_OK);
      C.Core.Active := False;
      for I in Session_Slot_Index loop
         C.Slot_Ctx (I)        := Empty_Context;
         C.Slot_Started_Ms (I) := 0;
      end loop;
   end Initialize_HTTP_Conn;

   procedure Mint_Root_Trace (Ctx : out Traceparent.Trace_Context) is
      Rand_Raw    : PG_Wire.Types.Octet_Array (1 .. 24);
      Trace_Bytes : Traceparent.Trace_ID_Bytes := [others => 0];
      Span_Bytes  : Traceparent.Span_ID_Bytes  := [others => 0];
      Rand_OK     : Boolean;
   begin
      POSIX.Read_Random_Bytes (Rand_Raw, Rand_OK);
      if Rand_OK then
         for I in 1 .. Traceparent.Trace_ID_Bytes_Len loop
            Trace_Bytes (I) := HTTP2.Types.Octet (Rand_Raw (I));
         end loop;
         for I in 1 .. Traceparent.Span_ID_Bytes_Len loop
            Span_Bytes (I) := HTTP2.Types.Octet (Rand_Raw (16 + I));
         end loop;
      else
         declare
            Now_Ms : constant Unsigned_64 :=
              Unsigned_64 (POSIX.Current_Monotonic_Ms);
         begin
            for I in 0 .. 7 loop
               Trace_Bytes (16 - I) :=
                 HTTP2.Types.Octet (Shift_Right (Now_Ms, I * 8) and 16#FF#);
               Span_Bytes (8 - I) :=
                 HTTP2.Types.Octet
                   ((Shift_Right (Now_Ms, I * 8) xor 16#A5#) and 16#FF#);
            end loop;
         end;
      end if;
      Traceparent.Make_Root
        (Trace_Bytes, Span_Bytes, Traceparent.Flag_Sampled, Ctx);
   end Mint_Root_Trace;

   procedure Notify_Response_Emit
     (SID             : HTTP2.Types.Non_Zero_Stream_ID;
      Method          : HTTP2_Router.Types.HTTP_Method;
      Path            : HTTP2_Router.Types.Bounded_Path;
      HTTP_Status     : HTTP2_Router.Types.HTTP_Status_Code;
      Bytes_Sent      : Unsigned_64;
      Short_Circuited : Boolean := False)
   is
      Resp : constant Bookend_Response_Info :=
        (Stream_ID       => SID,
         Method          => Method,
         Path            => Path,
         HTTP_Status     => HTTP_Status,
         Bytes_Sent      => Bytes_Sent,
         Short_Circuited => Short_Circuited);
   begin
      On_Response_Emit (Resp);
   end Notify_Response_Emit;

   procedure Flush_Pending_Responses (C : in out HTTP_Conn_Slot) is
      Need_Refill : Boolean;
      Sent_Any    : Boolean;
      Completed   : Boolean;
      Reset_Now   : Boolean;
   begin
      Flush_Buffered_Responses (C.Core);
      if C.Core.Conn.State = HTTP2.Connection.Closed then
         return;
      end if;

      for I in Session_Slot_Index loop
         pragma Loop_Invariant (Conn_Slot_Valid (C));
         exit when C.Core.Conn.State = HTTP2.Connection.Closed;
         if C.Core.Slots (I).Phase = Slot_Streaming_Response then
            for Pump_Iter in 1 .. 8 loop
               pragma Loop_Invariant (Conn_Slot_Valid (C));
               exit when C.Core.Conn.State = HTTP2.Connection.Closed;
               exit when C.Core.Slots (I).Phase /= Slot_Streaming_Response;

               Step_Streaming_Slot
                 (C.Core, I, Need_Refill, Sent_Any, Completed, Reset_Now);
               if Need_Refill then
                  declare
                     Prod_Len  : Natural;
                     Prod_Done : Boolean;
                  begin
                     On_Stream_Chunk
                       (Stream_Tag => C.Core.Slots (I).Stream_Tag,
                        Ctx        => C.Slot_Ctx (I),
                        Chunk_Buf  => C.Core.Slots (I).Resp_Buf,
                        Chunk_Len  => Prod_Len,
                        Done       => Prod_Done);
                     if Prod_Len > C.Core.Slots (I).Resp_Buf'Length then
                        Prod_Len := C.Core.Slots (I).Resp_Buf'Length;
                     end if;
                     C.Core.Slots (I).Resp_Len  := Prod_Len;
                     C.Core.Slots (I).Resp_Sent := 0;
                     if Prod_Len = 0 and then not Prod_Done then
                        C.Core.Slots (I).Stream_EOF := True;
                     else
                        C.Core.Slots (I).Stream_EOF := Prod_Done;
                     end if;
                  end;
                  Step_Streaming_Slot
                    (C.Core, I, Need_Refill, Sent_Any, Completed, Reset_Now);
               end if;

               if Sent_Any then
                  C.Last_Activity_Ms :=
                    Unsigned_64 (POSIX.Current_Monotonic_Ms);
               end if;

               if Completed then
                  Emit_Access_Log
                    (C.Core.Slots (I).Meta,
                     C.Slot_Started_Ms (I),
                     Natural (C.Core.Slots (I).Stream_Status),
                     C.Core.Slots (I).Stream_Bytes_Sent);
                  Notify_Response_Emit
                    (C.Core.Slots (I).ID,
                     C.Core.Slots (I).Head.Method,
                     C.Core.Slots (I).Head.Path,
                     C.Core.Slots (I).Stream_Status,
                     C.Core.Slots (I).Stream_Bytes_Sent);
               end if;

               if Reset_Now then
                  Reset_Slot_With_Shell (C, I);
                  exit;
               end if;

               exit when not Sent_Any and then not Need_Refill;
               exit when Tx_Buf_Cap - C.Core.Tx_Len <
                 HTTP2.Connection.Max_Outbound_Buffer_Size;
            end loop;
         end if;
      end loop;
   end Flush_Pending_Responses;

   procedure Handle_Headers_Event
     (Table      : HTTP2_Router.Dispatch.Route_Table;
      Timeout_Ms : Positive;
      C          : in out HTTP_Conn_Slot;
      Evt        : HTTP2.Connection.Inbound_Event)
   is
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : Boolean;
      Allocated : Boolean;
      Slot      : Session_Slot_Index;
      Head      : HTTP2_Router.Types.Request_Head;
      Meta      : App.Request_Metadata;
      M         : HTTP2_Router.Dispatch.Match_Result;
      Now_Ms    : Unsigned_64;
   begin
      if Evt.Stream = HTTP2.Types.Connection_Stream_ID then
         return;
      end if;
      SID := HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream);

      Find_Slot (C.Core.Slots, SID, Found, Slot);
      if not Found then
         HTTP2_Router.Types.Extract_Request_Head (Evt.Fields, Head);
         App.Extract_Request_Metadata (Evt.Fields, Meta);
         if not Meta.Has_Traceparent then
            Mint_Root_Trace (Meta.Traceparent_Ctx);
            Meta.Has_Traceparent := True;
         end if;
         HTTP2_Router.Dispatch.Match_Request_Head (Table, Head, M);
         Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Init_New_Stream_Slot
           (C          => C.Core,
            SID        => SID,
            Head       => Head,
            Meta       => Meta,
            Match      => M,
            End_Stream => Evt.End_Stream,
            Now_Ms     => Now_Ms,
            Timeout_Ms => Timeout_Ms,
            Allocated  => Allocated,
            Slot       => Slot);
         if not Allocated then
            return;
         end if;
         if C.Slot_Fields (Slot) = null then
            C.Slot_Fields (Slot) := new HTTP2.HPACK.Field_List;
         end if;
         C.Slot_Fields (Slot).Count     := Evt.Fields.Count;
         C.Slot_Fields (Slot).Arena_Len := Evt.Fields.Arena_Len;
         for I in 1 .. Evt.Fields.Count loop
            C.Slot_Fields (Slot).Spans (I) := Evt.Fields.Spans (I);
         end loop;
         for I in 1 .. Evt.Fields.Arena_Len loop
            C.Slot_Fields (Slot).Arena (I) := Evt.Fields.Arena (I);
         end loop;
         C.Slot_Started_Ms (Slot) := Now_Ms;
         C.Slot_Ctx (Slot)        := Empty_Context;
      else
         if Evt.End_Stream
           and then C.Core.Slots (Slot).Phase = Slot_Receiving_Body
         then
            if Should_Stream_Inbound
                 (Enable_Inbound_Streaming, C.Core.Slots (Slot).Match)
              and then not C.Core.Slots (Slot).Inbound_Aborted
            then
               declare
                  Aborted : Boolean;
               begin
                  On_Request_Chunk
                    (Match        => C.Core.Slots (Slot).Match,
                     Head         => C.Core.Slots (Slot).Head,
                     Req_Headers  =>
                       (if C.Slot_Fields (Slot) /= null
                        then C.Slot_Fields (Slot).all
                        else HTTP2.HPACK.Empty_Field_List),
                     Chunk        =>
                       C.Core.Slots (Slot).Body_Buf
                         (1 .. C.Core.Slots (Slot).Body_Len),
                     Is_Final     => True,
                     Ctx          => C.Slot_Ctx (Slot),
                     Abort_Stream => Aborted);
                  C.Core.Slots (Slot).Streamed_Inbound := True;
                  C.Core.Slots (Slot).Body_Len         := 0;
                  if Aborted then
                     C.Core.Slots (Slot).Inbound_Aborted := True;
                     C.Core.Slots (Slot).Body_Overflowed := True;
                  end if;
               end;
            end if;
            C.Core.Slots (Slot).Phase := Slot_Pending_App;
         end if;
      end if;
   end Handle_Headers_Event;

   procedure Stream_Data_Payload
     (Slot_Core   : in out Stream_Slot_Core;
      Slot_Fields : access constant HTTP2.HPACK.Field_List;
      Slot_Ctx    : in out Stream_Context;
      Rx_Buf      : Rx_Buffer;
      Evt         : HTTP2.Connection.Inbound_Event;
      Pay_End     : Rx_Len_Type)
   is
   begin
      if Evt.Data_Length > 0 and then not Slot_Core.Inbound_Aborted then
         declare
            Data_Start : constant Natural :=
              HTTP2.Types.Frame_Header_Size
              + Natural (Evt.Data_Offset) + 1;
            Data_Len   : constant Natural := Natural (Evt.Data_Length);
            Pay_Off    : Natural := 0;
            B_Len      : Natural := Slot_Core.Body_Len;
            Flush_Now  : Boolean;
            Aborted    : Boolean;
         begin
            if Data_Len <= Pay_End
              and then Data_Start - 1 <= Pay_End - Data_Len
            then
               while Pay_Off < Data_Len
                 and then not Slot_Core.Inbound_Aborted
               loop
                  pragma Loop_Invariant (B_Len <= Max_Inbound_Body_Bytes);
                  Step_Streaming_Data
                    (Buf            => Slot_Core.Body_Buf,
                     Body_Len       => B_Len,
                     Slot_Cap       => Max_Inbound_Body_Bytes,
                     Payload        => Rx_Buf
                       (Data_Start .. Data_Start + Data_Len - 1),
                     Payload_Offset => Pay_Off,
                     Flush_Needed   => Flush_Now);
                  Slot_Core.Body_Len := B_Len;
                  if Flush_Now then
                     On_Request_Chunk
                       (Match        => Slot_Core.Match,
                        Head         => Slot_Core.Head,
                        Req_Headers  =>
                          (if Slot_Fields /= null
                           then Slot_Fields.all
                           else HTTP2.HPACK.Empty_Field_List),
                        Chunk        => Slot_Core.Body_Buf (1 .. B_Len),
                        Is_Final     => False,
                        Ctx          => Slot_Ctx,
                        Abort_Stream => Aborted);
                     Slot_Core.Streamed_Inbound := True;
                     B_Len                      := 0;
                     Slot_Core.Body_Len         := 0;
                     if Aborted then
                        Slot_Core.Inbound_Aborted := True;
                        Slot_Core.Body_Overflowed := True;
                     end if;
                  end if;
               end loop;
            end if;
         end;
      end if;

      if Evt.End_Stream and then not Slot_Core.Inbound_Aborted then
         declare
            Aborted : Boolean;
         begin
            On_Request_Chunk
              (Match        => Slot_Core.Match,
               Head         => Slot_Core.Head,
               Req_Headers  =>
                 (if Slot_Fields /= null
                  then Slot_Fields.all
                  else HTTP2.HPACK.Empty_Field_List),
               Chunk        => Slot_Core.Body_Buf (1 .. Slot_Core.Body_Len),
               Is_Final     => True,
               Ctx          => Slot_Ctx,
               Abort_Stream => Aborted);
            Slot_Core.Streamed_Inbound := True;
            Slot_Core.Body_Len         := 0;
            if Aborted then
               Slot_Core.Inbound_Aborted := True;
               Slot_Core.Body_Overflowed := True;
            end if;
         end;
      end if;

      if Evt.End_Stream and then Slot_Core.Phase = Slot_Receiving_Body then
         Slot_Core.Phase := Slot_Pending_App;
      end if;
   end Stream_Data_Payload;

   procedure Handle_Data_Event
     (C       : in out HTTP_Conn_Slot;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      A_Found : Boolean;
      A_Slot  : Session_Slot_Index;
      SID     : HTTP2.Types.Non_Zero_Stream_ID;
   begin
      if Evt.Stream = HTTP2.Types.Connection_Stream_ID then
         return;
      end if;
      SID := HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream);

      Apply_Data_Window_Updates (C.Core, SID, Hdr.Length, Evt.End_Stream);

      Find_Slot (C.Core.Slots, SID, A_Found, A_Slot);
      if not A_Found then
         return;
      end if;

      if C.Core.Slots (A_Slot).Phase = Slot_Receiving_Body
        and then Should_Stream_Inbound
                   (Enable_Inbound_Streaming, C.Core.Slots (A_Slot).Match)
      then
         Stream_Data_Payload
           (Slot_Core   => C.Core.Slots (A_Slot),
            Slot_Fields => C.Slot_Fields (A_Slot),
            Slot_Ctx    => C.Slot_Ctx (A_Slot),
            Rx_Buf      => C.Core.Rx_Buf,
            Evt         => Evt,
            Pay_End     => Pay_End);
      else
         Apply_Buffered_Data_Frame (C.Core, A_Slot, Evt, Pay_End);
      end if;
   end Handle_Data_Event;

   procedure Apply_Slot_Reset_Core
     (C           : in out HTTP_Conn_Slot;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      Was_Found   : out Boolean;
      Cancel_DB   : out Boolean;
      Abort_Tx    : out Boolean;
      Cancel_HTTP : out Boolean)
   is
      Reset_Slot : Session_Slot_Index;
   begin
      Apply_Stream_Reset_Or_Error
        (C.Core, SID, Was_Found, Cancel_DB,
         Abort_Tx, Cancel_HTTP, Reset_Slot);
      if Was_Found then
         C.Slot_Ctx (Reset_Slot)        := Empty_Context;
         C.Slot_Started_Ms (Reset_Slot) := 0;
      end if;
   end Apply_Slot_Reset_Core;

   procedure Handle_Stream_Reset_Event
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Was_Found   : Boolean;
      Cancel_DB   : Boolean;
      Abort_Tx    : Boolean;
      Cancel_HTTP : Boolean;
   begin
      Apply_Slot_Reset_Core
        (Srv.Conns (Conn_Idx).all, SID, Was_Found,
         Cancel_DB, Abort_Tx, Cancel_HTTP);
      if Was_Found then
         if Cancel_DB then
            PG_Driver.Cancel_For_Stream (Srv.PG, Conn_Idx, SID);
         elsif Abort_Tx then
            PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
         end if;
         if Cancel_HTTP then
            HTTP_Client_Driver.Cancel_For_Stream
              (Srv.Out_HTTP, Conn_Idx, SID);
         end if;
      end if;
   end Handle_Stream_Reset_Event;

   procedure Dispatch_Inbound_Event
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Hdr      : HTTP2.Frames.Frame_Header;
      Evt      : HTTP2.Connection.Inbound_Event;
      Pay_End  : Rx_Len_Type)
   is
   begin
      case Evt.Kind is
         when HTTP2.Connection.Event_Headers_Received =>
            Handle_Headers_Event
              (Srv.Table, Srv.Cfg.Request_Timeout_Ms,
               Srv.Conns (Conn_Idx).all, Evt);

         when HTTP2.Connection.Event_Data_Received =>
            Handle_Data_Event
              (Srv.Conns (Conn_Idx).all, Hdr, Evt, Pay_End);

         when HTTP2.Connection.Event_RST_Stream_Received
            | HTTP2.Connection.Event_Stream_Error =>
            if Evt.Stream /= HTTP2.Types.Connection_Stream_ID then
               Handle_Stream_Reset_Event
                 (Srv, Conn_Idx, HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream));
            end if;

         when HTTP2.Connection.Event_GoAway_Received =>
            Srv.Conns (Conn_Idx).Core.Peer_GoAway := True;

         when HTTP2.Connection.Event_Connection_Error =>
            Apply_Connection_Error
              (Srv.Conns (Conn_Idx).Core, Evt.Status.Conn_Err_Code);

         when HTTP2.Connection.Event_None
            | HTTP2.Connection.Event_Settings_Received
            | HTTP2.Connection.Event_Settings_Ack
            | HTTP2.Connection.Event_Ping_Received
            | HTTP2.Connection.Event_Ping_Ack
            | HTTP2.Connection.Event_Push_Promise_Received
            | HTTP2.Connection.Event_Window_Update_Received =>
            null;
      end case;
   end Dispatch_Inbound_Event;

   procedure Process_Buffered_Frames
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
      Has_Frame : Boolean;
      Hdr       : HTTP2.Frames.Frame_Header;
      Evt       : HTTP2.Connection.Inbound_Event;
      Total_Len : Rx_Len_Type;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         pragma Loop_Invariant (Srv.Conns (Conn_Idx) /= null);
         Pop_Next_Frame
           (Srv.Conns (Conn_Idx).Core, Has_Frame, Hdr, Evt, Total_Len);
         exit when not Has_Frame;
         Dispatch_Inbound_Event (Srv, Conn_Idx, Hdr, Evt, Total_Len);
         Consume_Rx_Frame (Srv.Conns (Conn_Idx).Core, Total_Len);
      end loop;
   end Process_Buffered_Frames;

   procedure Feed_Bytes
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural)
   is
   begin
      Append_Rx_Bytes (Srv.Conns (Conn_Idx).Core, Input, Consumed);

      if not Srv.Conns (Conn_Idx).Core.Preface_Done then
         Check_Preface (Srv.Conns (Conn_Idx).Core);
      end if;

      if Srv.Conns (Conn_Idx).Core.Preface_Done
        and then not Srv.Conns (Conn_Idx).Core.Should_Close
      then
         Process_Buffered_Frames (Srv, Conn_Idx);
         Flush_Pending_Responses (Srv.Conns (Conn_Idx).all);
      end if;
   end Feed_Bytes;

   function Active_HTTP_Count (Srv : Server_State) return Natural is
      Cnt : Natural := 0;
   begin
      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Cnt <= I - 1);
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Active_HTTP_Count;

   procedure Flush_HTTP_Tx
     (C  : in out HTTP_Conn_Slot;
      OK : out Boolean)
   is
      Written : Natural;
      WBlock  : Boolean;
      Step_OK : Boolean;
   begin
      OK := True;
      Pull_Outbound (C.Core);
      while C.FD >= 0 and then C.Core.Tx_Len > 0 loop
         pragma Loop_Invariant (Conn_Slot_Valid (C));
         POSIX.Write_Non_Blocking
           (C.FD, C.Core.Tx_Buf, C.Core.Tx_Len, Written, WBlock, Step_OK);
         if not Step_OK then
            OK := False;
            return;
         end if;
         exit when WBlock or else Written = 0;
         Consume_Tx_Bytes (C.Core, Written);
         C.Last_Activity_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Pull_Outbound (C.Core);
      end loop;
   end Flush_HTTP_Tx;

   procedure Close_HTTP_Conn
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
   begin
      if Srv.Conns (Conn_Idx) = null
        or else not Srv.Conns (Conn_Idx).Core.Active
      then
         return;
      end if;

      PG_Driver.Cancel_For_HTTP_Connection (Srv.PG, Conn_Idx);
      HTTP_Client_Driver.Cancel_For_HTTP_Connection (Srv.Out_HTTP, Conn_Idx);
      Srv.Conns (Conn_Idx).Core.Pending_DB   := 0;
      Srv.Conns (Conn_Idx).Core.Pending_HTTP := 0;

      for I in Session_Slot_Index loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         pragma Loop_Invariant (Srv.Conns (Conn_Idx) /= null);
         Reset_Slot_With_Shell (Srv.Conns (Conn_Idx).all, I);
      end loop;

      if Srv.Conns (Conn_Idx).FD /= POSIX.Invalid_FD then
         POSIX.Shutdown_Write (Srv.Conns (Conn_Idx).FD);
         POSIX.Close_FD (Srv.Conns (Conn_Idx).FD);
      end if;

      Srv.Conns (Conn_Idx).Core.Active         := False;
      Srv.Conns (Conn_Idx).Core.Tx_Len         := 0;
      Srv.Conns (Conn_Idx).Core.Peer_IP_Len    := 0;
      Srv.Conns (Conn_Idx).Core.GoAway_Queued  := False;
      Srv.Conns (Conn_Idx).Core.Close_After_Tx := False;
   end Close_HTTP_Conn;

   procedure Send_Buffered
     (C        : in out HTTP_Conn_Slot;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural)
   is
      Safe_Len   : constant Natural :=
        Natural'Min
          (Body_Len,
           Natural'Min
             (Body_Buf'Length, HTTP2_Router.Types.Max_Response_Body_Size));
      Reset_Ctx  : Boolean;
      Reset_Slot : Session_Slot_Index;
   begin
      Queue_Buffered_Response
        (C.Core, SID, Headers, Body_Buf, Safe_Len, Reset_Ctx, Reset_Slot);
      if Reset_Ctx then
         C.Slot_Ctx (Reset_Slot) := Empty_Context;
      end if;
   end Send_Buffered;

   procedure Start_Streaming
     (C           : in out HTTP_Conn_Slot;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      HTTP_Status : HTTP2_Router.Types.HTTP_Status_Code;
      Headers     : HTTP2.HPACK.Field_List;
      Stream_Tag  : Interfaces.Unsigned_32;
      Head_Only   : Boolean)
   is
      Slot_Found     : Boolean;
      Slot_Used      : Session_Slot_Index;
      Completed_Head : Boolean;
   begin
      Start_Streaming_Response
        (C.Core, SID, HTTP_Status, Headers, Stream_Tag, Head_Only,
         Slot_Found, Slot_Used, Completed_Head);
      if not Slot_Found then
         return;
      end if;
      if Completed_Head then
         Emit_Access_Log
           (C.Core.Slots (Slot_Used).Meta, C.Slot_Started_Ms (Slot_Used),
            Natural (HTTP_Status), 0);
         Notify_Response_Emit
           (SID, C.Core.Slots (Slot_Used).Head.Method,
            C.Core.Slots (Slot_Used).Head.Path, HTTP_Status, 0);
         Reset_Slot_With_Shell (C, Slot_Used);
         return;
      end if;
      Flush_Pending_Responses (C);
      Pull_Outbound (C.Core);
   end Start_Streaming;

   procedure Mark_Slot_Pending_DB
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index)
   is
   begin
      C.Core.Slots (Slot_Idx).Pending_DB := True;
      C.Core.Pending_DB := Inc_Pending (C.Core.Pending_DB);
   end Mark_Slot_Pending_DB;

   procedure Submit_DB_Action_To_Driver
     (PG        : PG_Driver.Driver_Access;
      Conn_Idx  : HTTP_Conn_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Next_Act  : Next_Action;
      PG_Buf    : PG_Wire.Types.Octet_Array;
      Q_Len     : Natural;
      Head_Only : Boolean;
      Rem_Ms    : Natural;
      Accepted  : out Boolean)
   is
   begin
      case Next_Act.Kind is
         when Action_Query_DB =>
            PG_Driver.Submit_Query
              (PG, Conn_Idx, SID, Next_Act.Query_Tag,
               Head_Only, PG_Buf, Q_Len, Accepted,
               Timeout_Ms => Rem_Ms);
         when Action_Tx_Begin =>
            PG_Driver.Submit_Tx_Begin
              (PG, Conn_Idx, SID, Next_Act.Query_Tag,
               Head_Only, Accepted,
               Timeout_Ms => Rem_Ms,
               Tx_Opts    => Next_Act.Tx_Opts);
         when Action_Tx_Query =>
            PG_Driver.Submit_Tx_Query
              (PG, Conn_Idx, SID, Next_Act.Query_Tag,
               Head_Only, PG_Buf, Q_Len, Accepted,
               Timeout_Ms => Rem_Ms);
         when Action_Tx_Commit =>
            PG_Driver.Submit_Tx_Commit
              (PG, Conn_Idx, SID, Next_Act.Query_Tag,
               Head_Only, Accepted,
               Timeout_Ms => Rem_Ms);
         when Action_Tx_Rollback =>
            PG_Driver.Submit_Tx_Rollback
              (PG, Conn_Idx, SID, Next_Act.Query_Tag,
               Head_Only, Accepted,
               Timeout_Ms => Rem_Ms);
         when others =>
            Accepted := False;
      end case;
   end Submit_DB_Action_To_Driver;

   procedure Invoke_DB_Unavailable_Reply
     (C         : in out HTTP_Conn_Slot;
      Slot_Idx  : Session_Slot_Index;
      Q_Tag     : Interfaces.Unsigned_32;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Empty_PG : constant PG_Wire.Types.Octet_Array (1 .. 0) := [others => 0];
      Fail_Out : DB_Outcome :=
        (Succeeded      => False,
         In_Transaction => False,
         Tx_Failed      => False,
         HTTP_Status    => HTTP2_Router.Types.Status_503_Service_Unavailable,
         Error_Code     => [others => ' '],
         Error_Len      => 14);
   begin
      Fail_Out.Error_Code (1 .. 14) := "db_unavailable";
      On_DB_Reply
        (Query_Tag => Q_Tag,
         Outcome   => Fail_Out,
         PG_Bytes  => Empty_PG,
         Head_Only => Head_Only,
         Ctx       => C.Slot_Ctx (Slot_Idx),
         Next      => Next,
         Resp_Body => Resp_Body,
         PG_Query  => PG_Query,
         Out_Body  => Out_Body);
   end Invoke_DB_Unavailable_Reply;

   procedure Finish_DB_Action_On_Conn
     (C         : in out HTTP_Conn_Slot;
      Slot_Idx  : Session_Slot_Index;
      Accepted  : Boolean;
      Q_Tag     : Interfaces.Unsigned_32;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array;
      Done      : out Boolean)
   is
   begin
      if Accepted then
         Mark_Slot_Pending_DB (C, Slot_Idx);
         Next      := Default_Next_Action;
         Resp_Body := [others => 0];
         Done      := True;
      else
         Invoke_DB_Unavailable_Reply
           (C         => C,
            Slot_Idx  => Slot_Idx,
            Q_Tag     => Q_Tag,
            Head_Only => Head_Only,
            Next      => Next,
            Resp_Body => Resp_Body,
            PG_Query  => PG_Query,
            Out_Body  => Out_Body);
         Done := False;
      end if;
   end Finish_DB_Action_On_Conn;

   procedure Advance_Slot_Step
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index;
      Kind     : Action_Kind;
      Allowed  : out Boolean)
   is
   begin
      Advance_Step (C.Core.Slots (Slot_Idx).Steps, Kind, Allowed);
   end Advance_Slot_Step;

   procedure Execute_DB_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      Slot_Idx  : Session_Slot_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Head_Only : Boolean;
      Done      : out Boolean)
   is
      Now_Ms   : constant Unsigned_64 :=
        Unsigned_64 (POSIX.Current_Monotonic_Ms);
      Rem_Ms   : constant Natural :=
        (if Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Has_Deadline
         then Remaining_Budget_Ms
                (Now_Ms,
                 Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Deadline_Ms)
         else Srv.Cfg.Request_Timeout_Ms);
      Q_Len    : constant Natural :=
        Natural'Min (Srv.Scratch_Next.PG_Query_Len, Srv.Scratch_PG'Length);
      Q_Tag    : constant Interfaces.Unsigned_32 := Srv.Scratch_Next.Query_Tag;
      Accepted : Boolean;
   begin
      if Rem_Ms = 0 then
         Expire_Stream_Slot (Srv, Conn_Idx, Slot_Idx);
         Done := True;
         return;
      end if;

      Submit_DB_Action_To_Driver
        (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next, Srv.Scratch_PG,
         Q_Len, Head_Only, Rem_Ms, Accepted);

      Finish_DB_Action_On_Conn
        (C         => Srv.Conns (Conn_Idx).all,
         Slot_Idx  => Slot_Idx,
         Accepted  => Accepted,
         Q_Tag     => Q_Tag,
         Head_Only => Head_Only,
         Next      => Srv.Scratch_Next,
         Resp_Body => Srv.Scratch_Resp,
         PG_Query  => Srv.Scratch_PG,
         Out_Body  => Srv.Scratch_Out,
         Done      => Done);
   end Execute_DB_Action;

   procedure Execute_HTTP_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      Slot_Idx  : Session_Slot_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Meta      : App.Request_Metadata;
      Head_Only : Boolean;
      Done      : out Boolean)
   is
      Now_Ms     : constant Unsigned_64 :=
        Unsigned_64 (POSIX.Current_Monotonic_Ms);
      Rem_Ms     : constant Natural :=
        (if Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Has_Deadline
         then Remaining_Budget_Ms
                (Now_Ms,
                 Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Deadline_Ms)
         else Srv.Cfg.Request_Timeout_Ms);
      Step_Ms    : Positive;
      Out_Len    : constant Natural :=
        Natural'Min (Srv.Scratch_Next.Out_Body_Len, Srv.Scratch_Out'Length);
      CA_Len     : constant Natural :=
        Natural'Min
          (Srv.Scratch_Next.CA_File_Len, Srv.Scratch_Next.CA_File'Length);
      Accepted   : Boolean;
      Empty_HTTP : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
   begin
      Done := False;
      if Rem_Ms = 0 then
         Expire_Stream_Slot (Srv, Conn_Idx, Slot_Idx);
         Done := True;
         return;
      end if;

      Step_Ms := Clamp_Step_Timeout_Ms (Srv.Scratch_Next.Timeout_Ms, Rem_Ms);
      HTTP_Client_Driver.Submit_Request
        (Drv               => Srv.Out_HTTP,
         HTTP_Conn         => Conn_Idx,
         Stream_ID         => SID,
         Request_Tag       => Srv.Scratch_Next.Request_Tag,
         Head_Only         => Head_Only,
         Req               => Srv.Scratch_Next.Out_Req,
         Req_Body          => Srv.Scratch_Out,
         Req_Body_Len      => Out_Len,
         Proto_Pref        => Srv.Scratch_Next.Proto_Pref,
         Timeout_Ms        => Step_Ms,
         CA_File           => Srv.Scratch_Next.CA_File (1 .. CA_Len),
         Parent_Trace      => Meta.Traceparent_Ctx,
         Accepted          => Accepted,
         Parent_Tracestate =>
           (if Meta.Has_Tracestate
            then Meta.Tracestate
            else Traceparent.Empty_Tracestate));

      if Accepted then
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Pending_HTTP := True;
         Srv.Conns (Conn_Idx).Core.Pending_HTTP :=
           Inc_Pending (Srv.Conns (Conn_Idx).Core.Pending_HTTP);
         Done := True;
      else
         declare
            R_Tag    : constant Interfaces.Unsigned_32 :=
              Srv.Scratch_Next.Request_Tag;
            Fail_Out : constant HTTP_Outcome :=
              (Succeeded  => False,
               Timed_Out  => False,
               Client_Err => HTTP_Client.Types.Status_Protocol_Error,
               Resp_Head  => HTTP_Client.Types.Empty_Response_Head);
         begin
            On_HTTP_Reply
              (Request_Tag   => R_Tag,
               Outcome       => Fail_Out,
               Upstream_Body => Empty_HTTP,
               Head_Only     => Head_Only,
               Ctx           => Srv.Conns (Conn_Idx).Slot_Ctx (Slot_Idx),
               Next          => Srv.Scratch_Next,
               Resp_Body     => Srv.Scratch_Resp,
               PG_Query      => Srv.Scratch_PG,
               Out_Body      => Srv.Scratch_Out);
         end;
      end if;
   end Execute_HTTP_Action;

   procedure Execute_Step_Limit_Response
     (Srv        : in out Server_State;
      Conn_Idx   : HTTP_Conn_Index;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_Ms : Unsigned_64;
      Head_Only  : Boolean)
   is
      Resp_Len : Natural;
   begin
      Logger.Log_Event
        (Logger.Severity_ERROR, "workflow_step_limit",
         "Request exceeded Max_Steps_Per_Request");
      PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
      App.Build_Service_Error_Response
        (HTTP2_Router.Types.Status_500_Internal_Server_Error,
         "max_workflow_steps_exceeded", Head_Only,
         Srv.Scratch_Next.Resp_Headers, Srv.Scratch_Resp, Resp_Len);
      Send_Buffered
        (Srv.Conns (Conn_Idx).all, SID, Srv.Scratch_Next.Resp_Headers,
         Srv.Scratch_Resp, Resp_Len);
      Emit_Access_Log (Meta, Started_Ms, 500, Unsigned_64 (Resp_Len));
      Notify_Response_Emit
        (SID, Head.Method, Head.Path,
         HTTP2_Router.Types.Status_500_Internal_Server_Error,
         Unsigned_64 (Resp_Len));
   end Execute_Step_Limit_Response;

   procedure Execute_Respond_Action
     (Srv        : in out Server_State;
      Conn_Idx   : HTTP_Conn_Index;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_Ms : Unsigned_64)
   is
   begin
      PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
      Send_Buffered
        (Srv.Conns (Conn_Idx).all, SID,
         Srv.Scratch_Next.Resp_Headers,
         Srv.Scratch_Resp, Srv.Scratch_Next.Resp_Body_Len);
      Emit_Access_Log
        (Meta, Started_Ms, Natural (Srv.Scratch_Next.HTTP_Status),
         Unsigned_64 (Srv.Scratch_Next.Resp_Body_Len));
      Notify_Response_Emit
        (SID, Head.Method, Head.Path,
         Srv.Scratch_Next.HTTP_Status,
         Unsigned_64 (Srv.Scratch_Next.Resp_Body_Len));
   end Execute_Respond_Action;

   procedure Execute_Stream_Response_Action
     (Srv       : in out Server_State;
      Conn_Idx  : HTTP_Conn_Index;
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Head_Only : Boolean)
   is
   begin
      PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
      Start_Streaming
        (Srv.Conns (Conn_Idx).all, SID,
         Srv.Scratch_Next.HTTP_Status,
         Srv.Scratch_Next.Resp_Headers,
         Srv.Scratch_Next.Stream_Tag,
         Head_Only);
   end Execute_Stream_Response_Action;

   procedure Execute_Next_Action
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index)
   is
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).ID;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Meta;
      Started_Ms : constant Unsigned_64 :=
        Srv.Conns (Conn_Idx).Slot_Started_Ms (Slot_Idx);
      Head_Only  : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Allowed    : Boolean;
      Done       : Boolean;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         pragma Loop_Invariant (Srv.Conns (Conn_Idx) /= null);

         Advance_Slot_Step
           (Srv.Conns (Conn_Idx).all, Slot_Idx,
            Srv.Scratch_Next.Kind, Allowed);
         if not Allowed then
            Execute_Step_Limit_Response
              (Srv, Conn_Idx, SID, Head, Meta, Started_Ms, Head_Only);
            return;
         end if;

         case Srv.Scratch_Next.Kind is
            when Action_Respond =>
               Execute_Respond_Action
                 (Srv, Conn_Idx, SID, Head, Meta, Started_Ms);
               return;

            when Action_Stream_Response =>
               Execute_Stream_Response_Action (Srv, Conn_Idx, SID, Head_Only);
               return;

            when Action_Query_DB
               | Action_Tx_Begin
               | Action_Tx_Query
               | Action_Tx_Commit
               | Action_Tx_Rollback =>
               Execute_DB_Action
                 (Srv, Conn_Idx, Slot_Idx, SID, Head_Only, Done);
               exit when Done;

            when Action_Call_HTTP =>
               Execute_HTTP_Action
                 (Srv, Conn_Idx, Slot_Idx, SID, Meta, Head_Only, Done);
               exit when Done;
         end case;
      end loop;
   end Execute_Next_Action;

   procedure Dispatch_Matched_Request
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index;
      Body_Len : Inbound_Body_Len_Type;
      Overflow : Boolean)
   is
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).ID;
      Match      : constant HTTP2_Router.Dispatch.Match_Result :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Match;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Meta;
      Started_Ms : constant Unsigned_64 :=
        Srv.Conns (Conn_Idx).Slot_Started_Ms (Slot_Idx);
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Disp_Buf   : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Dispatch.Max_Dispatch_Error_Body_Size);
   begin
      if Match.Outcome /= HTTP2_Router.Dispatch.Match_OK then
         HTTP2_Router.Dispatch.Build_Dispatch_Error_Response
           (Match, Head.Method, Hdrs, Disp_Buf, Resp_Len);
         Send_Buffered
           (Srv.Conns (Conn_Idx).all, SID, Hdrs, Disp_Buf, Resp_Len);
         Emit_Access_Log
           (Meta, Started_Ms, Natural (Match.HTTP_Status),
            Unsigned_64 (Resp_Len));
         Notify_Response_Emit
           (SID, Head.Method, Head.Path, Match.HTTP_Status,
            Unsigned_64 (Resp_Len));
         return;
      end if;

      On_Request
        (Match           => Match,
         Head            => Head,
         Req_Headers     =>
           (if Srv.Conns (Conn_Idx).Slot_Fields (Slot_Idx) /= null
            then Srv.Conns (Conn_Idx).Slot_Fields (Slot_Idx).all
            else HTTP2.HPACK.Empty_Field_List),
         Req_Trace       => Meta.Traceparent_Ctx,
         Req_Tracestate  =>
           (if Meta.Has_Tracestate
            then Meta.Tracestate
            else Traceparent.Empty_Tracestate),
         Request_Body    => Srv.Scratch_Body (1 .. Body_Len),
         Body_Overflowed => Overflow,
         Ctx             => Srv.Conns (Conn_Idx).Slot_Ctx (Slot_Idx),
         Next            => Srv.Scratch_Next,
         Resp_Body       => Srv.Scratch_Resp,
         PG_Query        => Srv.Scratch_PG,
         Out_Body        => Srv.Scratch_Out);

      Execute_Next_Action (Srv, Conn_Idx, Slot_Idx);
   end Dispatch_Matched_Request;

   procedure Cancel_Slot_Downstreams
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID)
   is
   begin
      if Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Pending_DB then
         PG_Driver.Cancel_For_Stream (Srv.PG, Conn_Idx, SID);
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Pending_DB := False;
         Srv.Conns (Conn_Idx).Core.Pending_DB :=
           Dec_Pending (Srv.Conns (Conn_Idx).Core.Pending_DB);
      else
         PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
      end if;

      if Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Pending_HTTP then
         HTTP_Client_Driver.Cancel_For_Stream (Srv.Out_HTTP, Conn_Idx, SID);
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Pending_HTTP := False;
         Srv.Conns (Conn_Idx).Core.Pending_HTTP :=
           Dec_Pending (Srv.Conns (Conn_Idx).Core.Pending_HTTP);
      end if;
   end Cancel_Slot_Downstreams;

   procedure Reset_And_Flush_Expired_Slot
     (C        : in out HTTP_Conn_Slot;
      Slot_Idx : Session_Slot_Index;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Send_OK  : out Boolean)
   is
   begin
      Queue_Stream_Cancel (C.Core, SID);
      Reset_Slot_With_Shell (C, Slot_Idx);
      Flush_HTTP_Tx (C, Send_OK);
   end Reset_And_Flush_Expired_Slot;

   procedure Expire_Stream_Slot
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Slot_Idx : Session_Slot_Index)
   is
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).ID;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Meta;
      Started_Ms : constant Unsigned_64 :=
        Srv.Conns (Conn_Idx).Slot_Started_Ms (Slot_Idx);
      Head_Only  : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Act        : constant Timeout_Action :=
        Plan_Timeout_Action (Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Phase);
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Send_OK    : Boolean;
   begin
      if Act = Timeout_None then
         return;
      end if;

      Logger.Log_Event
        (Logger.Severity_WARNING, "request_deadline_exceeded",
         "Per-stream request deadline exceeded; returning 504");

      Cancel_Slot_Downstreams (Srv, Conn_Idx, Slot_Idx, SID);

      case Act is
         when Timeout_Send_504 =>
            App.Build_Service_Error_Response
              (App.Status_504_Gateway_Timeout, "request_timeout", Head_Only,
               Hdrs, Srv.Scratch_Resp, Resp_Len);
            Send_Buffered
              (Srv.Conns (Conn_Idx).all, SID, Hdrs,
               Srv.Scratch_Resp, Resp_Len);
            Emit_Access_Log
              (Meta, Started_Ms, Natural (App.Status_504_Gateway_Timeout),
               Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (SID, Head.Method, Head.Path,
               App.Status_504_Gateway_Timeout, Unsigned_64 (Resp_Len));
            Flush_HTTP_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
            if not Send_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
            end if;

         when Timeout_Reset_Stream =>
            Reset_And_Flush_Expired_Slot
              (Srv.Conns (Conn_Idx).all, Slot_Idx, SID, Send_OK);
            if not Send_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
            end if;

         when Timeout_None =>
            null;
      end case;
   end Expire_Stream_Slot;

   procedure Check_Stream_Deadlines (Srv : in out Server_State) is
      Now_Ms : constant Unsigned_64 :=
        Unsigned_64 (POSIX.Current_Monotonic_Ms);
   begin
      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            for S in Session_Slot_Index loop
               pragma Loop_Invariant (Server_State_Valid (Srv));
               exit when Srv.Conns (I) = null
                 or else not Srv.Conns (I).Core.Active;
               if Srv.Conns (I).Core.Slots (S).Phase /= Slot_Unused
                 and then Is_Deadline_Expired
                            (Srv.Conns (I).Core.Slots (S).Has_Deadline, Now_Ms,
                             Srv.Conns (I).Core.Slots (S).Deadline_Ms)
               then
                  Expire_Stream_Slot (Srv, I, S);
               end if;
            end loop;
         end if;
      end loop;
   end Check_Stream_Deadlines;

   procedure Earliest_Stream_Deadline_Rem_Ms
     (Srv     : Server_State;
      Now_Ms  : Unsigned_64;
      Has_DL  : out Boolean;
      Best_Ms : out Natural)
   is
   begin
      Has_DL  := False;
      Best_Ms := Max_Timeout_Ms;
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null then
            Update_Earliest_Deadline
              (Srv.Conns (I).Core, Now_Ms, Has_DL, Best_Ms);
         end if;
      end loop;
   end Earliest_Stream_Deadline_Rem_Ms;

   procedure Drain_Pending_Requests
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
      Slot_Idx   : Natural;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Match      : HTTP2_Router.Dispatch.Match_Result;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_Ms : Unsigned_64;
      Body_Len   : Inbound_Body_Len_Type;
      Overflow   : Boolean;
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Code       : HTTP2_Router.Types.HTTP_Status_Code;
      R_State    : HTTP2_Router.Health.Readiness_State;
      Health_Buf : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Health.Max_Health_Body_Size);
      Client_Key : Rate_Limiter.Types.Rate_Key;
      Rule       : Rate_Limiter.Types.Rate_Policy;
      Decision   : Rate_Limiter.Types.Rate_Decision;
      Head_Only  : Boolean;
      Req_Info   : Bookend_Request_Info;
      Enter_Dec  : Bookend_Enter_Decision;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         exit when Srv.Conns (Conn_Idx) = null;

         Slot_Idx := 0;
         for I in Session_Slot_Index loop
            pragma Loop_Invariant
              (Slot_Idx = 0 or else Slot_Idx in Session_Slot_Index);
            if Srv.Conns (Conn_Idx).Core.Slots (I).Phase = Slot_Pending_App
            then
               Slot_Idx := I;
               exit;
            end if;
         end loop;
         exit when Slot_Idx = 0;

         SID        := Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).ID;
         Match      := Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Match;
         Head       := Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Head;
         Meta       := Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Meta;
         Started_Ms := Srv.Conns (Conn_Idx).Slot_Started_Ms (Slot_Idx);
         Body_Len   := Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Body_Len;
         Overflow   :=
           Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Body_Overflowed;
         for K in 0 .. Body_Len - 1 loop
            Srv.Scratch_Body (1 + K) :=
              Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Body_Buf (1 + K);
         end loop;
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Phase    :=
           Slot_Streaming_External;
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Body_Len := 0;
         if not Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Streamed_Inbound
         then
            Srv.Conns (Conn_Idx).Slot_Ctx (Slot_Idx) := Empty_Context;
         end if;
         Srv.Conns (Conn_Idx).Core.Slots (Slot_Idx).Steps := 0;
         Srv.Conns (Conn_Idx).Last_Activity_Ms :=
           Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Head_Only := (Head.Method = HTTP2_Router.Types.Method_HEAD);

         --  0. Global outer entry bookend (before pipeline entry).
         Req_Info := Build_Bookend_Request_Info (SID, Head, Meta, Match);
         On_Request_Enter (Req_Info, Enter_Dec);

         if not Enter_Dec.Proceed then
            declare
               Err_Len : constant Natural :=
                 Natural'Min
                   (Enter_Dec.Error_Code.Length, Max_Bookend_Error_Code_Len);
               Err_Str : String (1 .. Err_Len);
            begin
               for K in 1 .. Err_Len loop
                  Err_Str (K) := Character'Val (Enter_Dec.Error_Code.Data (K));
               end loop;
               if Err_Len > 0 then
                  App.Build_Service_Error_Response
                    (Enter_Dec.HTTP_Status, Err_Str, Head_Only,
                     Hdrs, Srv.Scratch_Resp, Resp_Len);
               else
                  App.Build_Service_Error_Response
                    (Enter_Dec.HTTP_Status, "request_rejected", Head_Only,
                     Hdrs, Srv.Scratch_Resp, Resp_Len);
               end if;
            end;
            Send_Buffered
              (Srv.Conns (Conn_Idx).all, SID, Hdrs,
               Srv.Scratch_Resp, Resp_Len);
            Emit_Access_Log
              (Meta, Started_Ms, Natural (Enter_Dec.HTTP_Status),
               Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (SID, Head.Method, Head.Path, Enter_Dec.HTTP_Status,
               Unsigned_64 (Resp_Len), Short_Circuited => True);

         --  1. Platform probes (/healthz, /readyz) are always exempt.
         elsif App.Is_Rate_Limit_Exempt (Match) then
            if Match.Target = HTTP2_Router.Dispatch.Target_Health_Live then
               HTTP2_Router.Health.Handle_Liveness
                 (Head.Method, Hdrs, Health_Buf, Resp_Len, Code);
            else
               R_State := PG_Driver.Readiness
                 (Srv.PG, Srv.Shutting_Down,
                  Active_HTTP_Count (Srv), Max_HTTP_Connections);
               HTTP2_Router.Health.Handle_Readiness
                 (Head.Method, R_State, Hdrs, Health_Buf, Resp_Len, Code);
            end if;
            Send_Buffered
              (Srv.Conns (Conn_Idx).all, SID, Hdrs, Health_Buf, Resp_Len);
            Emit_Access_Log
              (Meta, Started_Ms, Natural (Code), Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (SID, Head.Method, Head.Path, Code, Unsigned_64 (Resp_Len));

         --  2. Enforce per-instance rate limit for all non-exempt requests.
         elsif Srv.Cfg.Rate_Limit_Enabled then
            App.Resolve_Client_Key
              (Meta,
               Srv.Conns (Conn_Idx).Core.Peer_IP
                 (1 .. Srv.Conns (Conn_Idx).Core.Peer_IP_Len),
               Client_Key);
            Rule := Rate_Limiter.Types.Make_Policy
              (Limit          =>
                 Positive'Min
                   (Srv.Cfg.Rate_Limit_Requests,
                    Rate_Limiter.Types.Max_Limit_Quota),
               Window_Seconds =>
                 Positive'Min
                   (Srv.Cfg.Rate_Limit_Window_S,
                    Rate_Limiter.Types.Max_Window_Seconds));
            declare
               Now_Unix : constant Integer_64 := POSIX.Current_Unix_Seconds;
            begin
               App.Client_Rate_Limiter.Evaluate
                 (Srv.Limiter, Client_Key, Rule, Now_Unix, Decision);
            end;

            if Rate_Limiter.Types.Is_Throttled (Decision) then
               App.Build_Rate_Limit_Response
                 (Decision.Retry_After_Seconds, Head_Only,
                  Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered
                 (Srv.Conns (Conn_Idx).all, SID, Hdrs,
                  Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_Ms, 429, Unsigned_64 (Resp_Len),
                  Rate_Limited => True,
                  Retry_After  => Decision.Retry_After_Seconds);
               Notify_Response_Emit
                 (SID, Head.Method, Head.Path,
                  App.Status_429_Too_Many_Requests, Unsigned_64 (Resp_Len));
            else
               Dispatch_Matched_Request
                 (Srv, Conn_Idx, Session_Slot_Index (Slot_Idx),
                  Body_Len, Overflow);
            end if;

         --  3. Rate limiting disabled: dispatch directly.
         else
            Dispatch_Matched_Request
              (Srv, Conn_Idx, Session_Slot_Index (Slot_Idx),
               Body_Len, Overflow);
         end if;
      end loop;
   end Drain_Pending_Requests;

   procedure Deliver_DB_Replies (Srv : in out Server_State) is
      Found      : Boolean;
      Reply      : PG_Driver.Completed_Reply_Meta;
      Has_Bytes  : Boolean;
      Empty_PG   : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
        [others => 0];
      Slot_Found : Boolean;
      Slot_Idx   : Session_Slot_Index;
      Outcome    : DB_Outcome;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         PG_Driver.Peek_Completed_Reply_Meta
           (Srv.PG, Found, Reply, Has_Bytes);
         exit when not Found;

         if Reply.HTTP_Conn in Srv.Conns'Range
           and then Srv.Conns (Reply.HTTP_Conn) /= null
           and then Srv.Conns (Reply.HTTP_Conn).Core.Active
         then
            declare
               H_Conn : constant HTTP_Conn_Index := Reply.HTTP_Conn;
            begin
               Srv.Conns (H_Conn).Core.Pending_DB :=
                 Dec_Pending (Srv.Conns (H_Conn).Core.Pending_DB);
               Srv.Conns (H_Conn).Last_Activity_Ms :=
                 Unsigned_64 (POSIX.Current_Monotonic_Ms);

               Find_Slot
                 (Srv.Conns (H_Conn).Core.Slots, Reply.Stream_ID,
                  Slot_Found, Slot_Idx);
               if Slot_Found then
                  Srv.Conns (H_Conn).Core.Slots (Slot_Idx).Pending_DB := False;
                  Outcome :=
                    (Succeeded      => not Reply.Service_Error,
                     In_Transaction => Reply.In_Transaction,
                     Tx_Failed      => Reply.Tx_Failed,
                     HTTP_Status    => Reply.HTTP_Status,
                     Error_Code     => Reply.Error_Code,
                     Error_Len      => Reply.Error_Len);
                  if Reply.Resp_Len > 0
                    and then Reply.Resp_Len <= PG_Driver.DB_Resp_Buffer'Length
                    and then Has_Bytes
                  then
                     declare
                        Bytes_Ptr : constant access constant
                          PG_Driver.DB_Resp_Buffer :=
                          PG_Driver.Peek_Completed_Reply_Bytes (Srv.PG);
                     begin
                        if Bytes_Ptr /= null then
                           On_DB_Reply
                             (Query_Tag => Reply.Query_Tag,
                              Outcome   => Outcome,
                              PG_Bytes  => Bytes_Ptr (1 .. Reply.Resp_Len),
                              Head_Only => Reply.Head_Only,
                              Ctx       =>
                                Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                              Next      => Srv.Scratch_Next,
                              Resp_Body => Srv.Scratch_Resp,
                              PG_Query  => Srv.Scratch_PG,
                              Out_Body  => Srv.Scratch_Out);
                        else
                           On_DB_Reply
                             (Query_Tag => Reply.Query_Tag,
                              Outcome   => Outcome,
                              PG_Bytes  => Empty_PG,
                              Head_Only => Reply.Head_Only,
                              Ctx       =>
                                Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                              Next      => Srv.Scratch_Next,
                              Resp_Body => Srv.Scratch_Resp,
                              PG_Query  => Srv.Scratch_PG,
                              Out_Body  => Srv.Scratch_Out);
                        end if;
                     end;
                  else
                     On_DB_Reply
                       (Query_Tag => Reply.Query_Tag,
                        Outcome   => Outcome,
                        PG_Bytes  => Empty_PG,
                        Head_Only => Reply.Head_Only,
                        Ctx       => Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                        Next      => Srv.Scratch_Next,
                        Resp_Body => Srv.Scratch_Resp,
                        PG_Query  => Srv.Scratch_PG,
                        Out_Body  => Srv.Scratch_Out);
                  end if;
                  PG_Driver.Consume_Completed_Reply (Srv.PG);
                  Execute_Next_Action (Srv, H_Conn, Slot_Idx);
               else
                  PG_Driver.Consume_Completed_Reply (Srv.PG);
               end if;
            end;
         else
            PG_Driver.Consume_Completed_Reply (Srv.PG);
         end if;
      end loop;
   end Deliver_DB_Replies;

   procedure Deliver_HTTP_Replies (Srv : in out Server_State) is
      Found      : Boolean;
      Reply      : HTTP_Client_Driver.Completed_HTTP_Reply_Meta;
      Has_Bytes  : Boolean;
      Empty_Body : constant HTTP2.Types.Octet_Array (1 .. 0) :=
        [others => 0];
      Slot_Found : Boolean;
      Slot_Idx   : Session_Slot_Index;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         HTTP_Client_Driver.Peek_Completed_Reply_Meta
           (Srv.Out_HTTP, Found, Reply, Has_Bytes);
         exit when not Found;

         if Reply.HTTP_Conn in Srv.Conns'Range
           and then Srv.Conns (Reply.HTTP_Conn) /= null
           and then Srv.Conns (Reply.HTTP_Conn).Core.Active
         then
            declare
               H_Conn : constant HTTP_Conn_Index := Reply.HTTP_Conn;
            begin
               Srv.Conns (H_Conn).Core.Pending_HTTP :=
                 Dec_Pending (Srv.Conns (H_Conn).Core.Pending_HTTP);
               Srv.Conns (H_Conn).Last_Activity_Ms :=
                 Unsigned_64 (POSIX.Current_Monotonic_Ms);

               Find_Slot
                 (Srv.Conns (H_Conn).Core.Slots, Reply.Stream_ID,
                  Slot_Found, Slot_Idx);
               if Slot_Found then
                  Srv.Conns (H_Conn).Core.Slots (Slot_Idx).Pending_HTTP :=
                    False;
                  if Reply.Resp_Body_Len > 0
                    and then Reply.Resp_Body_Len <=
                      HTTP_Client_Driver.Outbound_Body_Buffer'Length
                    and then Has_Bytes
                  then
                     declare
                        Bytes_Ptr : constant access constant
                          HTTP_Client_Driver.Outbound_Body_Buffer :=
                          HTTP_Client_Driver.Peek_Completed_Reply_Bytes
                            (Srv.Out_HTTP);
                     begin
                        if Bytes_Ptr /= null then
                           On_HTTP_Reply
                             (Request_Tag   => Reply.Request_Tag,
                              Outcome       => Reply.Outcome,
                              Upstream_Body =>
                                Bytes_Ptr (1 .. Reply.Resp_Body_Len),
                              Head_Only     => Reply.Head_Only,
                              Ctx           =>
                                Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                              Next          => Srv.Scratch_Next,
                              Resp_Body     => Srv.Scratch_Resp,
                              PG_Query      => Srv.Scratch_PG,
                              Out_Body      => Srv.Scratch_Out);
                        else
                           On_HTTP_Reply
                             (Request_Tag   => Reply.Request_Tag,
                              Outcome       => Reply.Outcome,
                              Upstream_Body => Empty_Body,
                              Head_Only     => Reply.Head_Only,
                              Ctx           =>
                                Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                              Next          => Srv.Scratch_Next,
                              Resp_Body     => Srv.Scratch_Resp,
                              PG_Query      => Srv.Scratch_PG,
                              Out_Body      => Srv.Scratch_Out);
                        end if;
                     end;
                  else
                     On_HTTP_Reply
                       (Request_Tag   => Reply.Request_Tag,
                        Outcome       => Reply.Outcome,
                        Upstream_Body => Empty_Body,
                        Head_Only     => Reply.Head_Only,
                        Ctx           =>
                          Srv.Conns (H_Conn).Slot_Ctx (Slot_Idx),
                        Next          => Srv.Scratch_Next,
                        Resp_Body     => Srv.Scratch_Resp,
                        PG_Query      => Srv.Scratch_PG,
                        Out_Body      => Srv.Scratch_Out);
                  end if;
                  HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
                  Execute_Next_Action (Srv, H_Conn, Slot_Idx);
               else
                  HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
               end if;
            end;
         else
            HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
         end if;
      end loop;
   end Deliver_HTTP_Replies;

   procedure Accept_Pending_Clients (Srv : in out Server_State) is
      Client_FD   : POSIX.FD_Type;
      Peer_IP     : String (1 .. 64);
      Peer_IP_Len : Natural;
      Would_Block : Boolean;
      OK          : Boolean;
      Slot_Idx    : Natural;
   begin
      if Srv.Shutting_Down or else Srv.Listen_FD < 0 then
         return;
      end if;

      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         exit when Srv.Listen_FD < 0;

         POSIX.Accept_Client
           (Srv.Listen_FD, Client_FD, Peer_IP, Peer_IP_Len, Would_Block, OK);
         exit when not OK or else Would_Block;

         Slot_Idx := 0;
         for I in Srv.Conns'Range loop
            pragma Loop_Invariant
              (Slot_Idx = 0 or else Slot_Idx in Srv.Conns'Range);
            if Srv.Conns (I) = null or else not Srv.Conns (I).Core.Active then
               Slot_Idx := I;
               exit;
            end if;
         end loop;

         if Slot_Idx = 0 then
            POSIX.Close_FD_Discard (Client_FD);
         else
            declare
               Idx     : constant HTTP_Conn_Index := Slot_Idx;
               Send_OK : Boolean;
            begin
               if Srv.Conns (Idx) = null then
                  Srv.Conns (Idx) := new HTTP_Conn_Slot;
               end if;
               Initialize_HTTP_Conn (Srv.Conns (Idx).all);
               Srv.Conns (Idx).FD               := Client_FD;
               Srv.Conns (Idx).Core.Active      := True;
               Srv.Conns (Idx).Core.Peer_IP     := Peer_IP;
               Srv.Conns (Idx).Core.Peer_IP_Len := Peer_IP_Len;
               Srv.Conns (Idx).Last_Activity_Ms :=
                 Unsigned_64 (POSIX.Current_Monotonic_Ms);
               Flush_HTTP_Tx (Srv.Conns (Idx).all, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Idx);
               end if;
            end;
         end if;
      end loop;
   end Accept_Pending_Clients;

   procedure Flush_Conn_Responses_And_Tx
     (C       : in out HTTP_Conn_Slot;
      Send_OK : out Boolean)
   is
   begin
      Flush_Pending_Responses (C);
      Flush_HTTP_Tx (C, Send_OK);
   end Flush_Conn_Responses_And_Tx;

   procedure Handle_HTTP_Write_Ready
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Closed   : out Boolean)
   is
      Send_OK : Boolean;
   begin
      Closed := False;
      Flush_HTTP_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
      if not Send_OK then
         Close_HTTP_Conn (Srv, Conn_Idx);
         Closed := True;
         return;
      end if;
      Flush_Conn_Responses_And_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
      if not Send_OK then
         Close_HTTP_Conn (Srv, Conn_Idx);
         Closed := True;
      end if;
   end Handle_HTTP_Write_Ready;

   procedure Finalize_HTTP_Close
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
      Send_OK : Boolean;
   begin
      if Srv.Conns (Conn_Idx) /= null
        and then Srv.Conns (Conn_Idx).Core.Active
        and then Should_Close_Conn (Srv.Conns (Conn_Idx).Core)
      then
         Flush_HTTP_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
         if not Send_OK or else Srv.Conns (Conn_Idx).Core.Tx_Len = 0 then
            Close_HTTP_Conn (Srv, Conn_Idx);
         else
            Srv.Conns (Conn_Idx).Core.Close_After_Tx := True;
         end if;
      end if;
   end Finalize_HTTP_Close;

   procedure Process_Read_Chunk
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Read_Buf : HTTP2.Types.Octet_Array;
      N_Read   : Positive;
      Closed   : out Boolean)
   is
      Consumed : Natural;
      Offset   : Natural := 0;
      Send_OK  : Boolean;
   begin
      Closed := False;
      while Offset < N_Read
        and then Srv.Conns (Conn_Idx) /= null
        and then Srv.Conns (Conn_Idx).Core.Active
        and then not Should_Close_Conn (Srv.Conns (Conn_Idx).Core)
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         pragma Loop_Invariant (Offset < N_Read);
         Feed_Bytes
           (Srv, Conn_Idx, Read_Buf (Offset + 1 .. N_Read), Consumed);
         Offset := Offset + Consumed;
         Drain_Pending_Requests (Srv, Conn_Idx);
         if Srv.Conns (Conn_Idx) = null
           or else not Srv.Conns (Conn_Idx).Core.Active
         then
            Closed := True;
            return;
         end if;
         Flush_Conn_Responses_And_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            Closed := True;
            return;
         end if;
         exit when Consumed = 0;
      end loop;
   end Process_Read_Chunk;

   procedure Handle_HTTP_Read_Loop
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
      Read_Buf : HTTP2.Types.Octet_Array (1 .. 4_096);
      N_Read   : Natural;
      EOF      : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
      Send_OK  : Boolean;
      Closed   : Boolean;
   begin
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         exit when Srv.Conns (Conn_Idx) = null
           or else not Srv.Conns (Conn_Idx).Core.Active;

         POSIX.Read_Non_Blocking
           (Srv.Conns (Conn_Idx).FD, Read_Buf, N_Read, EOF, WBlock, IO_OK);
         if not IO_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
         if EOF then
            Flush_HTTP_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
            if not Send_OK then
               Logger.Log_Event
                 (Logger.Severity_WARNING, "eof_flush_failed",
                  "Failed to flush HTTP/2 TX buffer on peer EOF");
            end if;
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
         exit when WBlock or else N_Read = 0;

         Srv.Conns (Conn_Idx).Last_Activity_Ms :=
           Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Process_Read_Chunk (Srv, Conn_Idx, Read_Buf, N_Read, Closed);
         exit when Closed
           or else Srv.Conns (Conn_Idx) = null
           or else not Srv.Conns (Conn_Idx).Core.Active
           or else Should_Close_Conn (Srv.Conns (Conn_Idx).Core);
      end loop;
   end Handle_HTTP_Read_Loop;

   procedure Pump_Buffered_HTTP_Steps
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index)
   is
      Empty_Data : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
      Consumed   : Natural;
      Send_OK    : Boolean;
   begin
      for Step in 1 .. 4 loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         exit when Srv.Conns (Conn_Idx) = null
           or else not Srv.Conns (Conn_Idx).Core.Active;
         exit when Should_Close_Conn (Srv.Conns (Conn_Idx).Core);
         exit when Srv.Conns (Conn_Idx).Core.Rx_Len = 0
           and then Srv.Conns (Conn_Idx).Core.Conn.Out_Len = 0;
         Feed_Bytes (Srv, Conn_Idx, Empty_Data, Consumed);
         Drain_Pending_Requests (Srv, Conn_Idx);
         if Srv.Conns (Conn_Idx) = null
           or else not Srv.Conns (Conn_Idx).Core.Active
         then
            return;
         end if;
         Flush_Conn_Responses_And_Tx (Srv.Conns (Conn_Idx).all, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
         exit when Consumed = 0
           and then Srv.Conns (Conn_Idx).Core.Rx_Len = 0;
      end loop;
   end Pump_Buffered_HTTP_Steps;

   procedure Handle_HTTP_IO
     (Srv      : in out Server_State;
      Conn_Idx : HTTP_Conn_Index;
      Revents  : Interfaces.C.short)
   is
      Closed : Boolean;
   begin
      if Srv.Conns (Conn_Idx) = null
        or else not Srv.Conns (Conn_Idx).Core.Active
      then
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLNVAL) then
         Close_HTTP_Conn (Srv, Conn_Idx);
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLOUT) then
         Handle_HTTP_Write_Ready (Srv, Conn_Idx, Closed);
         if Closed then
            return;
         end if;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLIN)
        or else POSIX.Event_Set (Revents, POSIX.POLLHUP)
        or else POSIX.Event_Set (Revents, POSIX.POLLERR)
      then
         Handle_HTTP_Read_Loop (Srv, Conn_Idx);
      end if;

      if Srv.Conns (Conn_Idx) = null
        or else not Srv.Conns (Conn_Idx).Core.Active
      then
         return;
      end if;

      Pump_Buffered_HTTP_Steps (Srv, Conn_Idx);
      Finalize_HTTP_Close (Srv, Conn_Idx);
   end Handle_HTTP_IO;

   procedure Begin_Graceful_Shutdown (Srv : in out Server_State) is
      Send_OK : Boolean;
      Now_Ms  : Unsigned_64;
   begin
      if Srv.Shutting_Down then
         return;
      end if;
      Srv.Shutting_Down := True;
      Logger.Log_Event
        (Logger.Severity_INFO, "shutdown_started",
         "Graceful shutdown initiated");
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      Srv.Deadline_Ms :=
        Compute_Deadline_Ms (Now_Ms, Srv.Cfg.Shutdown_Timeout_Ms);
      POSIX.Close_FD (Srv.Listen_FD);
      PG_Driver.Begin_Shutdown (Srv.PG);

      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            Queue_Graceful_GoAway (Srv.Conns (I).Core);
            Flush_HTTP_Tx (Srv.Conns (I).all, Send_OK);
            if not Send_OK then
               Close_HTTP_Conn (Srv, I);
            end if;
         end if;
      end loop;
   end Begin_Graceful_Shutdown;

   function All_Drained (Srv : Server_State) return Boolean is
   begin
      if PG_Driver.In_Flight_Count (Srv.PG) > 0
        or else HTTP_Client_Driver.In_Flight_Count (Srv.Out_HTTP) > 0
      then
         return False;
      end if;
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null
           and then not Is_Conn_Drained (Srv.Conns (I).Core)
         then
            return False;
         end if;
      end loop;
      return True;
   end All_Drained;

   procedure Run_Maintenance_Tick (Srv : in out Server_State) is
      Now_Ms  : Unsigned_64;
      Idle_Ms : constant Unsigned_64 :=
        Unsigned_64 (Srv.Cfg.Idle_Timeout_Ms);
   begin
      Check_Stream_Deadlines (Srv);
      PG_Driver.Maintain_Connections (Srv.PG);
      PG_Driver.Check_Timeouts (Srv.PG);
      Deliver_DB_Replies (Srv);
      HTTP_Client_Driver.Check_Timeouts (Srv.Out_HTTP);
      Deliver_HTTP_Replies (Srv);

      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            if Srv.Conns (I).Core.Close_After_Tx
              and then Srv.Conns (I).Core.Tx_Len = 0
              and then Srv.Conns (I).Core.Conn.Out_Len = 0
            then
               Close_HTTP_Conn (Srv, I);
            elsif Can_Reap_Idle_Conn
                    (Shutting_Down => Srv.Shutting_Down,
                     Pending_DB    => Srv.Conns (I).Core.Pending_DB,
                     Pending_HTTP  => Srv.Conns (I).Core.Pending_HTTP,
                     Tx_Len        => Srv.Conns (I).Core.Tx_Len,
                     Idle_Elapsed  =>
                       (Now_Ms >= Srv.Conns (I).Last_Activity_Ms
                        and then Now_Ms - Srv.Conns (I).Last_Activity_Ms
                                   >= Idle_Ms))
            then
               Close_HTTP_Conn (Srv, I);
            end if;
         end if;
      end loop;
   end Run_Maintenance_Tick;

   procedure Build_Poll_Set
     (Srv        : in out Server_State;
      FDs        : out Poll_FD_Table;
      HTTP_Map   : out Poll_Map_Table;
      PG_Map     : out Poll_Map_Table;
      Out_Map    : out Poll_Map_Table;
      Count      : out Natural;
      Sig_Pos    : out Natural;
      Listen_Pos : out Natural;
      HTTP_First : out Natural;
      HTTP_Last  : out Natural;
      PG_First   : out Natural;
      PG_Last    : out Natural;
      Out_First  : out Natural;
      Out_Last   : out Natural)
   is
      use Interfaces.C;
      Mask : short;
   begin
      FDs        :=
        [others => (FD => POSIX.Invalid_FD, Events => 0, Revents => 0)];
      HTTP_Map   := [others => 0];
      PG_Map     := [others => 0];
      Out_Map    := [others => 0];
      Count      := 0;
      Sig_Pos    := 0;
      Listen_Pos := 0;

      if Srv.Sig_FD /= POSIX.Invalid_FD and then Count < Max_Poll_FDs then
         Count := Count + 1;
         Sig_Pos := Count;
         FDs (Count) :=
           (FD => Srv.Sig_FD, Events => POSIX.POLLIN, Revents => 0);
      end if;

      if not Srv.Shutting_Down
        and then Srv.Listen_FD /= POSIX.Invalid_FD
        and then Count < Max_Poll_FDs
      then
         Count := Count + 1;
         Listen_Pos := Count;
         FDs (Count) :=
           (FD => Srv.Listen_FD, Events => POSIX.POLLIN, Revents => 0);
      end if;

      HTTP_First := Count + 1;
      HTTP_Last  := Count;
      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         pragma Loop_Invariant (Count <= Max_Poll_FDs);
         pragma Loop_Invariant
           (HTTP_Last < HTTP_First
            or else (HTTP_First >= 1 and then HTTP_Last <= Count));
         if Srv.Conns (I) /= null
           and then Srv.Conns (I).Core.Active
           and then Count < Max_Poll_FDs
         then
            Flush_Pending_Responses (Srv.Conns (I).all);
            Pull_Outbound (Srv.Conns (I).Core);
            if Srv.Conns (I).Core.Tx_Len > 0 then
               Mask := short (Unsigned_16 (POSIX.POLLIN)
                              or Unsigned_16 (POSIX.POLLOUT));
            else
               Mask := POSIX.POLLIN;
            end if;
            Count := Count + 1;
            FDs (Count) :=
              (FD => Srv.Conns (I).FD, Events => Mask, Revents => 0);
            HTTP_Map (Count) := HTTP2.Types.Octet (I);
            HTTP_Last := Count;
         end if;
      end loop;

      PG_Driver.Append_Poll_FDs
        (Srv.PG, FDs, Count, PG_Map, PG_First, PG_Last);
      HTTP_Client_Driver.Append_Poll_FDs
        (Srv.Out_HTTP, FDs, Count, Out_Map, Out_First, Out_Last);
   end Build_Poll_Set;

   procedure Dispatch_Poll_Events
     (Srv        : in out Server_State;
      FDs        : Poll_FD_Table;
      HTTP_Map   : Poll_Map_Table;
      PG_Map     : Poll_Map_Table;
      Out_Map    : Poll_Map_Table;
      Sig_Pos    : Natural;
      Listen_Pos : Natural;
      HTTP_First : Natural;
      HTTP_Last  : Natural;
      PG_First   : Natural;
      PG_Last    : Natural;
      Out_First  : Natural;
      Out_Last   : Natural)
   is
      use Interfaces.C;
      Got_Sig : Boolean;
   begin
      if Sig_Pos in FDs'Range
        and then POSIX.Event_Set (FDs (Sig_Pos).Revents, POSIX.POLLIN)
      then
         POSIX.Drain_Signal_FD (Srv.Sig_FD, Got_Sig);
         if Got_Sig then
            Begin_Graceful_Shutdown (Srv);
         end if;
      end if;

      if Listen_Pos in FDs'Range
        and then POSIX.Event_Set (FDs (Listen_Pos).Revents, POSIX.POLLIN)
      then
         Accept_Pending_Clients (Srv);
      end if;

      if HTTP_Last >= HTTP_First then
         for P in HTTP_First .. HTTP_Last loop
            pragma Loop_Invariant (Server_State_Valid (Srv));
            if FDs (P).Revents /= 0
              and then Natural (HTTP_Map (P)) in Srv.Conns'Range
            then
               Handle_HTTP_IO
                 (Srv, HTTP_Conn_Index (HTTP_Map (P)), FDs (P).Revents);
            end if;
         end loop;
      end if;

      if PG_Last >= PG_First then
         PG_Driver.Step (Srv.PG, FDs, PG_First, PG_Last, PG_Map);
         Deliver_DB_Replies (Srv);
      end if;

      if Out_Last >= Out_First then
         HTTP_Client_Driver.Step
           (Srv.Out_HTTP, FDs, Out_First, Out_Last, Out_Map);
         Deliver_HTTP_Replies (Srv);
      end if;
   end Dispatch_Poll_Events;

   procedure Shutdown_All_Conns (Srv : in out Server_State) is
      Send_OK : Boolean;
   begin
      for I in Srv.Conns'Range loop
         pragma Loop_Invariant (Server_State_Valid (Srv));
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            Queue_Final_GoAway (Srv.Conns (I).Core);
            Flush_HTTP_Tx (Srv.Conns (I).all, Send_OK);
            if not Send_OK then
               Logger.Log_Event
                 (Logger.Severity_WARNING, "shutdown_flush_failed",
                  "Failed to flush final GOAWAY during shutdown");
            end if;
            Close_HTTP_Conn (Srv, I);
         end if;
      end loop;

      HTTP_Client_Driver.Shutdown_And_Close_All (Srv.Out_HTTP);
      PG_Driver.Shutdown_And_Close_All (Srv.PG);
      POSIX.Close_FD (Srv.Listen_FD);
      POSIX.Close_FD (Srv.Sig_FD);
   end Shutdown_All_Conns;

   procedure Run_Event_Loop (Srv : in out Server_State) is
      FDs        : Poll_FD_Table;
      HTTP_Map   : Poll_Map_Table;
      PG_Map     : Poll_Map_Table;
      Out_Map    : Poll_Map_Table;
      Count      : Natural;
      Sig_Pos    : Natural;
      Listen_Pos : Natural;
      HTTP_First : Natural;
      HTTP_Last  : Natural;
      PG_First   : Natural;
      PG_Last    : Natural;
      Out_First  : Natural;
      Out_Last   : Natural;
      Ready      : Integer;
      Poll_OK    : Boolean;
      Timeout_Ms : Integer;
      Now_Ms     : Unsigned_64;
   begin
      Event_Loop :
      loop
         pragma Loop_Invariant (Server_State_Valid (Srv));

         Run_Maintenance_Tick (Srv);

         if Srv.Shutting_Down then
            Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
            exit Event_Loop when All_Drained (Srv)
              or else Now_Ms >= Srv.Deadline_Ms;
         end if;

         Build_Poll_Set
           (Srv, FDs, HTTP_Map, PG_Map, Out_Map, Count,
            Sig_Pos, Listen_Pos, HTTP_First, HTTP_Last,
            PG_First, PG_Last, Out_First, Out_Last);

         declare
            PG_To        : constant Integer :=
              PG_Driver.Next_Reconnect_Timeout_Ms (Srv.PG, 100);
            HTTP_To      : constant Integer :=
              HTTP_Client_Driver.Next_Timeout_Ms (Srv.Out_HTTP, 100);
            Has_Strm_DL  : Boolean;
            Strm_Rem_Ms  : Natural;
            Shut_Rem_Ms  : Natural := 0;
            Now_Mono_Ms  : constant Unsigned_64 :=
              Unsigned_64 (POSIX.Current_Monotonic_Ms);
            Base_Poll_Ms : constant Natural :=
              (if Integer'Min (PG_To, HTTP_To) > 0
               then Natural (Integer'Min (PG_To, HTTP_To))
               else 0);
         begin
            if Srv.Shutting_Down then
               if Now_Mono_Ms >= Srv.Deadline_Ms then
                  exit Event_Loop;
               end if;
               Shut_Rem_Ms :=
                 Remaining_Budget_Ms (Now_Mono_Ms, Srv.Deadline_Ms);
               if Shut_Rem_Ms = 0 then
                  Shut_Rem_Ms := 1;
               end if;
            end if;
            Earliest_Stream_Deadline_Rem_Ms
              (Srv, Now_Mono_Ms, Has_Strm_DL, Strm_Rem_Ms);
            Timeout_Ms := Integer
              (Compute_Poll_Timeout_Ms
                 (Default_Ms      => Base_Poll_Ms,
                  Shutting_Down   => Srv.Shutting_Down,
                  Shutdown_Rem_Ms => Shut_Rem_Ms,
                  Has_Stream_DL   => Has_Strm_DL,
                  Stream_Rem_Ms   => Strm_Rem_Ms));
         end;

         POSIX.Poll_FDs (FDs, Count, Timeout_Ms, Ready, Poll_OK);
         exit Event_Loop when not Poll_OK;

         if Ready > 0 then
            Dispatch_Poll_Events
              (Srv, FDs, HTTP_Map, PG_Map, Out_Map,
               Sig_Pos, Listen_Pos, HTTP_First, HTTP_Last,
               PG_First, PG_Last, Out_First, Out_Last);
         end if;
      end loop Event_Loop;

      Shutdown_All_Conns (Srv);
   end Run_Event_Loop;

   procedure Free_All_Server_Memory (Srv : in out Server_Access) is
   begin
      if Srv = null then
         return;
      end if;
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null then
            for S in Session_Slot_Index loop
               if Srv.Conns (I).Slot_Fields (S) /= null then
                  Free_Field_List (Srv.Conns (I).Slot_Fields (S));
               end if;
               pragma Loop_Invariant
                 (for all K in Session_Slot_Index'First .. S =>
                    Srv.Conns (I).Slot_Fields (K) = null);
            end loop;
            Free_HTTP_Conn (Srv.Conns (I));
         end if;
         pragma Loop_Invariant
           (for all J in Srv.Conns'First .. I => Srv.Conns (J) = null);
      end loop;
      PG_Driver.Free (Srv.PG);
      HTTP_Client_Driver.Free (Srv.Out_HTTP);
      Free_Server_State (Srv);
   end Free_All_Server_Memory;

   procedure Run
     (Cfg    : Runtime_Config;
      Routes : HTTP2_Router.Dispatch.Route_Table;
      OK     : out Boolean)
   is
      Srv       : Server_Access := new Server_State;
      Sig_OK    : Boolean;
      Listen_OK : Boolean;
      Probe_OK  : Boolean;
   begin
      OK := False;
      Srv.Cfg   := Cfg;
      Srv.Table := Routes;
      Ensure_Probe_Routes (Srv.Table, Probe_OK);
      pragma Unreferenced (Probe_OK);
      App.Client_Rate_Table.Initialize (Srv.Limiter);

      POSIX.Setup_Shutdown_Signal_FD (Srv.Sig_FD, Sig_OK);
      if not Sig_OK then
         Logger.Log_Event
           (Logger.Severity_ERROR, "startup_error",
            "Failed to initialize signalfd");
         Free_All_Server_Memory (Srv);
         OK := OK and then Srv = null;
         return;
      end if;

      POSIX.Create_TCP_Listener
        (To_String (Cfg.Host), Cfg.Port, Srv.Listen_FD, Listen_OK);
      if not Listen_OK then
         Logger.Log_Event
           (Logger.Severity_ERROR, "startup_error",
            "Failed to bind " & To_String (Cfg.Host)
            & ":" & Positive'Image (Cfg.Port));
         POSIX.Close_FD_Discard (Srv.Sig_FD);
         Free_All_Server_Memory (Srv);
         OK := OK and then Srv = null;
         return;
      end if;

      PG_Driver.Initialize (Srv.PG, Cfg);
      HTTP_Client_Driver.Initialize (Srv.Out_HTTP, Cfg.Outbound_DNS_TTL_S);
      Logger.Log_Event
        (Logger.Severity_INFO, "server_started",
         "Listening on " & To_String (Cfg.Host)
         & ":" & Positive'Image (Cfg.Port));
      OK := True;

      Run_Event_Loop (Srv.all);
      Free_All_Server_Memory (Srv);
      OK := OK and then Srv = null;
   end Run;

end HTTP2_Webserver.Server;
