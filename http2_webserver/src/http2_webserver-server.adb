--  Implementation of HTTP2_Webserver.Server (SPARK_Mode => Off).
--  Drives HTTP2.Connection directly so raw request headers (X-Forwarded-For,
--  X-Request-ID, X-Cloud-Trace-Context, :method, :path) flow cleanly into
--  rate limiting and zero-allocation structured JSON access logging while
--  preserving exact HTTP2_Router semantics and two-phase GOAWAY SIGTERM drain.

with Ada.Real_Time;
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
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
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

   type Field_List_Access is access HTTP2.HPACK.Field_List;
   type Field_List_Access_Array is
     array (Session_Slot_Index) of Field_List_Access;
   type Slot_Ctx_Array is array (Session_Slot_Index) of Stream_Context;
   type Slot_Time_Array is array (Session_Slot_Index) of Time;

   Active_Request_Fields     : Field_List_Access := null;
   Active_Request_Trace      : Traceparent.Trace_Context :=
     Traceparent.Empty_Trace_Context;
   Active_Request_Tracestate : Traceparent.Bounded_Tracestate :=
     Traceparent.Empty_Tracestate;

   type HTTP_Conn_Slot is record
      Core          : HTTP_Conn_Core;
      FD            : POSIX.FD_Type           := POSIX.Invalid_FD;
      Slot_Fields   : Field_List_Access_Array := [others => null];
      Slot_Ctx      : Slot_Ctx_Array          := [others => Empty_Context];
      Slot_Started  : Slot_Time_Array         := [others => Time_First];
      Last_Activity : Time                    := Time_First;
   end record;

   type HTTP_Conn_Access is access HTTP_Conn_Slot;
   type HTTP_Conn_Array is array (1 .. Max_HTTP_Connections) of
     HTTP_Conn_Access;

   type Server_State is record
      Cfg           : Runtime_Config;
      Bookends      : Outer_Bookends := Default_Bookends;
      Handlers      : App_Handlers   := Default_Handlers;
      Table         : HTTP2_Router.Dispatch.Route_Table;
      Limiter       : App.Client_Rate_Table.Rate_Table;
      Listen_FD     : POSIX.FD_Type := POSIX.Invalid_FD;
      Sig_FD        : POSIX.FD_Type := POSIX.Invalid_FD;
      Conns         : HTTP_Conn_Array := [others => null];
      PG            : PG_Driver.Driver_Access := null;
      Out_HTTP      : HTTP_Client_Driver.Driver_Access := null;
      Shutting_Down : Boolean := False;
      Deadline      : Time := Time_Last;
      Scratch_Body  : HTTP2.Types.Octet_Array
        (1 .. Max_Inbound_Body_Bytes) := [others => 0];
      Scratch_Resp  : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Scratch_PG    : PG_Wire.Types.Octet_Array (1 .. Max_DB_Query_Bytes)
        := [others => 0];
      Scratch_Out   : HTTP2.Types.Octet_Array
        (1 .. Max_Outbound_HTTP_Body_Bytes) := [others => 0];
      Scratch_Next  : Next_Action;
   end record;

   type Server_Access is access Server_State;

   procedure Reset_Slot_With_Shell
     (C    : HTTP_Conn_Access;
      Slot : Session_Slot_Index);

   procedure Emit_Access_Log
     (Meta         : App.Request_Metadata;
      Started_At   : Time;
      Status       : Natural;
      Bytes_Sent   : Unsigned_64;
      Rate_Limited : Boolean := False;
      Retry_After  : Natural := 0);

   procedure Initialize_HTTP_Conn (C : HTTP_Conn_Access);

   procedure Mint_Root_Trace (Ctx : out Traceparent.Trace_Context);

   procedure Flush_Pending_Responses
     (Srv : Server_Access;
      C   : HTTP_Conn_Access);

   procedure Handle_Headers_Event
     (Srv : Server_Access;
      C   : HTTP_Conn_Access;
      Evt : HTTP2.Connection.Inbound_Event);

   procedure Handle_Data_Event
     (Srv     : Server_Access;
      C       : HTTP_Conn_Access;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type);

   procedure Dispatch_Inbound_Event
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access;
      Hdr      : HTTP2.Frames.Frame_Header;
      Evt      : HTTP2.Connection.Inbound_Event;
      Pay_End  : Rx_Len_Type);

   procedure Process_Buffered_Frames
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access);

   procedure Feed_Bytes
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural);

   function Active_HTTP_Count (Srv : Server_Access) return Natural;

   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean);
   procedure Close_HTTP_Conn (Srv : Server_Access; Conn_Idx : Positive);

   procedure Send_Buffered
     (Srv      : Server_Access;
      C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural);

   procedure Start_Streaming
     (Srv         : Server_Access;
      C           : HTTP_Conn_Access;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      HTTP_Status : HTTP2_Router.Types.HTTP_Status_Code;
      Headers     : HTTP2.HPACK.Field_List;
      Stream_Tag  : Interfaces.Unsigned_32;
      Head_Only   : Boolean);

   procedure Notify_Response_Emit
     (Srv             : Server_Access;
      SID             : HTTP2.Types.Non_Zero_Stream_ID;
      Method          : HTTP2_Router.Types.HTTP_Method;
      Path            : HTTP2_Router.Types.Bounded_Path;
      HTTP_Status     : HTTP2_Router.Types.HTTP_Status_Code;
      Bytes_Sent      : Unsigned_64;
      Short_Circuited : Boolean := False);

   procedure Execute_Next_Action
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index);

   procedure Dispatch_Matched_Request
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index;
      Body_Len : Inbound_Body_Len_Type;
      Overflow : Boolean);

   procedure Expire_Stream_Slot
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index);

   procedure Check_Stream_Deadlines (Srv : Server_Access);

   procedure Earliest_Stream_Deadline_Rem_Ms
     (Srv     : Server_Access;
      Now_Ms  : Unsigned_64;
      Has_DL  : out Boolean;
      Best_Ms : out Natural);

   procedure Drain_Pending_Requests
     (Srv      : Server_Access;
      Conn_Idx : Positive);

   procedure Deliver_DB_Replies (Srv : Server_Access);
   procedure Accept_Pending_Clients (Srv : Server_Access);
   procedure Handle_HTTP_IO
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Revents  : Interfaces.C.short);
   procedure Begin_Graceful_Shutdown (Srv : Server_Access);
   function All_Drained (Srv : Server_Access) return Boolean;

   procedure Reset_Slot_With_Shell
     (C    : HTTP_Conn_Access;
      Slot : Session_Slot_Index)
   is
   begin
      Reset_Stream_Slot (C.Core.Slots (Slot));
      C.Slot_Ctx (Slot)     := Empty_Context;
      C.Slot_Started (Slot) := Time_First;
   end Reset_Slot_With_Shell;

   procedure Emit_Access_Log
     (Meta         : App.Request_Metadata;
      Started_At   : Time;
      Status       : Natural;
      Bytes_Sent   : Unsigned_64;
      Rate_Limited : Boolean := False;
      Retry_After  : Natural := 0)
   is
      Now_Mono : constant Time := Clock;
      Elapsed  : Duration;
      Lat_Ms   : Unsigned_64 := 0;
      Sec      : Integer_64;
      Ms       : Natural;
      Item     : Logger.Access_Log_Entry;
   begin
      POSIX.Current_Wall_Time (Sec, Ms);
      if Now_Mono > Started_At then
         Elapsed := To_Duration (Now_Mono - Started_At);
         if Elapsed > 0.0 then
            Lat_Ms := Unsigned_64 (Long_Long_Integer (Elapsed * 1_000.0));
         end if;
      end if;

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

   procedure Initialize_HTTP_Conn (C : HTTP_Conn_Access) is
      Init_OK : Boolean;
   begin
      Initialize_Conn_Core (C.Core, Init_OK);
      pragma Unreferenced (Init_OK);
      for I in Session_Slot_Index loop
         C.Slot_Ctx (I)     := Empty_Context;
         C.Slot_Started (I) := Time_First;
      end loop;
   end Initialize_HTTP_Conn;

   procedure Mint_Root_Trace (Ctx : out Traceparent.Trace_Context) is
      Rand_Raw    : PG_Wire.Types.Octet_Array (1 .. 24) := [others => 0];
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

   procedure Flush_Pending_Responses
     (Srv : Server_Access;
      C   : HTTP_Conn_Access)
   is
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
         exit when C.Core.Conn.State = HTTP2.Connection.Closed;
         if C.Core.Slots (I).Phase = Slot_Streaming_Response then
            for Pump_Iter in 1 .. 8 loop
               exit when C.Core.Conn.State = HTTP2.Connection.Closed;
               exit when C.Core.Slots (I).Phase /= Slot_Streaming_Response;

               Step_Streaming_Slot
                 (C.Core, I, Need_Refill, Sent_Any, Completed, Reset_Now);
               if Need_Refill then
                  declare
                     Prod_Len  : Natural := 0;
                     Prod_Done : Boolean := True;
                  begin
                     Srv.Handlers.On_Stream_Chunk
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
                  C.Last_Activity := Clock;
               end if;

               if Completed then
                  Emit_Access_Log
                    (C.Core.Slots (I).Meta,
                     C.Slot_Started (I),
                     Natural (C.Core.Slots (I).Stream_Status),
                     C.Core.Slots (I).Stream_Bytes_Sent);
                  Notify_Response_Emit
                    (Srv, C.Core.Slots (I).ID,
                     C.Core.Slots (I).Head.Method,
                     C.Core.Slots (I).Head.Path,
                     C.Core.Slots (I).Stream_Status,
                     C.Core.Slots (I).Stream_Bytes_Sent);
               end if;

               if Reset_Now then
                  Reset_Slot_With_Shell (C, I);
                  exit;
               end if;

               exit when not Sent_Any;
               exit when Tx_Buf_Cap - C.Core.Tx_Len <
                 HTTP2.Connection.Max_Outbound_Buffer_Size;
            end loop;
         end if;
      end loop;
   end Flush_Pending_Responses;

   procedure Handle_Headers_Event
     (Srv : Server_Access;
      C   : HTTP_Conn_Access;
      Evt : HTTP2.Connection.Inbound_Event)
   is
      SID       : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : Boolean;
      Allocated : Boolean;
      Slot      : Session_Slot_Index;
      Head      : HTTP2_Router.Types.Request_Head;
      Meta      : App.Request_Metadata;
      M         : HTTP2_Router.Dispatch.Match_Result;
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
         HTTP2_Router.Dispatch.Match_Request_Head (Srv.Table, Head, M);
         Init_New_Stream_Slot
           (C          => C.Core,
            SID        => SID,
            Head       => Head,
            Meta       => Meta,
            Match      => M,
            End_Stream => Evt.End_Stream,
            Now_Ms     => Unsigned_64 (POSIX.Current_Monotonic_Ms),
            Timeout_Ms => Srv.Cfg.Request_Timeout_Ms,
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
         C.Slot_Started (Slot) := Clock;
         C.Slot_Ctx (Slot)     := Empty_Context;
      else
         if Evt.End_Stream
           and then C.Core.Slots (Slot).Phase = Slot_Receiving_Body
         then
            if Should_Stream_Inbound
                 (Srv.Handlers.On_Request_Chunk /=
                    Default_On_Request_Chunk'Access,
                  C.Core.Slots (Slot).Match)
              and then not C.Core.Slots (Slot).Inbound_Aborted
            then
               declare
                  Aborted : Boolean := False;
               begin
                  Active_Request_Fields     := C.Slot_Fields (Slot);
                  Active_Request_Trace      :=
                    C.Core.Slots (Slot).Meta.Traceparent_Ctx;
                  Active_Request_Tracestate :=
                    C.Core.Slots (Slot).Meta.Tracestate;
                  Srv.Handlers.On_Request_Chunk
                    (Match        => C.Core.Slots (Slot).Match,
                     Head         => C.Core.Slots (Slot).Head,
                     Chunk        =>
                       C.Core.Slots (Slot).Body_Buf
                         (1 .. C.Core.Slots (Slot).Body_Len),
                     Is_Final     => True,
                     Ctx          => C.Slot_Ctx (Slot),
                     Abort_Stream => Aborted);
                  Active_Request_Fields     := null;
                  Active_Request_Trace      := Traceparent.Empty_Trace_Context;
                  Active_Request_Tracestate := Traceparent.Empty_Tracestate;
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

   procedure Handle_Data_Event
     (Srv     : Server_Access;
      C       : HTTP_Conn_Access;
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
                   (Srv.Handlers.On_Request_Chunk /=
                      Default_On_Request_Chunk'Access,
                    C.Core.Slots (A_Slot).Match)
      then
         if Evt.Data_Length > 0
           and then not C.Core.Slots (A_Slot).Inbound_Aborted
         then
            declare
               Data_Start : constant Natural :=
                 HTTP2.Types.Frame_Header_Size
                 + Natural (Evt.Data_Offset) + 1;
               Data_Len   : constant Natural := Natural (Evt.Data_Length);
               Pay_Off    : Natural := 0;
               B_Len      : Natural := C.Core.Slots (A_Slot).Body_Len;
               Flush_Now  : Boolean := False;
               Aborted    : Boolean := False;
            begin
               if Data_Len <= Pay_End
                 and then Data_Start - 1 <= Pay_End - Data_Len
               then
                  while Pay_Off < Data_Len
                    and then not C.Core.Slots (A_Slot).Inbound_Aborted
                  loop
                     Step_Streaming_Data
                       (Buf            => C.Core.Slots (A_Slot).Body_Buf,
                        Body_Len       => B_Len,
                        Slot_Cap       => Max_Inbound_Body_Bytes,
                        Payload        => C.Core.Rx_Buf
                          (Data_Start .. Data_Start + Data_Len - 1),
                        Payload_Offset => Pay_Off,
                        Flush_Needed   => Flush_Now);
                     C.Core.Slots (A_Slot).Body_Len := B_Len;
                     if Flush_Now then
                        Active_Request_Fields     := C.Slot_Fields (A_Slot);
                        Active_Request_Trace      :=
                          C.Core.Slots (A_Slot).Meta.Traceparent_Ctx;
                        Active_Request_Tracestate :=
                          C.Core.Slots (A_Slot).Meta.Tracestate;
                        Srv.Handlers.On_Request_Chunk
                          (Match        => C.Core.Slots (A_Slot).Match,
                           Head         => C.Core.Slots (A_Slot).Head,
                           Chunk        =>
                             C.Core.Slots (A_Slot).Body_Buf (1 .. B_Len),
                           Is_Final     => False,
                           Ctx          => C.Slot_Ctx (A_Slot),
                           Abort_Stream => Aborted);
                        Active_Request_Fields     := null;
                        Active_Request_Trace      :=
                          Traceparent.Empty_Trace_Context;
                        Active_Request_Tracestate :=
                          Traceparent.Empty_Tracestate;
                        C.Core.Slots (A_Slot).Streamed_Inbound := True;
                        B_Len                                  := 0;
                        C.Core.Slots (A_Slot).Body_Len         := 0;
                        if Aborted then
                           C.Core.Slots (A_Slot).Inbound_Aborted := True;
                           C.Core.Slots (A_Slot).Body_Overflowed := True;
                        end if;
                     end if;
                  end loop;
               end if;
            end;
         end if;

         if Evt.End_Stream
           and then not C.Core.Slots (A_Slot).Inbound_Aborted
         then
            declare
               Aborted : Boolean := False;
            begin
               Active_Request_Fields     := C.Slot_Fields (A_Slot);
               Active_Request_Trace      :=
                 C.Core.Slots (A_Slot).Meta.Traceparent_Ctx;
               Active_Request_Tracestate :=
                 C.Core.Slots (A_Slot).Meta.Tracestate;
               Srv.Handlers.On_Request_Chunk
                 (Match        => C.Core.Slots (A_Slot).Match,
                  Head         => C.Core.Slots (A_Slot).Head,
                  Chunk        =>
                    C.Core.Slots (A_Slot).Body_Buf
                      (1 .. C.Core.Slots (A_Slot).Body_Len),
                  Is_Final     => True,
                  Ctx          => C.Slot_Ctx (A_Slot),
                  Abort_Stream => Aborted);
               Active_Request_Fields     := null;
               Active_Request_Trace      := Traceparent.Empty_Trace_Context;
               Active_Request_Tracestate := Traceparent.Empty_Tracestate;
               C.Core.Slots (A_Slot).Streamed_Inbound := True;
               C.Core.Slots (A_Slot).Body_Len         := 0;
               if Aborted then
                  C.Core.Slots (A_Slot).Inbound_Aborted := True;
                  C.Core.Slots (A_Slot).Body_Overflowed := True;
               end if;
            end;
         end if;

         if Evt.End_Stream
           and then C.Core.Slots (A_Slot).Phase = Slot_Receiving_Body
         then
            C.Core.Slots (A_Slot).Phase := Slot_Pending_App;
         end if;
      else
         Apply_Buffered_Data_Frame (C.Core, A_Slot, Evt, Pay_End);
      end if;
   end Handle_Data_Event;

   procedure Dispatch_Inbound_Event
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access;
      Hdr      : HTTP2.Frames.Frame_Header;
      Evt      : HTTP2.Connection.Inbound_Event;
      Pay_End  : Rx_Len_Type)
   is
      Was_Found   : Boolean;
      Cancel_DB   : Boolean;
      Abort_Tx    : Boolean;
      Cancel_HTTP : Boolean;
      Reset_Slot  : Session_Slot_Index;
   begin
      case Evt.Kind is
         when HTTP2.Connection.Event_Headers_Received =>
            Handle_Headers_Event (Srv, C, Evt);

         when HTTP2.Connection.Event_Data_Received =>
            Handle_Data_Event (Srv, C, Hdr, Evt, Pay_End);

         when HTTP2.Connection.Event_RST_Stream_Received
            | HTTP2.Connection.Event_Stream_Error =>
            if Evt.Stream /= HTTP2.Types.Connection_Stream_ID then
               declare
                  SID : constant HTTP2.Types.Non_Zero_Stream_ID :=
                    HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream);
               begin
                  Apply_Stream_Reset_Or_Error
                    (C.Core, SID, Was_Found, Cancel_DB, Abort_Tx,
                     Cancel_HTTP, Reset_Slot);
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
                     C.Slot_Ctx (Reset_Slot)     := Empty_Context;
                     C.Slot_Started (Reset_Slot) := Time_First;
                  end if;
               end;
            end if;

         when HTTP2.Connection.Event_GoAway_Received =>
            C.Core.Peer_GoAway := True;

         when HTTP2.Connection.Event_Connection_Error =>
            Apply_Connection_Error (C.Core, Evt.Status.Conn_Err_Code);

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
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access)
   is
      Has_Frame : Boolean;
      Hdr       : HTTP2.Frames.Frame_Header;
      Evt       : HTTP2.Connection.Inbound_Event;
      Total_Len : Rx_Len_Type;
   begin
      loop
         Pop_Next_Frame (C.Core, Has_Frame, Hdr, Evt, Total_Len);
         exit when not Has_Frame;
         Dispatch_Inbound_Event (Srv, Conn_Idx, C, Hdr, Evt, Total_Len);
         Consume_Rx_Frame (C.Core, Total_Len);
      end loop;
   end Process_Buffered_Frames;

   procedure Feed_Bytes
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      C        : HTTP_Conn_Access;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural)
   is
   begin
      Append_Rx_Bytes (C.Core, Input, Consumed);

      if not C.Core.Preface_Done then
         Check_Preface (C.Core);
      end if;

      if C.Core.Preface_Done and then not C.Core.Should_Close then
         Process_Buffered_Frames (Srv, Conn_Idx, C);
         Flush_Pending_Responses (Srv, C);
      end if;
   end Feed_Bytes;

   function Active_HTTP_Count (Srv : Server_Access) return Natural is
      Cnt : Natural := 0;
   begin
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null and then Srv.Conns (I).Core.Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Active_HTTP_Count;

   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean) is
      Written : Natural;
      WBlock  : Boolean;
      Step_OK : Boolean;
   begin
      OK := True;
      Pull_Outbound (C.Core);
      while C.FD /= POSIX.Invalid_FD and then C.Core.Tx_Len > 0 loop
         POSIX.Write_Non_Blocking
           (C.FD, C.Core.Tx_Buf, C.Core.Tx_Len, Written, WBlock, Step_OK);
         if not Step_OK then
            OK := False;
            return;
         end if;
         exit when WBlock or else Written = 0;
         Consume_Tx_Bytes (C.Core, Written);
         C.Last_Activity := Clock;
         Pull_Outbound (C.Core);
      end loop;
   end Flush_HTTP_Tx;

   procedure Close_HTTP_Conn (Srv : Server_Access; Conn_Idx : Positive) is
      C : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
   begin
      if C = null or else not C.Core.Active then
         return;
      end if;

      PG_Driver.Cancel_For_HTTP_Connection (Srv.PG, Conn_Idx);
      HTTP_Client_Driver.Cancel_For_HTTP_Connection (Srv.Out_HTTP, Conn_Idx);
      C.Core.Pending_DB   := 0;
      C.Core.Pending_HTTP := 0;

      for I in Session_Slot_Index loop
         Reset_Slot_With_Shell (C, I);
      end loop;

      if C.FD /= POSIX.Invalid_FD then
         POSIX.Shutdown_Write (C.FD);
         POSIX.Close_FD (C.FD);
      end if;

      C.Core.Active         := False;
      C.Core.Tx_Len         := 0;
      C.Core.Peer_IP_Len    := 0;
      C.Core.GoAway_Queued  := False;
      C.Core.Close_After_Tx := False;
   end Close_HTTP_Conn;

   procedure Send_Buffered
     (Srv      : Server_Access;
      C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural)
   is
      pragma Unreferenced (Srv);
      Reset_Ctx  : Boolean;
      Reset_Slot : Session_Slot_Index;
   begin
      Queue_Buffered_Response
        (C.Core, SID, Headers, Body_Buf, Body_Len, Reset_Ctx, Reset_Slot);
      if Reset_Ctx then
         C.Slot_Ctx (Reset_Slot) := Empty_Context;
      end if;
   end Send_Buffered;

   procedure Start_Streaming
     (Srv         : Server_Access;
      C           : HTTP_Conn_Access;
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
           (C.Core.Slots (Slot_Used).Meta, C.Slot_Started (Slot_Used),
            Natural (HTTP_Status), 0);
         Notify_Response_Emit
           (Srv, SID, C.Core.Slots (Slot_Used).Head.Method,
            C.Core.Slots (Slot_Used).Head.Path, HTTP_Status, 0);
         Reset_Slot_With_Shell (C, Slot_Used);
         return;
      end if;
      Flush_Pending_Responses (Srv, C);
      Pull_Outbound (C.Core);
   end Start_Streaming;

   procedure Notify_Response_Emit
     (Srv             : Server_Access;
      SID             : HTTP2.Types.Non_Zero_Stream_ID;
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
      Srv.Bookends.On_Response_Emit (Resp);
   end Notify_Response_Emit;

   function Current_Request_Trace
     return HTTP2_Webserver.Traceparent.Trace_Context
   is
   begin
      return Active_Request_Trace;
   end Current_Request_Trace;

   function Current_Request_Tracestate
     return HTTP2_Webserver.Traceparent.Bounded_Tracestate
   is
   begin
      return Active_Request_Tracestate;
   end Current_Request_Tracestate;

   function Current_Request_Headers return HTTP2.HPACK.Field_List is
   begin
      if Active_Request_Fields /= null then
         return Active_Request_Fields.all;
      else
         return HTTP2.HPACK.Empty_Field_List;
      end if;
   end Current_Request_Headers;

   procedure Get_Current_Request_Headers
     (Fields : out HTTP2.HPACK.Field_List)
   is
   begin
      if Active_Request_Fields /= null then
         Fields := Active_Request_Fields.all;
      else
         Fields := HTTP2.HPACK.Empty_Field_List;
      end if;
   end Get_Current_Request_Headers;

   procedure Find_Current_Request_Header
     (Name      : String;
      Value     : out String;
      Value_Len : out Natural;
      Found     : out Boolean)
   is
      Idx : HTTP2.HPACK.Field_Index;
   begin
      Value     := [others => ' '];
      Value_Len := 0;
      Found     := False;
      if Active_Request_Fields = null then
         return;
      end if;
      HTTP_Client.Types.Find_Header
        (Active_Request_Fields.all, Name, Found, Idx);
      if not Found then
         return;
      end if;
      declare
         Val : constant HTTP2.Types.Octet_Array :=
           HTTP2.HPACK.Field_Value (Active_Request_Fields.all, Idx);
      begin
         if Val'Length > Value'Length then
            Found := False;
            return;
         end if;
         for I in 0 .. Val'Length - 1 loop
            Value (Value'First + I) := Character'Val (Val (Val'First + I));
         end loop;
         Value_Len := Val'Length;
      end;
   end Find_Current_Request_Header;

   procedure Default_On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Stream_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Match, Request_Body, Body_Overflowed, Ctx, PG_Query, Out_Body);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := HTTP2_Router.Types.Status_404_Not_Found;
      App.Build_Service_Error_Response
        (Next.HTTP_Status, "not_found", Head_Only,
         Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
   end Default_On_Request;

   procedure Default_On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Stream_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Query_Tag, Outcome, PG_Bytes, Ctx, PG_Query, Out_Body);
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := HTTP2_Router.Types.Status_500_Internal_Server_Error;
      App.Build_Service_Error_Response
        (Next.HTTP_Status, "db_handler_unconfigured", Head_Only,
         Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
   end Default_On_DB_Reply;

   procedure Default_On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Stream_Context;
      Next          : out Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Request_Tag, Outcome, Upstream_Body, Ctx, PG_Query, Out_Body);
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := HTTP2_Router.Types.Status_500_Internal_Server_Error;
      App.Build_Service_Error_Response
        (Next.HTTP_Status, "http_handler_unconfigured", Head_Only,
         Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
   end Default_On_HTTP_Reply;

   procedure Default_On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean)
   is
      pragma Unreferenced (Stream_Tag, Ctx);
   begin
      Chunk_Buf := [others => 0];
      Chunk_Len := 0;
      Done      := True;
   end Default_On_Stream_Chunk;

   procedure Default_On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Stream_Context;
      Abort_Stream : out Boolean)
   is
      pragma Unreferenced (Match, Head, Chunk, Is_Final, Ctx);
   begin
      Abort_Stream := False;
   end Default_On_Request_Chunk;

   procedure Execute_Next_Action
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        C.Core.Slots (Slot_Idx).ID;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        C.Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        C.Core.Slots (Slot_Idx).Meta;
      Started_At : constant Time := C.Slot_Started (Slot_Idx);
      Head_Only  : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Allowed    : Boolean;
      Accepted   : Boolean;
      Resp_Len   : Natural;
      Empty_PG   : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
        [others => 0];
      Empty_HTTP : constant HTTP2.Types.Octet_Array (1 .. 0) :=
        [others => 0];
   begin
      loop
         Advance_Step
           (C.Core.Slots (Slot_Idx).Steps, Srv.Scratch_Next.Kind, Allowed);
         if not Allowed then
            Logger.Log_Event
              (Logger.Severity_ERROR, "workflow_step_limit",
               "Request exceeded Max_Steps_Per_Request");
            PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
            App.Build_Service_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "max_workflow_steps_exceeded", Head_Only,
               Srv.Scratch_Next.Resp_Headers, Srv.Scratch_Resp, Resp_Len);
            Send_Buffered
              (Srv, C, SID, Srv.Scratch_Next.Resp_Headers,
               Srv.Scratch_Resp, Resp_Len);
            Emit_Access_Log
              (Meta, Started_At, 500, Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (Srv, SID, Head.Method, Head.Path,
               HTTP2_Router.Types.Status_500_Internal_Server_Error,
               Unsigned_64 (Resp_Len));
            return;
         end if;

         case Srv.Scratch_Next.Kind is
            when Action_Respond =>
               PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
               Send_Buffered
                 (Srv, C, SID, Srv.Scratch_Next.Resp_Headers,
                  Srv.Scratch_Resp, Srv.Scratch_Next.Resp_Body_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Srv.Scratch_Next.HTTP_Status),
                  Unsigned_64 (Srv.Scratch_Next.Resp_Body_Len));
               Notify_Response_Emit
                 (Srv, SID, Head.Method, Head.Path,
                  Srv.Scratch_Next.HTTP_Status,
                  Unsigned_64 (Srv.Scratch_Next.Resp_Body_Len));
               return;

            when Action_Stream_Response =>
               PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
               Start_Streaming
                 (Srv, C, SID,
                  Srv.Scratch_Next.HTTP_Status,
                  Srv.Scratch_Next.Resp_Headers,
                  Srv.Scratch_Next.Stream_Tag,
                  Head_Only);
               return;

            when Action_Query_DB
               | Action_Tx_Begin
               | Action_Tx_Query
               | Action_Tx_Commit
               | Action_Tx_Rollback =>
               declare
                  Now_Ms : constant Unsigned_64 :=
                    Unsigned_64 (POSIX.Current_Monotonic_Ms);
                  Rem_Ms : constant Natural :=
                    (if C.Core.Slots (Slot_Idx).Has_Deadline
                     then Remaining_Budget_Ms
                            (Now_Ms, C.Core.Slots (Slot_Idx).Deadline_Ms)
                     else Srv.Cfg.Request_Timeout_Ms);
               begin
                  if Rem_Ms = 0 then
                     Expire_Stream_Slot (Srv, Conn_Idx, Slot_Idx);
                     return;
                  end if;

                  case Srv.Scratch_Next.Kind is
                     when Action_Query_DB =>
                        PG_Driver.Submit_Query
                          (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                           Head_Only, Srv.Scratch_PG,
                           Srv.Scratch_Next.PG_Query_Len, Accepted,
                           Timeout_Ms => Rem_Ms);
                     when Action_Tx_Begin =>
                        PG_Driver.Submit_Tx_Begin
                          (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                           Head_Only, Accepted,
                           Timeout_Ms => Rem_Ms,
                           Tx_Opts    => Srv.Scratch_Next.Tx_Opts);
                     when Action_Tx_Query =>
                        PG_Driver.Submit_Tx_Query
                          (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                           Head_Only, Srv.Scratch_PG,
                           Srv.Scratch_Next.PG_Query_Len, Accepted,
                           Timeout_Ms => Rem_Ms);
                     when Action_Tx_Commit =>
                        PG_Driver.Submit_Tx_Commit
                          (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                           Head_Only, Accepted,
                           Timeout_Ms => Rem_Ms);
                     when Action_Tx_Rollback =>
                        PG_Driver.Submit_Tx_Rollback
                          (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                           Head_Only, Accepted,
                           Timeout_Ms => Rem_Ms);
                     when others =>
                        Accepted := False;
                  end case;
               end;
               if Accepted then
                  C.Core.Slots (Slot_Idx).Pending_DB := True;
                  C.Core.Pending_DB := Inc_Pending (C.Core.Pending_DB);
                  return;
               else
                  declare
                     Q_Tag    : constant Interfaces.Unsigned_32 :=
                       Srv.Scratch_Next.Query_Tag;
                     Fail_Out : DB_Outcome :=
                       (Succeeded      => False,
                        In_Transaction => False,
                        Tx_Failed      => False,
                        HTTP_Status    =>
                          HTTP2_Router.Types.Status_503_Service_Unavailable,
                        Error_Code     => [others => ' '],
                        Error_Len      => 14);
                  begin
                     Fail_Out.Error_Code (1 .. 14) := "db_unavailable";
                     Srv.Handlers.On_DB_Reply
                       (Query_Tag => Q_Tag,
                        Outcome   => Fail_Out,
                        PG_Bytes  => Empty_PG,
                        Head_Only => Head_Only,
                        Ctx       => C.Slot_Ctx (Slot_Idx),
                        Next      => Srv.Scratch_Next,
                        Resp_Body => Srv.Scratch_Resp,
                        PG_Query  => Srv.Scratch_PG,
                        Out_Body  => Srv.Scratch_Out);
                  end;
               end if;

            when Action_Call_HTTP =>
               declare
                  Now_Ms  : constant Unsigned_64 :=
                    Unsigned_64 (POSIX.Current_Monotonic_Ms);
                  Rem_Ms  : constant Natural :=
                    (if C.Core.Slots (Slot_Idx).Has_Deadline
                     then Remaining_Budget_Ms
                            (Now_Ms, C.Core.Slots (Slot_Idx).Deadline_Ms)
                     else Srv.Cfg.Request_Timeout_Ms);
                  Step_Ms : Positive;
               begin
                  if Rem_Ms = 0 then
                     Expire_Stream_Slot (Srv, Conn_Idx, Slot_Idx);
                     return;
                  end if;
                  Step_Ms := Clamp_Step_Timeout_Ms
                    (Srv.Scratch_Next.Timeout_Ms, Rem_Ms);
                  HTTP_Client_Driver.Submit_Request
                    (Drv               => Srv.Out_HTTP,
                     HTTP_Conn         => Conn_Idx,
                     Stream_ID         => SID,
                     Request_Tag       => Srv.Scratch_Next.Request_Tag,
                     Head_Only         => Head_Only,
                     Req               => Srv.Scratch_Next.Out_Req,
                     Req_Body          => Srv.Scratch_Out,
                     Req_Body_Len      => Srv.Scratch_Next.Out_Body_Len,
                     Proto_Pref        => Srv.Scratch_Next.Proto_Pref,
                     Timeout_Ms        => Step_Ms,
                     CA_File           => Srv.Scratch_Next.CA_File
                       (1 .. Srv.Scratch_Next.CA_File_Len),
                     Parent_Trace      => Meta.Traceparent_Ctx,
                     Accepted          => Accepted,
                     Parent_Tracestate =>
                       (if Meta.Has_Tracestate
                        then Meta.Tracestate
                        else Traceparent.Empty_Tracestate));
               end;
               if Accepted then
                  C.Core.Slots (Slot_Idx).Pending_HTTP := True;
                  C.Core.Pending_HTTP := Inc_Pending (C.Core.Pending_HTTP);
                  return;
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
                     Srv.Handlers.On_HTTP_Reply
                       (Request_Tag   => R_Tag,
                        Outcome       => Fail_Out,
                        Upstream_Body => Empty_HTTP,
                        Head_Only     => Head_Only,
                        Ctx           => C.Slot_Ctx (Slot_Idx),
                        Next          => Srv.Scratch_Next,
                        Resp_Body     => Srv.Scratch_Resp,
                        PG_Query      => Srv.Scratch_PG,
                        Out_Body      => Srv.Scratch_Out);
                  end;
               end if;
         end case;
      end loop;
   end Execute_Next_Action;

   procedure Dispatch_Matched_Request
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index;
      Body_Len : Inbound_Body_Len_Type;
      Overflow : Boolean)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        C.Core.Slots (Slot_Idx).ID;
      Match      : constant HTTP2_Router.Dispatch.Match_Result :=
        C.Core.Slots (Slot_Idx).Match;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        C.Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        C.Core.Slots (Slot_Idx).Meta;
      Started_At : constant Time := C.Slot_Started (Slot_Idx);
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Disp_Buf   : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Dispatch.Max_Dispatch_Error_Body_Size);
   begin
      if Match.Outcome /= HTTP2_Router.Dispatch.Match_OK then
         HTTP2_Router.Dispatch.Build_Dispatch_Error_Response
           (Match, Head.Method, Hdrs, Disp_Buf, Resp_Len);
         Send_Buffered (Srv, C, SID, Hdrs, Disp_Buf, Resp_Len);
         Emit_Access_Log
           (Meta, Started_At, Natural (Match.HTTP_Status),
            Unsigned_64 (Resp_Len));
         Notify_Response_Emit
           (Srv, SID, Head.Method, Head.Path, Match.HTTP_Status,
            Unsigned_64 (Resp_Len));
         return;
      end if;

      Active_Request_Fields     := C.Slot_Fields (Slot_Idx);
      Active_Request_Trace      := Meta.Traceparent_Ctx;
      Active_Request_Tracestate :=
        (if Meta.Has_Tracestate
         then Meta.Tracestate
         else Traceparent.Empty_Tracestate);
      Srv.Handlers.On_Request
        (Match           => Match,
         Head            => Head,
         Request_Body    => Srv.Scratch_Body (1 .. Body_Len),
         Body_Overflowed => Overflow,
         Ctx             => C.Slot_Ctx (Slot_Idx),
         Next            => Srv.Scratch_Next,
         Resp_Body       => Srv.Scratch_Resp,
         PG_Query        => Srv.Scratch_PG,
         Out_Body        => Srv.Scratch_Out);
      Active_Request_Fields     := null;
      Active_Request_Trace      := Traceparent.Empty_Trace_Context;
      Active_Request_Tracestate := Traceparent.Empty_Tracestate;

      Execute_Next_Action (Srv, Conn_Idx, Slot_Idx);
   end Dispatch_Matched_Request;

   procedure Expire_Stream_Slot
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        C.Core.Slots (Slot_Idx).ID;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        C.Core.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        C.Core.Slots (Slot_Idx).Meta;
      Started_At : constant Time := C.Slot_Started (Slot_Idx);
      Head_Only  : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Act        : constant Timeout_Action :=
        Plan_Timeout_Action (C.Core.Slots (Slot_Idx).Phase);
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Stat       : HTTP2.Types.Protocol_Status;
      Send_OK    : Boolean;
   begin
      if Act = Timeout_None then
         return;
      end if;

      Logger.Log_Event
        (Logger.Severity_WARNING, "request_deadline_exceeded",
         "Per-stream request deadline exceeded; returning 504");

      if C.Core.Slots (Slot_Idx).Pending_DB then
         PG_Driver.Cancel_For_Stream (Srv.PG, Conn_Idx, SID);
         C.Core.Slots (Slot_Idx).Pending_DB := False;
         C.Core.Pending_DB := Dec_Pending (C.Core.Pending_DB);
      else
         PG_Driver.Abort_Tx_For_Stream (Srv.PG, Conn_Idx, SID);
      end if;

      if C.Core.Slots (Slot_Idx).Pending_HTTP then
         HTTP_Client_Driver.Cancel_For_Stream (Srv.Out_HTTP, Conn_Idx, SID);
         C.Core.Slots (Slot_Idx).Pending_HTTP := False;
         C.Core.Pending_HTTP := Dec_Pending (C.Core.Pending_HTTP);
      end if;

      case Act is
         when Timeout_Send_504 =>
            App.Build_Service_Error_Response
              (App.Status_504_Gateway_Timeout, "request_timeout", Head_Only,
               Hdrs, Srv.Scratch_Resp, Resp_Len);
            Send_Buffered (Srv, C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            Emit_Access_Log
              (Meta, Started_At, Natural (App.Status_504_Gateway_Timeout),
               Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (Srv, SID, Head.Method, Head.Path,
               App.Status_504_Gateway_Timeout, Unsigned_64 (Resp_Len));
            Flush_HTTP_Tx (C, Send_OK);
            if not Send_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
            end if;

         when Timeout_Reset_Stream =>
            if C.Core.Conn.State /= HTTP2.Connection.Closed then
               HTTP2.Connection.Queue_RST_Stream
                 (C.Core.Conn, SID, HTTP2.Types.Err_Cancel, Stat);
               if not HTTP2.Types.Is_OK (Stat) then
                  null;
               end if;
            end if;
            Reset_Slot_With_Shell (C, Slot_Idx);
            Flush_HTTP_Tx (C, Send_OK);
            if not Send_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
            end if;

         when Timeout_None =>
            null;
      end case;
   end Expire_Stream_Slot;

   procedure Check_Stream_Deadlines (Srv : Server_Access) is
      Now_Ms : constant Unsigned_64 :=
        Unsigned_64 (POSIX.Current_Monotonic_Ms);
   begin
      for I in Srv.Conns'Range loop
         declare
            C : constant HTTP_Conn_Access := Srv.Conns (I);
         begin
            if C /= null and then C.Core.Active then
               for S in Session_Slot_Index loop
                  exit when not C.Core.Active;
                  if C.Core.Slots (S).Phase /= Slot_Unused
                    and then Is_Deadline_Expired
                               (C.Core.Slots (S).Has_Deadline, Now_Ms,
                                C.Core.Slots (S).Deadline_Ms)
                  then
                     Expire_Stream_Slot (Srv, I, S);
                  end if;
               end loop;
            end if;
         end;
      end loop;
   end Check_Stream_Deadlines;

   procedure Earliest_Stream_Deadline_Rem_Ms
     (Srv     : Server_Access;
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
     (Srv      : Server_Access;
      Conn_Idx : Positive)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Slot_Idx   : Natural;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Match      : HTTP2_Router.Dispatch.Match_Result;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_At : Time;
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
         Slot_Idx := 0;
         for I in Session_Slot_Index loop
            if C.Core.Slots (I).Phase = Slot_Pending_App then
               Slot_Idx := I;
               exit;
            end if;
         end loop;
         exit when Slot_Idx = 0;

         SID        := C.Core.Slots (Slot_Idx).ID;
         Match      := C.Core.Slots (Slot_Idx).Match;
         Head       := C.Core.Slots (Slot_Idx).Head;
         Meta       := C.Core.Slots (Slot_Idx).Meta;
         Started_At := C.Slot_Started (Slot_Idx);
         Body_Len   := C.Core.Slots (Slot_Idx).Body_Len;
         Overflow   := C.Core.Slots (Slot_Idx).Body_Overflowed;
         for K in 0 .. Body_Len - 1 loop
            Srv.Scratch_Body (1 + K) :=
              C.Core.Slots (Slot_Idx).Body_Buf (1 + K);
         end loop;
         C.Core.Slots (Slot_Idx).Phase    := Slot_Streaming_External;
         C.Core.Slots (Slot_Idx).Body_Len := 0;
         if not C.Core.Slots (Slot_Idx).Streamed_Inbound then
            C.Slot_Ctx (Slot_Idx) := Empty_Context;
         end if;
         C.Core.Slots (Slot_Idx).Steps    := 0;
         C.Last_Activity                  := Clock;
         Head_Only := (Head.Method = HTTP2_Router.Types.Method_HEAD);

         --  0. Global outer entry bookend (before pipeline entry).
         Req_Info := Build_Bookend_Request_Info (SID, Head, Meta, Match);
         Srv.Bookends.On_Request_Enter (Req_Info, Enter_Dec);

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
            Send_Buffered (Srv, C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            Emit_Access_Log
              (Meta, Started_At, Natural (Enter_Dec.HTTP_Status),
               Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (Srv, SID, Head.Method, Head.Path, Enter_Dec.HTTP_Status,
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
            Send_Buffered (Srv, C, SID, Hdrs, Health_Buf, Resp_Len);
            Emit_Access_Log
              (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            Notify_Response_Emit
              (Srv, SID, Head.Method, Head.Path, Code, Unsigned_64 (Resp_Len));

         --  2. Enforce per-instance rate limit for all non-exempt requests.
         elsif Srv.Cfg.Rate_Limit_Enabled then
            App.Resolve_Client_Key
              (Meta, C.Core.Peer_IP (1 .. C.Core.Peer_IP_Len), Client_Key);
            Rule := Rate_Limiter.Types.Make_Policy
              (Limit          => Srv.Cfg.Rate_Limit_Requests,
               Window_Seconds => Srv.Cfg.Rate_Limit_Window_S);
            App.Client_Rate_Limiter.Evaluate
              (Srv.Limiter, Client_Key, Rule,
               POSIX.Current_Unix_Seconds, Decision);

            if Rate_Limiter.Types.Is_Throttled (Decision) then
               App.Build_Rate_Limit_Response
                 (Decision.Retry_After_Seconds, Head_Only,
                  Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered (Srv, C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 429, Unsigned_64 (Resp_Len),
                  Rate_Limited => True,
                  Retry_After  => Decision.Retry_After_Seconds);
               Notify_Response_Emit
                 (Srv, SID, Head.Method, Head.Path,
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

   procedure Deliver_DB_Replies (Srv : Server_Access) is
      use type PG_Driver.Completed_Reply_Access;
      use type PG_Driver.PG_Bytes_Access;
      Found      : Boolean;
      Reply      : PG_Driver.Completed_Reply_Access;
      Resp_Buf   : PG_Driver.PG_Bytes_Access;
      Empty_PG   : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
        [others => 0];
      H_Conn     : Positive;
      C          : HTTP_Conn_Access;
      Slot_Found : Boolean;
      Slot_Idx   : Session_Slot_Index;
      Outcome    : DB_Outcome;
   begin
      loop
         PG_Driver.Peek_Completed_Reply (Srv.PG, Found, Reply, Resp_Buf);
         exit when not Found or else Reply = null;

         H_Conn := Reply.HTTP_Conn;
         C      := Srv.Conns (H_Conn);
         if C /= null and then C.Core.Active then
            C.Core.Pending_DB := Dec_Pending (C.Core.Pending_DB);
            C.Last_Activity   := Clock;

            Find_Slot (C.Core.Slots, Reply.Stream_ID, Slot_Found, Slot_Idx);
            if Slot_Found then
               C.Core.Slots (Slot_Idx).Pending_DB := False;
               Outcome :=
                 (Succeeded      => not Reply.Service_Error,
                  In_Transaction => Reply.In_Transaction,
                  Tx_Failed      => Reply.Tx_Failed,
                  HTTP_Status    => Reply.HTTP_Status,
                  Error_Code     => Reply.Error_Code,
                  Error_Len      => Reply.Error_Len);
               Srv.Handlers.On_DB_Reply
                 (Query_Tag => Reply.Query_Tag,
                  Outcome   => Outcome,
                  PG_Bytes  =>
                    (if Reply.Resp_Len > 0 and then Resp_Buf /= null
                     then Resp_Buf (1 .. Reply.Resp_Len)
                     else Empty_PG),
                  Head_Only => Reply.Head_Only,
                  Ctx       => C.Slot_Ctx (Slot_Idx),
                  Next      => Srv.Scratch_Next,
                  Resp_Body => Srv.Scratch_Resp,
                  PG_Query  => Srv.Scratch_PG,
                  Out_Body  => Srv.Scratch_Out);
               PG_Driver.Consume_Completed_Reply (Srv.PG);
               Execute_Next_Action (Srv, H_Conn, Slot_Idx);
            else
               PG_Driver.Consume_Completed_Reply (Srv.PG);
            end if;
         else
            PG_Driver.Consume_Completed_Reply (Srv.PG);
         end if;
      end loop;
   end Deliver_DB_Replies;

   procedure Deliver_HTTP_Replies (Srv : Server_Access);

   procedure Deliver_HTTP_Replies (Srv : Server_Access) is
      use type HTTP_Client_Driver.Completed_HTTP_Reply_Access;
      use type HTTP_Client_Driver.Body_Bytes_Access;
      Found      : Boolean;
      Reply      : HTTP_Client_Driver.Completed_HTTP_Reply_Access;
      Body_Buf   : HTTP_Client_Driver.Body_Bytes_Access;
      Empty_Body : constant HTTP2.Types.Octet_Array (1 .. 0) :=
        [others => 0];
      H_Conn     : Positive;
      C          : HTTP_Conn_Access;
      Slot_Found : Boolean;
      Slot_Idx   : Session_Slot_Index;
   begin
      loop
         HTTP_Client_Driver.Peek_Completed_Reply
           (Srv.Out_HTTP, Found, Reply, Body_Buf);
         exit when not Found or else Reply = null;

         H_Conn := Reply.HTTP_Conn;
         C      := Srv.Conns (H_Conn);
         if C /= null and then C.Core.Active then
            C.Core.Pending_HTTP := Dec_Pending (C.Core.Pending_HTTP);
            C.Last_Activity     := Clock;

            Find_Slot (C.Core.Slots, Reply.Stream_ID, Slot_Found, Slot_Idx);
            if Slot_Found then
               C.Core.Slots (Slot_Idx).Pending_HTTP := False;
               Srv.Handlers.On_HTTP_Reply
                 (Request_Tag   => Reply.Request_Tag,
                  Outcome       => Reply.Outcome,
                  Upstream_Body =>
                    (if Reply.Resp_Body_Len > 0 and then Body_Buf /= null
                     then Body_Buf (1 .. Reply.Resp_Body_Len)
                     else Empty_Body),
                  Head_Only     => Reply.Head_Only,
                  Ctx           => C.Slot_Ctx (Slot_Idx),
                  Next          => Srv.Scratch_Next,
                  Resp_Body     => Srv.Scratch_Resp,
                  PG_Query      => Srv.Scratch_PG,
                  Out_Body      => Srv.Scratch_Out);
               HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
               Execute_Next_Action (Srv, H_Conn, Slot_Idx);
            else
               HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
            end if;
         else
            HTTP_Client_Driver.Consume_Completed_Reply (Srv.Out_HTTP);
         end if;
      end loop;
   end Deliver_HTTP_Replies;

   procedure Accept_Pending_Clients (Srv : Server_Access) is
      Client_FD   : POSIX.FD_Type;
      Peer_IP     : String (1 .. 64);
      Peer_IP_Len : Natural;
      Would_Block : Boolean;
      OK          : Boolean;
      Slot_Idx    : Natural;
   begin
      if Srv.Shutting_Down or else Srv.Listen_FD = POSIX.Invalid_FD then
         return;
      end if;

      loop
         POSIX.Accept_Client
           (Srv.Listen_FD, Client_FD, Peer_IP, Peer_IP_Len, Would_Block, OK);
         exit when not OK or else Would_Block;

         Slot_Idx := 0;
         for I in Srv.Conns'Range loop
            if Srv.Conns (I) = null or else not Srv.Conns (I).Core.Active then
               Slot_Idx := I;
               exit;
            end if;
         end loop;

         if Slot_Idx = 0 then
            POSIX.Close_FD (Client_FD);
         else
            if Srv.Conns (Slot_Idx) = null then
               Srv.Conns (Slot_Idx) := new HTTP_Conn_Slot;
            end if;
            declare
               C       : constant HTTP_Conn_Access := Srv.Conns (Slot_Idx);
               Send_OK : Boolean;
            begin
               Initialize_HTTP_Conn (C);
               C.Core.Active         := True;
               C.FD                  := Client_FD;
               C.Core.Peer_IP        := Peer_IP;
               C.Core.Peer_IP_Len    := Peer_IP_Len;
               C.Last_Activity       := Clock;
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Slot_Idx);
               end if;
            end;
         end if;
      end loop;
   end Accept_Pending_Clients;

   procedure Handle_HTTP_IO
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Revents  : Interfaces.C.short)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Read_Buf   : HTTP2.Types.Octet_Array (1 .. 4_096);
      Empty_Data : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
      N_Read     : Natural;
      EOF        : Boolean;
      WBlock     : Boolean;
      IO_OK      : Boolean;
      Consumed   : Natural;
      Offset     : Natural;
      Send_OK    : Boolean;
   begin
      if C = null or else not C.Core.Active then
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLNVAL) then
         Close_HTTP_Conn (Srv, Conn_Idx);
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLOUT) then
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
         Flush_Pending_Responses (Srv, C);
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLIN)
        or else POSIX.Event_Set (Revents, POSIX.POLLHUP)
        or else POSIX.Event_Set (Revents, POSIX.POLLERR)
      then
         loop
            POSIX.Read_Non_Blocking
              (C.FD, Read_Buf, N_Read, EOF, WBlock, IO_OK);
            if not IO_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
               return;
            end if;
            if EOF then
               Flush_HTTP_Tx (C, Send_OK);
               Close_HTTP_Conn (Srv, Conn_Idx);
               return;
            end if;
            exit when WBlock or else N_Read = 0;

            C.Last_Activity := Clock;
            Offset := 0;
            while Offset < N_Read
              and then not Should_Close_Conn (C.Core)
            loop
               Feed_Bytes
                 (Srv, Conn_Idx, C, Read_Buf (Offset + 1 .. N_Read), Consumed);
               Offset := Offset + Consumed;
               Drain_Pending_Requests (Srv, Conn_Idx);
               Flush_Pending_Responses (Srv, C);
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Conn_Idx);
                  return;
               end if;
               exit when Consumed = 0;
            end loop;

            exit when Should_Close_Conn (C.Core);
         end loop;
      end if;

      for Step in 1 .. 4 loop
         exit when Should_Close_Conn (C.Core);
         exit when C.Core.Rx_Len = 0 and then C.Core.Conn.Out_Len = 0;
         Feed_Bytes (Srv, Conn_Idx, C, Empty_Data, Consumed);
         Drain_Pending_Requests (Srv, Conn_Idx);
         Flush_Pending_Responses (Srv, C);
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
      end loop;

      if Should_Close_Conn (C.Core) then
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK or else C.Core.Tx_Len = 0 then
            Close_HTTP_Conn (Srv, Conn_Idx);
         else
            C.Core.Close_After_Tx := True;
         end if;
      end if;
   end Handle_HTTP_IO;

   procedure Begin_Graceful_Shutdown (Srv : Server_Access) is
      Send_OK : Boolean;
   begin
      if Srv.Shutting_Down then
         return;
      end if;
      Srv.Shutting_Down := True;
      Logger.Log_Event
        (Logger.Severity_INFO, "shutdown_started",
         "Graceful shutdown initiated");
      Srv.Deadline := Clock + Milliseconds (Srv.Cfg.Shutdown_Timeout_Ms);
      POSIX.Close_FD (Srv.Listen_FD);
      PG_Driver.Begin_Shutdown (Srv.PG);

      for I in Srv.Conns'Range loop
         declare
            C : constant HTTP_Conn_Access := Srv.Conns (I);
         begin
            if C /= null and then C.Core.Active then
               Queue_Graceful_GoAway (C.Core);
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, I);
               end if;
            end if;
         end;
      end loop;
   end Begin_Graceful_Shutdown;

   function All_Drained (Srv : Server_Access) return Boolean is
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

   procedure Run
     (Cfg      : Runtime_Config;
      Routes   : HTTP2_Router.Dispatch.Route_Table;
      Handlers : App_Handlers   := Default_Handlers;
      OK       : out Boolean;
      Bookends : Outer_Bookends := Default_Bookends)
   is
      use Interfaces.C;
      Srv          : constant Server_Access := new Server_State;
      Sig_OK       : Boolean;
      Listen_OK    : Boolean;
      Probe_OK     : Boolean;
      Max_Poll_FDs : constant :=
        2 + Max_HTTP_Connections + Max_PG_Servers
        + Max_Outbound_HTTP_Requests + 48;
      FDs          : POSIX.Poll_FD_Array (1 .. Max_Poll_FDs);
      HTTP_Map     : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      PG_Map       : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      Out_Map      : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      Count        : Natural;
      Sig_Pos      : Natural;
      Listen_Pos   : Natural;
      HTTP_First   : Natural;
      HTTP_Last    : Natural;
      PG_First     : Natural;
      PG_Last      : Natural;
      Out_First    : Natural;
      Out_Last     : Natural;
      Ready        : Integer;
      Poll_OK      : Boolean;
      Got_Sig      : Boolean;
      Timeout_Ms   : Integer;
      Now          : Time;
      Idle_Span    : constant Time_Span := Milliseconds (Cfg.Idle_Timeout_Ms);
      Send_OK      : Boolean;
      Mask         : short;
   begin
      OK := False;
      Srv.Cfg      := Cfg;
      Srv.Bookends := Bookends;
      Srv.Handlers := Handlers;
      Srv.Table    := Routes;
      Ensure_Probe_Routes (Srv.Table, Probe_OK);
      pragma Unreferenced (Probe_OK);
      App.Client_Rate_Table.Initialize (Srv.Limiter);

      POSIX.Setup_Shutdown_Signal_FD (Srv.Sig_FD, Sig_OK);
      if not Sig_OK then
         Logger.Log_Event
           (Logger.Severity_ERROR, "startup_error",
            "Failed to initialize signalfd");
         return;
      end if;

      POSIX.Create_TCP_Listener
        (To_String (Cfg.Host), Cfg.Port, Srv.Listen_FD, Listen_OK);
      if not Listen_OK then
         Logger.Log_Event
           (Logger.Severity_ERROR, "startup_error",
            "Failed to bind " & To_String (Cfg.Host)
            & ":" & Positive'Image (Cfg.Port));
         POSIX.Close_FD (Srv.Sig_FD);
         return;
      end if;

      PG_Driver.Initialize (Srv.PG, Cfg);
      HTTP_Client_Driver.Initialize (Srv.Out_HTTP, Cfg.Outbound_DNS_TTL_S);
      Logger.Log_Event
        (Logger.Severity_INFO, "server_started",
         "Listening on " & To_String (Cfg.Host)
         & ":" & Positive'Image (Cfg.Port));
      OK := True;

      Event_Loop :
      loop
         Check_Stream_Deadlines (Srv);
         PG_Driver.Maintain_Connections (Srv.PG);
         PG_Driver.Check_Timeouts (Srv.PG);
         Deliver_DB_Replies (Srv);
         HTTP_Client_Driver.Check_Timeouts (Srv.Out_HTTP);
         Deliver_HTTP_Replies (Srv);

         Now := Clock;
         for I in Srv.Conns'Range loop
            declare
               C : constant HTTP_Conn_Access := Srv.Conns (I);
            begin
               if C /= null and then C.Core.Active then
                  if C.Core.Close_After_Tx
                    and then C.Core.Tx_Len = 0
                    and then C.Core.Conn.Out_Len = 0
                  then
                     Close_HTTP_Conn (Srv, I);
                  elsif Can_Reap_Idle_Conn
                          (Shutting_Down => Srv.Shutting_Down,
                           Pending_DB    => C.Core.Pending_DB,
                           Pending_HTTP  => C.Core.Pending_HTTP,
                           Tx_Len        => C.Core.Tx_Len,
                           Idle_Elapsed  =>
                             (Now - C.Last_Activity >= Idle_Span))
                  then
                     Close_HTTP_Conn (Srv, I);
                  end if;
               end if;
            end;
         end loop;

         if Srv.Shutting_Down then
            exit Event_Loop when All_Drained (Srv)
              or else Clock >= Srv.Deadline;
         end if;

         Count      := 0;
         Sig_Pos    := 0;
         Listen_Pos := 0;

         if Srv.Sig_FD /= POSIX.Invalid_FD then
            Count := Count + 1;
            Sig_Pos := Count;
            FDs (Count) :=
              (FD => Srv.Sig_FD, Events => POSIX.POLLIN, Revents => 0);
         end if;

         if not Srv.Shutting_Down and then Srv.Listen_FD /= POSIX.Invalid_FD
         then
            Count := Count + 1;
            Listen_Pos := Count;
            FDs (Count) :=
              (FD => Srv.Listen_FD, Events => POSIX.POLLIN, Revents => 0);
         end if;

         HTTP_First := Count + 1;
         HTTP_Last  := Count;
         for I in Srv.Conns'Range loop
            declare
               C : constant HTTP_Conn_Access := Srv.Conns (I);
            begin
               if C /= null and then C.Core.Active then
                  Flush_Pending_Responses (Srv, C);
                  Pull_Outbound (C.Core);
                  if C.Core.Tx_Len > 0 then
                     Mask := short (Unsigned_16 (POSIX.POLLIN)
                                    or Unsigned_16 (POSIX.POLLOUT));
                  else
                     Mask := POSIX.POLLIN;
                  end if;
                  Count := Count + 1;
                  FDs (Count) := (FD => C.FD, Events => Mask, Revents => 0);
                  HTTP_Map (Count) := HTTP2.Types.Octet (I);
                  HTTP_Last := Count;
               end if;
            end;
         end loop;

         PG_Driver.Append_Poll_FDs
           (Srv.PG, FDs, Count, PG_Map, PG_First, PG_Last);
         HTTP_Client_Driver.Append_Poll_FDs
           (Srv.Out_HTTP, FDs, Count, Out_Map, Out_First, Out_Last);

         Timeout_Ms := Integer'Min
           (PG_Driver.Next_Reconnect_Timeout_Ms (Srv.PG, 100),
            HTTP_Client_Driver.Next_Timeout_Ms (Srv.Out_HTTP, 100));

         declare
            Has_Strm_DL  : Boolean;
            Strm_Rem_Ms  : Natural;
            Shut_Rem_Ms  : Natural := 0;
            Now_Mono_Ms  : constant Unsigned_64 :=
              Unsigned_64 (POSIX.Current_Monotonic_Ms);
            Base_Poll_Ms : constant Natural :=
              (if Timeout_Ms > 0 then Natural (Timeout_Ms) else 0);
         begin
            if Srv.Shutting_Down then
               if Clock >= Srv.Deadline then
                  exit Event_Loop;
               end if;
               declare
                  R : constant Integer :=
                    Integer (To_Duration (Srv.Deadline - Clock) * 1_000.0);
               begin
                  Shut_Rem_Ms := (if R > 0 then Natural (R) else 1);
               end;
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
            if Sig_Pos > 0
              and then POSIX.Event_Set (FDs (Sig_Pos).Revents, POSIX.POLLIN)
            then
               POSIX.Drain_Signal_FD (Srv.Sig_FD, Got_Sig);
               if Got_Sig then
                  Begin_Graceful_Shutdown (Srv);
               end if;
            end if;

            if Listen_Pos > 0
              and then POSIX.Event_Set (FDs (Listen_Pos).Revents, POSIX.POLLIN)
            then
               Accept_Pending_Clients (Srv);
            end if;

            if HTTP_Last >= HTTP_First then
               for P in HTTP_First .. HTTP_Last loop
                  if FDs (P).Revents /= 0 then
                     Handle_HTTP_IO
                       (Srv, Positive (HTTP_Map (P)), FDs (P).Revents);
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
         end if;
      end loop Event_Loop;

      for I in Srv.Conns'Range loop
         declare
            C : constant HTTP_Conn_Access := Srv.Conns (I);
         begin
            if C /= null and then C.Core.Active then
               Queue_Final_GoAway (C.Core);
               Flush_HTTP_Tx (C, Send_OK);
               Close_HTTP_Conn (Srv, I);
            end if;
         end;
      end loop;

      HTTP_Client_Driver.Shutdown_And_Close_All (Srv.Out_HTTP);
      PG_Driver.Shutdown_And_Close_All (Srv.PG);
      POSIX.Close_FD (Srv.Listen_FD);
      POSIX.Close_FD (Srv.Sig_FD);
   end Run;

end HTTP2_Webserver.Server;
