--  Implementation of HTTP2_Webserver.Server (SPARK_Mode => Off).
--  Drives HTTP2.Connection directly so raw request headers (X-Forwarded-For,
--  X-Request-ID, X-Cloud-Trace-Context, :method, :path) flow cleanly into
--  rate limiting and zero-allocation structured JSON access logging while
--  preserving exact HTTP2_Router semantics and two-phase GOAWAY SIGTERM drain.

with Ada.Real_Time;
with Interfaces;
with Interfaces.C;
with GNAT.OS_Lib;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.Settings;
with HTTP2.Streams;
with HTTP2.HPACK;
with HTTP2.Connection;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with HTTP2_Router.Health;
with HTTP2_Router.Static_Files;
with PG_Wire.Types;
with PG_Data.Types;
with Rate_Limiter.Types;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.POSIX;
with HTTP2_Webserver.PG_Driver;

package body HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP2_Webserver.Config;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Types.Error_Scope;
   use type HTTP2.Types.Window_Size;
   use type HTTP2.Types.UInt24;
   use type HTTP2.Connection.Connection_State;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Dispatch.Match_Outcome;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;
   use type HTTP2_Router.Static_Files.Path_Validation_Status;
   use type HTTP2_Router.Static_Files.Descriptor_Status;
   use type PG_Data.Types.Data_Status;
   use type PG_Driver.DB_Query_Kind;
   use type POSIX.FD_Type;

   Tx_Buf_Cap          : constant := 65_536;
   Max_Session_Streams : constant := 8;
   Max_Rx_Buffer_Size  : constant := 32_768;
   Max_Rx_Payload_Size : constant :=
     Max_Rx_Buffer_Size - HTTP2.Types.Frame_Header_Size;

   subtype Session_Slot_Index is Positive range 1 .. Max_Session_Streams;
   subtype Rx_Len_Type is Natural range 0 .. Max_Rx_Buffer_Size;
   subtype Rx_Buffer is HTTP2.Types.Octet_Array (1 .. Max_Rx_Buffer_Size);

   type Slot_Phase is
     (Slot_Unused,
      Slot_Receiving_Body,
      Slot_Pending_App,
      Slot_Sending_Buffered,
      Slot_Streaming_External);

   type Stream_Slot is record
      Phase           : Slot_Phase := Slot_Unused;
      ID              : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Head            : HTTP2_Router.Types.Request_Head :=
        HTTP2_Router.Types.Empty_Request_Head;
      Meta            : App.Request_Metadata := App.Empty_Request_Metadata;
      Started_At      : Time := Time_First;
      Match           : HTTP2_Router.Dispatch.Match_Result;
      Body_Buf        : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Request_Body_Size) := [others => 0];
      Body_Len        : HTTP2_Router.Types.Request_Body_Len_Type := 0;
      Body_Overflowed : Boolean := False;
      Resp_Buf        : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Resp_Len        : HTTP2_Router.Types.Response_Body_Len_Type := 0;
      Resp_Sent       : HTTP2_Router.Types.Response_Body_Len_Type := 0;
   end record;

   type Stream_Slot_Array is array (Session_Slot_Index) of Stream_Slot;

   Empty_Slot : constant Stream_Slot :=
     (Phase           => Slot_Unused,
      ID              => 1,
      Head            => HTTP2_Router.Types.Empty_Request_Head,
      Meta            => App.Empty_Request_Metadata,
      Started_At      => Time_First,
      Match           =>
        (Outcome         => HTTP2_Router.Dispatch.Match_Not_Found,
         HTTP_Status     => HTTP2_Router.Types.Status_404_Not_Found,
         Matched_Index   => 0,
         Target          => HTTP2_Router.Dispatch.Target_None,
         Handler         => HTTP2_Router.Dispatch.No_Handler,
         Max_Body_Bytes  => HTTP2_Router.Types.Max_Request_Body_Size,
         Allowed_Methods => HTTP2_Router.Types.No_Methods),
      Body_Buf        => [others => 0],
      Body_Len        => 0,
      Body_Overflowed => False,
      Resp_Buf        => [others => 0],
      Resp_Len        => 0,
      Resp_Sent       => 0);

   type HTTP_Conn_Slot is record
      Active         : Boolean                         := False;
      FD             : POSIX.FD_Type                   := POSIX.Invalid_FD;
      Peer_IP        : String (1 .. 64)                := [others => ' '];
      Peer_IP_Len    : Natural                         := 0;
      Conn           : HTTP2.Connection.Connection;
      Preface_Done   : Boolean                         := False;
      Should_Close   : Boolean                         := False;
      Peer_GoAway    : Boolean                         := False;
      Rx_Buf         : Rx_Buffer                       := [others => 0];
      Rx_Len         : Rx_Len_Type                     := 0;
      Slots          : Stream_Slot_Array               :=
        [others => Empty_Slot];
      Tx_Buf         : HTTP2.Types.Octet_Array (1 .. Tx_Buf_Cap) :=
        [others => 0];
      Tx_Len         : Natural                         := 0;
      Last_Activity  : Time                            := Time_First;
      GoAway_Queued  : Boolean                         := False;
      Close_After_Tx : Boolean                         := False;
      Pending_DB     : Natural                         := 0;
   end record;

   type HTTP_Conn_Access is access HTTP_Conn_Slot;
   type HTTP_Conn_Array is array (1 .. Max_HTTP_Connections) of
     HTTP_Conn_Access;

   type File_Stream_Slot is record
      Active     : Boolean                        := False;
      Conn_Idx   : Positive                       := 1;
      SID        : HTTP2.Types.Non_Zero_Stream_ID := 1;
      FD         : GNAT.OS_Lib.File_Descriptor    := GNAT.OS_Lib.Invalid_FD;
      Desc       : HTTP2_Router.Static_Files.Stream_Descriptor;
      Meta       : App.Request_Metadata           :=
        App.Empty_Request_Metadata;
      Started_At : Time                           := Time_First;
      Bytes_Sent : Unsigned_64                    := 0;
   end record;

   type File_Stream_Array is array (1 .. Max_Active_File_Streams) of
     File_Stream_Slot;

   type In_Flight_DB_Slot is record
      Active     : Boolean                        := False;
      Conn_Idx   : Positive                       := 1;
      SID        : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Meta       : App.Request_Metadata           :=
        App.Empty_Request_Metadata;
      Started_At : Time                           := Time_First;
   end record;

   type In_Flight_DB_Array is array (1 .. Max_PG_Clients) of
     In_Flight_DB_Slot;

   type Server_State is record
      Cfg           : Runtime_Config;
      Table         : HTTP2_Router.Dispatch.Route_Table;
      Static_Cfg    : HTTP2_Router.Static_Files.Static_Mount_Config;
      Limiter       : App.Client_Rate_Table.Rate_Table;
      Listen_FD     : POSIX.FD_Type := POSIX.Invalid_FD;
      Sig_FD        : POSIX.FD_Type := POSIX.Invalid_FD;
      Conns         : HTTP_Conn_Array := [others => null];
      Files         : File_Stream_Array;
      DB_Logs       : In_Flight_DB_Array;
      PG            : PG_Driver.Driver_Access := null;
      Shutting_Down : Boolean := False;
      Deadline      : Time := Time_Last;
      Scratch_Body  : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Request_Body_Size) := [others => 0];
      Scratch_Resp  : HTTP2.Types.Octet_Array (1 .. App.Max_JSON_Resp_Bytes) :=
        [others => 0];
      Scratch_Chunk : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Default_Stream_Chunk_Size) := [others => 0];
      Scratch_PG    : PG_Wire.Types.Octet_Array (1 .. App.Max_DB_Query_Bytes)
        := [others => 0];
   end record;

   type Server_Access is access Server_State;

   procedure Shift_Out
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural);

   procedure Shift_Rx
     (Buf   : in out Rx_Buffer;
      Len   : in out Rx_Len_Type;
      Count : Natural);

   procedure Emit_Access_Log
     (Meta         : App.Request_Metadata;
      Started_At   : Time;
      Status       : Natural;
      Bytes_Sent   : Unsigned_64;
      Rate_Limited : Boolean := False;
      Retry_After  : Natural := 0);

   procedure Record_DB_Log
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Meta       : App.Request_Metadata;
      Started_At : Time);

   procedure Take_DB_Log
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Found      : out Boolean;
      Meta       : out App.Request_Metadata;
      Started_At : out Time);

   procedure Clear_DB_Logs_For_Conn
     (Srv      : Server_Access;
      Conn_Idx : Positive);

   procedure Find_Slot
     (Slots : Stream_Slot_Array;
      SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Found : out Boolean;
      Slot  : out Session_Slot_Index);

   procedure Alloc_Slot
     (Slots : Stream_Slot_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index);

   procedure Initialize_HTTP_Conn (C : HTTP_Conn_Access);

   procedure Flush_Pending_Responses (C : HTTP_Conn_Access);

   procedure Check_Preface (C : HTTP_Conn_Access);

   procedure Handle_Headers_Event
     (Srv   : Server_Access;
      C     : HTTP_Conn_Access;
      Evt   : HTTP2.Connection.Inbound_Event);

   procedure Handle_Data_Event
     (C       : HTTP_Conn_Access;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type);

   procedure Dispatch_Inbound_Event
     (Srv     : Server_Access;
      C       : HTTP_Conn_Access;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type);

   procedure Process_Buffered_Frames
     (Srv : Server_Access;
      C   : HTTP_Conn_Access);

   procedure Feed_Bytes
     (Srv      : Server_Access;
      C        : HTTP_Conn_Access;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural);

   function Should_Close_Conn (C : HTTP_Conn_Access) return Boolean;
   function Has_Pending_Request (C : HTTP_Conn_Access) return Boolean;
   function Active_HTTP_Count (Srv : Server_Access) return Natural;
   function Count_Active_Files
     (Srv      : Server_Access;
      Conn_Idx : Positive) return Natural;
   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean;
   function Is_External_Slot_Open
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Boolean;
   function Available_Send_Window
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Natural;

   procedure Pull_Outbound (C : HTTP_Conn_Access);
   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean);
   procedure Close_File_Stream (Srv : Server_Access; Idx : Positive);
   procedure Close_HTTP_Conn (Srv : Server_Access; Conn_Idx : Positive);

   procedure Send_Buffered
     (C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural);

   procedure Begin_Stream_Response
     (C          : HTTP_Conn_Access;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      End_Stream : Boolean;
      OK         : out Boolean);

   procedure Send_Stream_Chunk
     (C          : HTTP_Conn_Access;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Chunk      : HTTP2.Types.Octet_Array;
      End_Stream : Boolean;
      OK         : out Boolean);

   procedure Dispatch_Static_Request
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_At : Time);

   procedure Drain_Pending_Requests
     (Srv      : Server_Access;
      Conn_Idx : Positive);

   procedure Pump_File_Streams (Srv : Server_Access);
   procedure Deliver_DB_Replies (Srv : Server_Access);
   procedure Accept_Pending_Clients (Srv : Server_Access);
   procedure Handle_HTTP_IO
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Revents  : Interfaces.C.short);
   procedure Begin_Graceful_Shutdown (Srv : Server_Access);
   function All_Drained (Srv : Server_Access) return Boolean;

   procedure Shift_Out
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
   is
      Rem_Len : Natural;
   begin
      if Count = 0 then
         return;
      end if;
      if Count >= Len then
         Len := 0;
         return;
      end if;
      Rem_Len := Len - Count;
      for I in 1 .. Rem_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := Rem_Len;
   end Shift_Out;

   procedure Shift_Rx
     (Buf   : in out Rx_Buffer;
      Len   : in out Rx_Len_Type;
      Count : Natural)
   is
      New_Len : constant Rx_Len_Type := Len - Count;
   begin
      if Count = 0 then
         return;
      end if;
      for I in 1 .. New_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := New_Len;
   end Shift_Rx;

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
      M_Len    : constant Natural :=
        Natural'Min (Meta.Raw_Method.Length, Item.Method'Length);
      P_Len    : constant Natural :=
        Natural'Min (Meta.Raw_Path.Length, Item.Path'Length);
      R_Len    : constant Natural :=
        Natural'Min (Meta.Request_ID.Length, Item.Request_ID'Length);
      T_Len    : constant Natural :=
        Natural'Min (Meta.Trace_Context.Length, Item.Trace'Length);
   begin
      POSIX.Current_Wall_Time (Sec, Ms);
      if Now_Mono > Started_At then
         Elapsed := To_Duration (Now_Mono - Started_At);
         if Elapsed > 0.0 then
            Lat_Ms := Unsigned_64 (Long_Long_Integer (Elapsed * 1_000.0));
         end if;
      end if;

      Item.Severity     := Logger.Severity_For_Status (Status);
      Item.Unix_Seconds := Sec;
      Item.Millis       := Ms;
      Item.Method_Len   := M_Len;
      for I in 1 .. M_Len loop
         Item.Method (I) := Character'Val (Meta.Raw_Method.Data (I));
      end loop;
      Item.Path_Len := P_Len;
      for I in 1 .. P_Len loop
         Item.Path (I) := Character'Val (Meta.Raw_Path.Data (I));
      end loop;
      Item.Status         := Status;
      Item.Latency_Ms     := Lat_Ms;
      Item.Bytes_Sent     := Bytes_Sent;
      Item.Has_Request_ID := Meta.Has_Request_ID and then R_Len > 0;
      Item.Request_ID_Len := R_Len;
      for I in 1 .. R_Len loop
         Item.Request_ID (I) := Character'Val (Meta.Request_ID.Data (I));
      end loop;
      Item.Has_Trace := Meta.Has_Trace and then T_Len > 0;
      Item.Trace_Len := T_Len;
      for I in 1 .. T_Len loop
         Item.Trace (I) := Character'Val (Meta.Trace_Context.Data (I));
      end loop;
      Item.Rate_Limited := Rate_Limited;
      Item.Retry_After  := Retry_After;

      Logger.Log_Access (Item);
   end Emit_Access_Log;

   procedure Record_DB_Log
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Meta       : App.Request_Metadata;
      Started_At : Time)
   is
   begin
      for I in Srv.DB_Logs'Range loop
         if not Srv.DB_Logs (I).Active then
            Srv.DB_Logs (I) :=
              (Active     => True,
               Conn_Idx   => Conn_Idx,
               SID        => SID,
               Meta       => Meta,
               Started_At => Started_At);
            return;
         end if;
      end loop;
   end Record_DB_Log;

   procedure Take_DB_Log
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Found      : out Boolean;
      Meta       : out App.Request_Metadata;
      Started_At : out Time)
   is
   begin
      Found      := False;
      Meta       := App.Empty_Request_Metadata;
      Started_At := Clock;
      for I in Srv.DB_Logs'Range loop
         if Srv.DB_Logs (I).Active
           and then Srv.DB_Logs (I).Conn_Idx = Conn_Idx
           and then Srv.DB_Logs (I).SID = SID
         then
            Found      := True;
            Meta       := Srv.DB_Logs (I).Meta;
            Started_At := Srv.DB_Logs (I).Started_At;
            Srv.DB_Logs (I).Active := False;
            return;
         end if;
      end loop;
   end Take_DB_Log;

   procedure Clear_DB_Logs_For_Conn
     (Srv      : Server_Access;
      Conn_Idx : Positive)
   is
   begin
      for I in Srv.DB_Logs'Range loop
         if Srv.DB_Logs (I).Active
           and then Srv.DB_Logs (I).Conn_Idx = Conn_Idx
         then
            Srv.DB_Logs (I).Active := False;
         end if;
      end loop;
   end Clear_DB_Logs_For_Conn;

   procedure Find_Slot
     (Slots : Stream_Slot_Array;
      SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
   is
   begin
      for I in Session_Slot_Index loop
         if Slots (I).Phase /= Slot_Unused and then Slots (I).ID = SID then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
      Found := False;
      Slot  := 1;
   end Find_Slot;

   procedure Alloc_Slot
     (Slots : Stream_Slot_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
   is
   begin
      for I in Session_Slot_Index loop
         if Slots (I).Phase = Slot_Unused then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
      Found := False;
      Slot  := 1;
   end Alloc_Slot;

   procedure Initialize_HTTP_Conn (C : HTTP_Conn_Access) is
      Entries : constant HTTP2.Settings.Setting_Entry_Array (1 .. 1) :=
        [1 => (ID    => HTTP2.Types.Settings_Max_Concurrent_Streams,
               Value => HTTP2.Types.UInt32 (Max_Session_Streams))];
      Stat    : HTTP2.Types.Protocol_Status;
   begin
      C.Preface_Done := False;
      C.Should_Close := False;
      C.Peer_GoAway  := False;
      C.Rx_Buf       := [others => 0];
      C.Rx_Len       := 0;
      C.Slots        := [others => Empty_Slot];
      HTTP2.Connection.Initialize_With_Settings
        (C.Conn, HTTP2.Types.Server, Entries, Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         C.Should_Close := True;
      end if;
   end Initialize_HTTP_Conn;

   procedure Flush_Pending_Responses (C : HTTP_Conn_Access) is
      S_Found   : Boolean;
      S_Slot    : HTTP2.Streams.Stream_Slot_Index;
      Remaining : Natural;
      Strm_Win  : HTTP2.Types.Window_Size;
      Conn_Win  : Natural;
      Max_F     : Natural;
      Chunk     : Natural;
      Sent      : Natural;
      Is_End    : Boolean;
      Stat      : HTTP2.Types.Protocol_Status;
   begin
      if C.Conn.State = HTTP2.Connection.Closed then
         return;
      end if;

      for I in Session_Slot_Index loop
         exit when C.Conn.State = HTTP2.Connection.Closed;
         if C.Slots (I).Phase = Slot_Sending_Buffered then
            Conn_Win := Natural (C.Conn.Send_Conn_Window);
            exit when Conn_Win = 0;

            HTTP2.Streams.Find_Slot
              (C.Conn.Streams, C.Slots (I).ID, S_Found, S_Slot);
            if not S_Found then
               C.Slots (I) := Empty_Slot;
            else
               Strm_Win := C.Conn.Streams.Entries (S_Slot).Send_Window;
               if Strm_Win > 0 then
                  Remaining := C.Slots (I).Resp_Len - C.Slots (I).Resp_Sent;
                  Max_F := Natural (C.Conn.Peer_Settings.Max_Frame_Size_Val);
                  Chunk := Natural'Min
                    (Remaining,
                     Natural'Min
                       (Max_F, Natural'Min (Conn_Win, Natural (Strm_Win))));
                  if Chunk > 0 then
                     Sent   := C.Slots (I).Resp_Sent;
                     Is_End := (Sent + Chunk = C.Slots (I).Resp_Len);
                     HTTP2.Connection.Queue_Data
                       (C.Conn,
                        C.Slots (I).ID,
                        C.Slots (I).Resp_Buf (Sent + 1 .. Sent + Chunk),
                        End_Stream => Is_End,
                        Status     => Stat);
                     if not HTTP2.Types.Is_OK (Stat) or else Is_End then
                        C.Slots (I) := Empty_Slot;
                     else
                        C.Slots (I).Resp_Sent := Sent + Chunk;
                     end if;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Flush_Pending_Responses;

   procedure Check_Preface (C : HTTP_Conn_Access) is
      Consumed : Natural;
      Stat     : HTTP2.Types.Protocol_Status;
   begin
      if C.Preface_Done
        or else C.Rx_Len < HTTP2.Types.Client_Preface_Length
      then
         return;
      end if;

      HTTP2.Connection.Consume_Client_Preface
        (C.Conn, C.Rx_Buf (1 .. C.Rx_Len), Consumed, Stat);
      if HTTP2.Types.Is_OK (Stat) and then Consumed <= C.Rx_Len then
         Shift_Rx (C.Rx_Buf, C.Rx_Len, Consumed);
         C.Preface_Done := True;
      else
         C.Should_Close := True;
      end if;
   end Check_Preface;

   procedure Handle_Headers_Event
     (Srv : Server_Access;
      C   : HTTP_Conn_Access;
      Evt : HTTP2.Connection.Inbound_Event)
   is
      SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Head  : HTTP2_Router.Types.Request_Head;
      Meta  : App.Request_Metadata;
      M     : HTTP2_Router.Dispatch.Match_Result;
   begin
      if Evt.Stream = HTTP2.Types.Connection_Stream_ID then
         return;
      end if;
      SID := HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream);

      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         Alloc_Slot (C.Slots, Found, Slot);
         if not Found then
            return;
         end if;
         HTTP2_Router.Types.Extract_Request_Head (Evt.Fields, Head);
         App.Extract_Request_Metadata (Evt.Fields, Meta);
         HTTP2_Router.Dispatch.Match_Request_Head (Srv.Table, Head, M);
         C.Slots (Slot) := Empty_Slot;
         C.Slots (Slot).ID         := SID;
         C.Slots (Slot).Head       := Head;
         C.Slots (Slot).Meta       := Meta;
         C.Slots (Slot).Started_At := Clock;
         C.Slots (Slot).Match      := M;
         C.Slots (Slot).Phase      :=
           (if Evt.End_Stream then Slot_Pending_App else Slot_Receiving_Body);
      else
         if Evt.End_Stream
           and then C.Slots (Slot).Phase = Slot_Receiving_Body
         then
            C.Slots (Slot).Phase := Slot_Pending_App;
         end if;
      end if;
   end Handle_Headers_Event;

   procedure Handle_Data_Event
     (C       : HTTP_Conn_Access;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      Stat    : HTTP2.Types.Protocol_Status;
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
      A_Found : Boolean;
      A_Slot  : Session_Slot_Index;
      SID     : HTTP2.Types.Non_Zero_Stream_ID;
      Is_Builtin : Boolean;
   begin
      if Evt.Stream = HTTP2.Types.Connection_Stream_ID then
         return;
      end if;
      SID := HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream);

      if Hdr.Length > 0 and then C.Conn.State /= HTTP2.Connection.Closed then
         if HTTP2.Types.Window_Size (Hdr.Length)
           <= HTTP2.Types.Max_Window_Size - C.Conn.Recv_Conn_Window
         then
            HTTP2.Connection.Queue_Window_Update
              (C.Conn, HTTP2.Types.Connection_Stream_ID,
               HTTP2.Types.Window_Increment (Hdr.Length), Stat);
            if not HTTP2.Types.Is_OK (Stat) then
               C.Should_Close := True;
            end if;
         end if;

         if not Evt.End_Stream then
            HTTP2.Streams.Find_Slot (C.Conn.Streams, SID, S_Found, S_Slot);
            if S_Found
              and then Long_Long_Integer
                         (C.Conn.Streams.Entries (S_Slot).Recv_Window)
                       + Long_Long_Integer (Hdr.Length)
                       <= Long_Long_Integer (HTTP2.Types.Max_Window_Size)
            then
               HTTP2.Connection.Queue_Window_Update
                 (C.Conn, SID,
                  HTTP2.Types.Window_Increment (Hdr.Length), Stat);
               if not HTTP2.Types.Is_OK (Stat)
                 and then Stat.Scope = HTTP2.Types.Connection_Error
               then
                  C.Should_Close := True;
               end if;
            end if;
         end if;
      end if;

      Find_Slot (C.Slots, SID, A_Found, A_Slot);
      if not A_Found then
         return;
      end if;

      Is_Builtin :=
        (C.Slots (A_Slot).Match.Outcome /= HTTP2_Router.Dispatch.Match_OK
         or else C.Slots (A_Slot).Match.Target =
                   HTTP2_Router.Dispatch.Target_Health_Live
         or else C.Slots (A_Slot).Match.Target =
                   HTTP2_Router.Dispatch.Target_Health_Ready
         or else C.Slots (A_Slot).Match.Target =
                   HTTP2_Router.Dispatch.Target_None);

      if C.Slots (A_Slot).Phase = Slot_Receiving_Body
        and then not Is_Builtin
        and then Evt.Data_Length > 0
      then
         declare
            Data_Start : constant Natural :=
              HTTP2.Types.Frame_Header_Size + Natural (Evt.Data_Offset) + 1;
            Data_Len   : constant Natural := Natural (Evt.Data_Length);
            Limit      : constant HTTP2_Router.Types.Request_Body_Len_Type :=
              C.Slots (A_Slot).Match.Max_Body_Bytes;
            Cur_Len    : constant HTTP2_Router.Types.Request_Body_Len_Type :=
              C.Slots (A_Slot).Body_Len;
         begin
            if Data_Len <= Pay_End
              and then Data_Start - 1 <= Pay_End - Data_Len
            then
               if C.Slots (A_Slot).Body_Overflowed
                 or else Data_Len > Limit - Cur_Len
               then
                  C.Slots (A_Slot).Body_Overflowed := True;
               else
                  for I in 0 .. Data_Len - 1 loop
                     C.Slots (A_Slot).Body_Buf (Cur_Len + 1 + I) :=
                       C.Rx_Buf (Data_Start + I);
                  end loop;
                  C.Slots (A_Slot).Body_Len := Cur_Len + Data_Len;
               end if;
            end if;
         end;
      end if;

      if Evt.End_Stream
        and then C.Slots (A_Slot).Phase = Slot_Receiving_Body
      then
         C.Slots (A_Slot).Phase := Slot_Pending_App;
      end if;
   end Handle_Data_Event;

   procedure Dispatch_Inbound_Event
     (Srv     : Server_Access;
      C       : HTTP_Conn_Access;
      Hdr     : HTTP2.Frames.Frame_Header;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      Stat    : HTTP2.Types.Protocol_Status;
      A_Found : Boolean;
      A_Slot  : Session_Slot_Index;
   begin
      case Evt.Kind is
         when HTTP2.Connection.Event_Headers_Received =>
            Handle_Headers_Event (Srv, C, Evt);

         when HTTP2.Connection.Event_Data_Received =>
            Handle_Data_Event (C, Hdr, Evt, Pay_End);

         when HTTP2.Connection.Event_RST_Stream_Received
            | HTTP2.Connection.Event_Stream_Error =>
            if Evt.Stream /= HTTP2.Types.Connection_Stream_ID then
               Find_Slot
                 (C.Slots, HTTP2.Types.Non_Zero_Stream_ID (Evt.Stream),
                  A_Found, A_Slot);
               if A_Found then
                  C.Slots (A_Slot) := Empty_Slot;
               end if;
            end if;

         when HTTP2.Connection.Event_GoAway_Received =>
            C.Peer_GoAway := True;

         when HTTP2.Connection.Event_Connection_Error =>
            if C.Conn.State /= HTTP2.Connection.Closed then
               HTTP2.Connection.Queue_GoAway
                 (C.Conn, C.Conn.Streams.Last_Peer_Stream_ID,
                  Evt.Status.Conn_Err_Code, Stat);
               if not HTTP2.Types.Is_OK (Stat) then
                  C.Conn.State := HTTP2.Connection.Closed;
               end if;
            end if;
            C.Should_Close := True;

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
     (Srv : Server_Access;
      C   : HTTP_Conn_Access)
   is
      Hdr       : HTTP2.Frames.Frame_Header;
      Pay_Len   : Natural;
      Total_Len : Natural;
      Evt       : HTTP2.Connection.Inbound_Event;
      Stat      : HTTP2.Types.Protocol_Status;
   begin
      while C.Preface_Done
        and then not C.Should_Close
        and then C.Conn.State /= HTTP2.Connection.Closed
        and then C.Rx_Len >= HTTP2.Types.Frame_Header_Size
      loop
         Hdr := HTTP2.Frames.Decode_Header
           (C.Rx_Buf (1 .. HTTP2.Types.Frame_Header_Size));

         Pay_Len := Natural (Hdr.Length);
         if Pay_Len > Max_Rx_Payload_Size then
            HTTP2.Connection.Queue_GoAway
              (C.Conn, C.Conn.Streams.Last_Peer_Stream_ID,
               HTTP2.Types.Err_Frame_Size_Error, Stat);
            if not HTTP2.Types.Is_OK (Stat) then
               C.Conn.State := HTTP2.Connection.Closed;
            end if;
            C.Should_Close := True;
            return;
         end if;

         Total_Len := HTTP2.Types.Frame_Header_Size + Pay_Len;
         exit when C.Rx_Len < Total_Len;

         HTTP2.Connection.Process_Frame
           (C.Conn, Hdr,
            C.Rx_Buf (HTTP2.Types.Frame_Header_Size + 1 .. Total_Len), Evt);

         Dispatch_Inbound_Event (Srv, C, Hdr, Evt, Total_Len);
         Shift_Rx (C.Rx_Buf, C.Rx_Len, Total_Len);
      end loop;
   end Process_Buffered_Frames;

   procedure Feed_Bytes
     (Srv      : Server_Access;
      C        : HTTP_Conn_Access;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural)
   is
      Space : constant Natural := Max_Rx_Buffer_Size - C.Rx_Len;
      Copy  : constant Natural := Natural'Min (Space, Input'Length);
   begin
      for I in 0 .. Copy - 1 loop
         C.Rx_Buf (C.Rx_Len + 1 + I) := Input (Input'First + I);
      end loop;
      C.Rx_Len := C.Rx_Len + Copy;
      Consumed := Copy;

      if not C.Preface_Done then
         Check_Preface (C);
      end if;

      if C.Preface_Done and then not C.Should_Close then
         Process_Buffered_Frames (Srv, C);
         Flush_Pending_Responses (C);
      end if;
   end Feed_Bytes;

   function Should_Close_Conn (C : HTTP_Conn_Access) return Boolean is
     (C.Should_Close or else C.Conn.State = HTTP2.Connection.Closed);

   function Has_Pending_Request (C : HTTP_Conn_Access) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase = Slot_Pending_App then
            return True;
         end if;
      end loop;
      return False;
   end Has_Pending_Request;

   function Active_HTTP_Count (Srv : Server_Access) return Natural is
      Cnt : Natural := 0;
   begin
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null and then Srv.Conns (I).Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Active_HTTP_Count;

   function Count_Active_Files
     (Srv      : Server_Access;
      Conn_Idx : Positive) return Natural
   is
      Cnt : Natural := 0;
   begin
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active and then Srv.Files (I).Conn_Idx = Conn_Idx
         then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Count_Active_Files;

   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase /= Slot_Unused then
            return True;
         end if;
      end loop;
      return False;
   end Has_Open_Stream_Slots;

   function Is_External_Slot_Open
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Boolean
   is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase = Slot_Streaming_External
           and then C.Slots (I).ID = SID
         then
            return True;
         end if;
      end loop;
      return False;
   end Is_External_Slot_Open;

   function Available_Send_Window
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Natural
   is
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
      Max_F   : constant Natural :=
        Natural (C.Conn.Peer_Settings.Max_Frame_Size_Val);
      Conn_W  : constant Natural := Natural (C.Conn.Send_Conn_Window);
      Strm_W  : HTTP2.Types.Window_Size;
   begin
      if C.Conn.State = HTTP2.Connection.Closed or else Conn_W = 0 then
         return 0;
      end if;
      HTTP2.Streams.Find_Slot (C.Conn.Streams, SID, S_Found, S_Slot);
      if not S_Found then
         return 0;
      end if;
      Strm_W := C.Conn.Streams.Entries (S_Slot).Send_Window;
      if Strm_W <= 0 then
         return 0;
      end if;
      return Natural'Min (Max_F, Natural'Min (Conn_W, Natural (Strm_W)));
   end Available_Send_Window;

   procedure Pull_Outbound (C : HTTP_Conn_Access) is
      Out_Len : Natural;
   begin
      while C.Conn.Out_Len > 0 loop
         exit when Tx_Buf_Cap - C.Tx_Len <
           HTTP2.Connection.Max_Outbound_Buffer_Size;
         declare
            Out_Buf : HTTP2.Types.Octet_Array
              (1 .. HTTP2.Connection.Max_Outbound_Buffer_Size);
         begin
            HTTP2.Connection.Drain_Outbound (C.Conn, Out_Buf, Out_Len);
            exit when Out_Len = 0;
            for I in 0 .. Out_Len - 1 loop
               C.Tx_Buf (C.Tx_Len + 1 + I) := Out_Buf (1 + I);
            end loop;
            C.Tx_Len := C.Tx_Len + Out_Len;
         end;
      end loop;
   end Pull_Outbound;

   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean) is
      Written : Natural;
      WBlock  : Boolean;
      Step_OK : Boolean;
   begin
      OK := True;
      Pull_Outbound (C);
      while C.FD /= POSIX.Invalid_FD and then C.Tx_Len > 0 loop
         POSIX.Write_Non_Blocking
           (C.FD, C.Tx_Buf, C.Tx_Len, Written, WBlock, Step_OK);
         if not Step_OK then
            OK := False;
            return;
         end if;
         exit when WBlock or else Written = 0;
         Shift_Out (C.Tx_Buf, C.Tx_Len, Written);
         C.Last_Activity := Clock;
         Pull_Outbound (C);
      end loop;
   end Flush_HTTP_Tx;

   procedure Close_File_Stream (Srv : Server_Access; Idx : Positive) is
   begin
      if Srv.Files (Idx).Active then
         Emit_Access_Log
           (Srv.Files (Idx).Meta,
            Srv.Files (Idx).Started_At,
            200,
            Srv.Files (Idx).Bytes_Sent);
         POSIX.Close_File (Srv.Files (Idx).FD);
         Srv.Files (Idx).Active := False;
      end if;
   end Close_File_Stream;

   procedure Close_HTTP_Conn (Srv : Server_Access; Conn_Idx : Positive) is
      C : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
   begin
      if C = null or else not C.Active then
         return;
      end if;

      for I in Srv.Files'Range loop
         if Srv.Files (I).Active and then Srv.Files (I).Conn_Idx = Conn_Idx
         then
            Close_File_Stream (Srv, I);
         end if;
      end loop;

      Clear_DB_Logs_For_Conn (Srv, Conn_Idx);
      PG_Driver.Cancel_For_HTTP_Connection (Srv.PG, Conn_Idx);
      C.Pending_DB := 0;

      if C.FD /= POSIX.Invalid_FD then
         POSIX.Shutdown_Write (C.FD);
         POSIX.Close_FD (C.FD);
      end if;

      C.Active         := False;
      C.Tx_Len         := 0;
      C.Peer_IP_Len    := 0;
      C.GoAway_Queued  := False;
      C.Close_After_Tx := False;
   end Close_HTTP_Conn;

   procedure Send_Buffered
     (C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural)
   is
      Found    : Boolean;
      Slot     : Session_Slot_Index;
      Stat     : HTTP2.Types.Protocol_Status;
      End_Flag : constant Boolean := (Body_Len = 0);
   begin
      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      HTTP2.Connection.Queue_Response_Headers
        (C.Conn, SID, Headers, End_Stream => End_Flag,
         Use_Huffman => True, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         C.Slots (Slot) := Empty_Slot;
         return;
      end if;

      if End_Flag then
         C.Slots (Slot) := Empty_Slot;
         Pull_Outbound (C);
         return;
      end if;

      C.Slots (Slot).Resp_Buf := [others => 0];
      for I in 0 .. Body_Len - 1 loop
         C.Slots (Slot).Resp_Buf (1 + I) := Body_Buf (Body_Buf'First + I);
      end loop;
      C.Slots (Slot).Resp_Len  := Body_Len;
      C.Slots (Slot).Resp_Sent := 0;
      C.Slots (Slot).Phase     := Slot_Sending_Buffered;
      Flush_Pending_Responses (C);
      Pull_Outbound (C);
   end Send_Buffered;

   procedure Begin_Stream_Response
     (C          : HTTP_Conn_Access;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      End_Stream : Boolean;
      OK         : out Boolean)
   is
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Stat  : HTTP2.Types.Protocol_Status;
   begin
      OK := False;
      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      HTTP2.Connection.Queue_Response_Headers
        (C.Conn, SID, Headers, End_Stream => End_Stream,
         Use_Huffman => True, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) or else End_Stream then
         OK := HTTP2.Types.Is_OK (Stat);
         C.Slots (Slot) := Empty_Slot;
         return;
      end if;

      C.Slots (Slot).Phase := Slot_Streaming_External;
      OK := True;
   end Begin_Stream_Response;

   procedure Send_Stream_Chunk
     (C          : HTTP_Conn_Access;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Chunk      : HTTP2.Types.Octet_Array;
      End_Stream : Boolean;
      OK         : out Boolean)
   is
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Stat  : HTTP2.Types.Protocol_Status;
   begin
      OK := False;
      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      HTTP2.Connection.Queue_Data
        (C.Conn, SID, Chunk, End_Stream => End_Stream, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) or else End_Stream then
         OK := HTTP2.Types.Is_OK (Stat);
         C.Slots (Slot) := Empty_Slot;
         return;
      end if;

      OK := True;
   end Send_Stream_Chunk;

   procedure Dispatch_Static_Request
     (Srv        : Server_Access;
      Conn_Idx   : Positive;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : App.Request_Metadata;
      Started_At : Time)
   is
      use HTTP2_Router.Static_Files;
      C         : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Rel_Path  : HTTP2_Router.Types.Bounded_Path;
      P_Stat    : Path_Validation_Status;
      Hdrs      : HTTP2.HPACK.Field_List;
      Body_Len  : Natural;
      File_FD   : GNAT.OS_Lib.File_Descriptor := GNAT.OS_Lib.Invalid_FD;
      File_Size : Unsigned_64 := 0;
      Exists    : Boolean := False;
      IO_OK     : Boolean := True;
      Meta_File : Static_File_Metadata;
      Desc      : Stream_Descriptor;
      HTTP_Code : HTTP2_Router.Types.HTTP_Status_Code;
      D_Stat    : Descriptor_Status;
      Begin_OK  : Boolean;
      Slot_Idx  : Natural := 0;
   begin
      Resolve_Static_Path
        (Srv.Static_Cfg, Head.Path, Head.Path_Too_Long, Rel_Path, P_Stat);
      if P_Stat /= Path_Valid then
         App.Build_Static_Path_Error_Response
           (P_Stat, Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         Emit_Access_Log
           (Meta, Started_At,
            Natural (Map_Path_Error_To_HTTP (P_Stat)),
            Unsigned_64 (Body_Len));
         return;
      end if;

      declare
         Root_Str : constant String := To_String (Srv.Cfg.Static_Root);
         Rel_Str  : String (1 .. Rel_Path.Length);
      begin
         for I in 1 .. Rel_Path.Length loop
            Rel_Str (I) := Character'Val (Rel_Path.Data (I));
         end loop;
         POSIX.Open_Static_File_Read_Only
           (Root_Str, Rel_Str, File_FD, File_Size, Exists, IO_OK);
      end;

      if not IO_OK then
         Logger.Log_Event
           (Logger.Severity_ERROR, "static_io_error",
            "Failed to open static file");
      end if;

      Meta_File :=
        (Exists            => Exists and then IO_OK,
         File_Size         => File_Size,
         Has_ETag          => False,
         ETag              => HTTP2_Router.Types.Empty_Header_Text,
         Has_Cache_Control => False,
         Cache_Control     => HTTP2_Router.Types.Empty_Header_Text);

      Build_Stream_Descriptor
        (Srv.Static_Cfg, Head.Method, Rel_Path, Meta_File,
         Desc, Hdrs, HTTP_Code, D_Stat);

      if D_Stat /= Desc_OK then
         POSIX.Close_File (File_FD);
         App.Build_Static_Desc_Error_Response
           (D_Stat, Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         Emit_Access_Log
           (Meta, Started_At,
            (case D_Stat is
               when Desc_Method_Not_Allowed => 405,
               when Desc_File_Too_Large     => 413,
               when Desc_Not_Found          => 404,
               when Desc_OK                 => 200),
            Unsigned_64 (Body_Len));
         return;
      end if;
      pragma Assert (HTTP_Code = HTTP2_Router.Types.Status_200_OK);

      if Desc.Head_Only or else Desc.Content_Length = 0 then
         POSIX.Close_File (File_FD);
         Begin_Stream_Response (C, SID, Hdrs, End_Stream => True,
                                OK => Begin_OK);
         if Begin_OK then
            Pull_Outbound (C);
         end if;
         Emit_Access_Log (Meta, Started_At, 200, 0);
         return;
      end if;

      for I in Srv.Files'Range loop
         if not Srv.Files (I).Active then
            Slot_Idx := I;
            exit;
         end if;
      end loop;

      if Slot_Idx = 0 then
         POSIX.Close_File (File_FD);
         App.Build_Service_Error_Response
           (HTTP2_Router.Types.Status_503_Service_Unavailable,
            "too_many_streams", Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         Emit_Access_Log (Meta, Started_At, 503, Unsigned_64 (Body_Len));
         return;
      end if;

      Begin_Stream_Response (C, SID, Hdrs, End_Stream => False,
                             OK => Begin_OK);
      if not Begin_OK then
         POSIX.Close_File (File_FD);
         return;
      end if;

      Srv.Files (Slot_Idx) :=
        (Active     => True,
         Conn_Idx   => Conn_Idx,
         SID        => SID,
         FD         => File_FD,
         Desc       => Desc,
         Meta       => Meta,
         Started_At => Started_At,
         Bytes_Sent => 0);
      Pull_Outbound (C);
   end Dispatch_Static_Request;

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
      Body_Len   : HTTP2_Router.Types.Request_Body_Len_Type;
      Overflow   : Boolean;
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Code       : HTTP2_Router.Types.HTTP_Status_Code;
      PG_Last    : PG_Wire.Types.Byte_Count;
      D_Stat     : PG_Data.Types.Data_Status;
      Ready_DB   : Boolean;
      Accepted   : Boolean;
      R_State    : HTTP2_Router.Health.Readiness_State;
      Health_Buf : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Health.Max_Health_Body_Size);
      Disp_Buf   : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Dispatch.Max_Dispatch_Error_Body_Size);
      Client_Key : Rate_Limiter.Types.Rate_Key;
      Rule       : Rate_Limiter.Types.Rate_Policy;
      Decision   : Rate_Limiter.Types.Rate_Decision;
      Head_Only  : Boolean;
   begin
      loop
         Slot_Idx := 0;
         for I in Session_Slot_Index loop
            if C.Slots (I).Phase = Slot_Pending_App then
               Slot_Idx := I;
               exit;
            end if;
         end loop;
         exit when Slot_Idx = 0;

         SID        := C.Slots (Slot_Idx).ID;
         Match      := C.Slots (Slot_Idx).Match;
         Head       := C.Slots (Slot_Idx).Head;
         Meta       := C.Slots (Slot_Idx).Meta;
         Started_At := C.Slots (Slot_Idx).Started_At;
         Body_Len   := C.Slots (Slot_Idx).Body_Len;
         Overflow   := C.Slots (Slot_Idx).Body_Overflowed;
         for K in 0 .. Body_Len - 1 loop
            Srv.Scratch_Body (1 + K) := C.Slots (Slot_Idx).Body_Buf (1 + K);
         end loop;
         C.Slots (Slot_Idx).Phase    := Slot_Streaming_External;
         C.Slots (Slot_Idx).Body_Len := 0;
         C.Last_Activity             := Clock;
         Head_Only := (Head.Method = HTTP2_Router.Types.Method_HEAD);

         --  1. Platform probes (/healthz, /readyz) are always exempt.
         if App.Is_Rate_Limit_Exempt (Match) then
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
            Send_Buffered (C, SID, Hdrs, Health_Buf, Resp_Len);
            Emit_Access_Log
              (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));

         --  2. Enforce per-instance rate limit for all non-exempt requests.
         elsif Srv.Cfg.Rate_Limit_Enabled then
            App.Resolve_Client_Key
              (Meta, C.Peer_IP (1 .. C.Peer_IP_Len), Client_Key);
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
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 429, Unsigned_64 (Resp_Len),
                  Rate_Limited => True,
                  Retry_After  => Decision.Retry_After_Seconds);
            elsif Match.Outcome /= HTTP2_Router.Dispatch.Match_OK then
               HTTP2_Router.Dispatch.Build_Dispatch_Error_Response
                 (Match, Head.Method, Hdrs, Disp_Buf, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Disp_Buf, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Match.HTTP_Status),
                  Unsigned_64 (Resp_Len));
            elsif Match.Target =
              HTTP2_Router.Dispatch.Target_Static_Prefix
            then
               Dispatch_Static_Request
                 (Srv, Conn_Idx, SID, Head, Meta, Started_At);
            elsif Match.Handler = App.Handler_Root then
               App.Handle_Root
                 (Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_Options then
               App.Handle_Options (Hdrs, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 204, Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_Echo then
               App.Handle_Echo
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_DB_Ping then
               App.Encode_DB_Ping_Query (Srv.Scratch_PG, PG_Last, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Logger.Log_Event
                    (Logger.Severity_ERROR, "db_error",
                     "Failed to encode DB ping query");
                  App.Build_Service_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only,
                     Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Emit_Access_Log
                    (Meta, Started_At, 500, Unsigned_64 (Resp_Len));
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Ping, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                     Record_DB_Log (Srv, Conn_Idx, SID, Meta, Started_At);
                  else
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "db_error",
                        "Database unavailable for ping query");
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Emit_Access_Log
                       (Meta, Started_At, 503, Unsigned_64 (Resp_Len));
                  end if;
               end if;
            elsif Match.Handler = App.Handler_DB_Echo then
               App.Prepare_DB_Echo_Query
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Srv.Scratch_PG, PG_Last, Ready_DB,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               if not Ready_DB then
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Emit_Access_Log
                    (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Echo, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                     Record_DB_Log (Srv, Conn_Idx, SID, Meta, Started_At);
                  else
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "db_error",
                        "Database unavailable for echo query");
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Emit_Access_Log
                       (Meta, Started_At, 503, Unsigned_64 (Resp_Len));
                  end if;
               end if;
            else
               App.Build_Service_Error_Response
                 (HTTP2_Router.Types.Status_404_Not_Found,
                  "not_found", Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 404, Unsigned_64 (Resp_Len));
            end if;

         --  3. Rate limiting disabled: dispatch directly.
         else
            if Match.Outcome /= HTTP2_Router.Dispatch.Match_OK then
               HTTP2_Router.Dispatch.Build_Dispatch_Error_Response
                 (Match, Head.Method, Hdrs, Disp_Buf, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Disp_Buf, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Match.HTTP_Status),
                  Unsigned_64 (Resp_Len));
            elsif Match.Target =
              HTTP2_Router.Dispatch.Target_Static_Prefix
            then
               Dispatch_Static_Request
                 (Srv, Conn_Idx, SID, Head, Meta, Started_At);
            elsif Match.Handler = App.Handler_Root then
               App.Handle_Root
                 (Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_Options then
               App.Handle_Options (Hdrs, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 204, Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_Echo then
               App.Handle_Echo
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            elsif Match.Handler = App.Handler_DB_Ping then
               App.Encode_DB_Ping_Query (Srv.Scratch_PG, PG_Last, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Logger.Log_Event
                    (Logger.Severity_ERROR, "db_error",
                     "Failed to encode DB ping query");
                  App.Build_Service_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only,
                     Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Emit_Access_Log
                    (Meta, Started_At, 500, Unsigned_64 (Resp_Len));
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Ping, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                     Record_DB_Log (Srv, Conn_Idx, SID, Meta, Started_At);
                  else
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "db_error",
                        "Database unavailable for ping query");
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Emit_Access_Log
                       (Meta, Started_At, 503, Unsigned_64 (Resp_Len));
                  end if;
               end if;
            elsif Match.Handler = App.Handler_DB_Echo then
               App.Prepare_DB_Echo_Query
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Srv.Scratch_PG, PG_Last, Ready_DB,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               if not Ready_DB then
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Emit_Access_Log
                    (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Echo, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                     Record_DB_Log (Srv, Conn_Idx, SID, Meta, Started_At);
                  else
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "db_error",
                        "Database unavailable for echo query");
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Emit_Access_Log
                       (Meta, Started_At, 503, Unsigned_64 (Resp_Len));
                  end if;
               end if;
            else
               App.Build_Service_Error_Response
                 (HTTP2_Router.Types.Status_404_Not_Found,
                  "not_found", Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Emit_Access_Log
                 (Meta, Started_At, 404, Unsigned_64 (Resp_Len));
            end if;
         end if;
      end loop;
   end Drain_Pending_Requests;

   procedure Pump_File_Streams (Srv : Server_Access) is
      use HTTP2_Router.Static_Files;
      C        : HTTP_Conn_Access;
      Win      : Natural;
      Out_Free : Natural;
      Budget   : Natural;
      Plan     : Chunk_Plan;
      N_Read   : Natural;
      Read_OK  : Boolean;
      Send_OK  : Boolean;
   begin
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active then
            C := Srv.Conns (Srv.Files (I).Conn_Idx);
            if C = null
              or else not C.Active
              or else Should_Close_Conn (C)
              or else not Is_External_Slot_Open (C, Srv.Files (I).SID)
            then
               Close_File_Stream (Srv, I);
            else
               Pull_Outbound (C);
               if C.Conn.Out_Len <
                 HTTP2.Connection.Max_Outbound_Buffer_Size - 256
               then
                  Out_Free :=
                    (HTTP2.Connection.Max_Outbound_Buffer_Size - 256)
                    - C.Conn.Out_Len;
                  Win := Available_Send_Window (C, Srv.Files (I).SID);
                  Budget := Natural'Min
                    (Win,
                     Natural'Min (Srv.Scratch_Chunk'Length, Out_Free));

                  if Budget > 0 then
                     Next_Chunk_Plan (Srv.Files (I).Desc, Budget, Plan);
                     if Plan.Done then
                        Close_File_Stream (Srv, I);
                     else
                        POSIX.Read_File_Chunk
                          (Srv.Files (I).FD, Srv.Scratch_Chunk,
                           Plan.Length, N_Read, Read_OK);
                        if not Read_OK or else N_Read = 0 then
                           Close_File_Stream (Srv, I);
                        else
                           declare
                              Is_End : constant Boolean :=
                                Plan.Is_Final and then N_Read = Plan.Length;
                           begin
                              Send_Stream_Chunk
                                (C, Srv.Files (I).SID,
                                 Srv.Scratch_Chunk (1 .. N_Read),
                                 End_Stream => Is_End,
                                 OK         => Send_OK);
                              Pull_Outbound (C);
                              C.Last_Activity := Clock;
                              if not Send_OK then
                                 Close_File_Stream (Srv, I);
                              else
                                 Srv.Files (I).Bytes_Sent :=
                                   Srv.Files (I).Bytes_Sent
                                   + Unsigned_64 (N_Read);
                                 Advance_Stream (Srv.Files (I).Desc, N_Read);
                                 if Is_End then
                                    Close_File_Stream (Srv, I);
                                 end if;
                              end if;
                           end;
                        end if;
                     end if;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Pump_File_Streams;

   procedure Deliver_DB_Replies (Srv : Server_Access) is
      Found      : Boolean;
      Reply      : PG_Driver.Completed_Reply;
      C          : HTTP_Conn_Access;
      Hdrs       : HTTP2.HPACK.Field_List;
      Resp_Len   : Natural;
      Code       : HTTP2_Router.Types.HTTP_Status_Code;
      Log_Found  : Boolean;
      Meta       : App.Request_Metadata;
      Started_At : Time;
   begin
      loop
         PG_Driver.Take_Completed_Reply (Srv.PG, Found, Reply);
         exit when not Found;

         Take_DB_Log
           (Srv, Reply.HTTP_Conn, Reply.Stream_ID,
            Log_Found, Meta, Started_At);

         C := Srv.Conns (Reply.HTTP_Conn);
         if C /= null and then C.Active then
            if C.Pending_DB > 0 then
               C.Pending_DB := C.Pending_DB - 1;
            end if;
            C.Last_Activity := Clock;

            if Reply.Service_Error then
               Code := Reply.HTTP_Status;
               App.Build_Service_Error_Response
                 (Reply.HTTP_Status,
                  Reply.Error_Code (1 .. Reply.Error_Len),
                  Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered
                 (C, Reply.Stream_ID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            else
               if Reply.Kind = PG_Driver.Query_Ping then
                  App.Decode_DB_Ping_Response
                    (Reply.Resp_Buf (1 .. Reply.Resp_Len),
                     Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               else
                  App.Decode_DB_Echo_Response
                    (Reply.Resp_Buf (1 .. Reply.Resp_Len),
                     Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               end if;
               Send_Buffered
                 (C, Reply.Stream_ID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            end if;

            if Log_Found then
               Emit_Access_Log
                 (Meta, Started_At, Natural (Code), Unsigned_64 (Resp_Len));
            end if;
         end if;
      end loop;
   end Deliver_DB_Replies;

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
            if Srv.Conns (I) = null or else not Srv.Conns (I).Active then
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
               C.Active         := True;
               C.FD             := Client_FD;
               C.Peer_IP        := Peer_IP;
               C.Peer_IP_Len    := Peer_IP_Len;
               C.Tx_Len         := 0;
               C.Last_Activity  := Clock;
               C.GoAway_Queued  := False;
               C.Close_After_Tx := False;
               C.Pending_DB     := 0;
               Initialize_HTTP_Conn (C);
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
      if C = null or else not C.Active then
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
            while Offset < N_Read and then not Should_Close_Conn (C) loop
               Feed_Bytes (Srv, C, Read_Buf (Offset + 1 .. N_Read), Consumed);
               Offset := Offset + Consumed;
               Drain_Pending_Requests (Srv, Conn_Idx);
               Flush_Pending_Responses (C);
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Conn_Idx);
                  return;
               end if;
               exit when Consumed = 0;
            end loop;

            exit when Should_Close_Conn (C);
         end loop;
      end if;

      for Step in 1 .. 4 loop
         exit when Should_Close_Conn (C);
         exit when C.Rx_Len = 0 and then C.Conn.Out_Len = 0;
         Feed_Bytes (Srv, C, Empty_Data, Consumed);
         Drain_Pending_Requests (Srv, Conn_Idx);
         Flush_Pending_Responses (C);
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
      end loop;

      if Should_Close_Conn (C) then
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK or else C.Tx_Len = 0 then
            Close_HTTP_Conn (Srv, Conn_Idx);
         else
            C.Close_After_Tx := True;
         end if;
      end if;
   end Handle_HTTP_IO;

   procedure Begin_Graceful_Shutdown (Srv : Server_Access) is
      Stat    : HTTP2.Types.Protocol_Status;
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
            if C /= null and then C.Active and then not C.GoAway_Queued then
               if C.Conn.State = HTTP2.Connection.Open then
                  HTTP2.Connection.Queue_GoAway
                    (C.Conn,
                     HTTP2.Types.Stream_ID'Last,
                     HTTP2.Types.Err_No_Error,
                     Stat);
                  if HTTP2.Types.Is_OK (Stat) then
                     C.GoAway_Queued := True;
                  end if;
                  Flush_HTTP_Tx (C, Send_OK);
                  if not Send_OK then
                     Close_HTTP_Conn (Srv, I);
                  end if;
               end if;
            end if;
         end;
      end loop;
   end Begin_Graceful_Shutdown;

   function All_Drained (Srv : Server_Access) return Boolean is
      C : HTTP_Conn_Access;
   begin
      if PG_Driver.In_Flight_Count (Srv.PG) > 0 then
         return False;
      end if;
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active then
            return False;
         end if;
      end loop;
      for I in Srv.Conns'Range loop
         C := Srv.Conns (I);
         if C /= null and then C.Active then
            if C.Tx_Len > 0
              or else C.Conn.Out_Len > 0
              or else Has_Pending_Request (C)
              or else C.Pending_DB > 0
              or else Has_Open_Stream_Slots (C)
            then
               return False;
            end if;
         end if;
      end loop;
      return True;
   end All_Drained;

   procedure Run
     (Cfg : Runtime_Config;
      OK  : out Boolean)
   is
      use Interfaces.C;
      Srv          : constant Server_Access := new Server_State;
      Sig_OK       : Boolean;
      Listen_OK    : Boolean;
      Max_Poll_FDs : constant :=
        2 + Max_HTTP_Connections + Max_PG_Servers;
      FDs          : POSIX.Poll_FD_Array (1 .. Max_Poll_FDs);
      HTTP_Map     : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      PG_Map       : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      Count        : Natural;
      Sig_Pos      : Natural;
      Listen_Pos   : Natural;
      HTTP_First   : Natural;
      HTTP_Last    : Natural;
      PG_First     : Natural;
      PG_Last      : Natural;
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
      Srv.Cfg := Cfg;
      App.Build_Route_Table (To_String (Cfg.Static_Prefix), Srv.Table);
      Srv.Static_Cfg := App.Build_Static_Config
        (To_String (Cfg.Static_Prefix), To_String (Cfg.Static_Root));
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
      Logger.Log_Event
        (Logger.Severity_INFO, "server_started",
         "Listening on " & To_String (Cfg.Host)
         & ":" & Positive'Image (Cfg.Port));
      OK := True;

      Event_Loop :
      loop
         PG_Driver.Maintain_Connections (Srv.PG);
         Deliver_DB_Replies (Srv);
         Pump_File_Streams (Srv);

         Now := Clock;
         for I in Srv.Conns'Range loop
            declare
               C : constant HTTP_Conn_Access := Srv.Conns (I);
            begin
               if C /= null and then C.Active then
                  if C.Close_After_Tx
                    and then C.Tx_Len = 0
                    and then C.Conn.Out_Len = 0
                  then
                     Close_HTTP_Conn (Srv, I);
                  elsif not Srv.Shutting_Down
                    and then C.Pending_DB = 0
                    and then Count_Active_Files (Srv, I) = 0
                    and then C.Tx_Len = 0
                    and then Now - C.Last_Activity >= Idle_Span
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
               if C /= null and then C.Active then
                  Pull_Outbound (C);
                  if C.Tx_Len > 0 then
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

         Timeout_Ms := 100;
         for I in Srv.Files'Range loop
            if Srv.Files (I).Active then
               Timeout_Ms := 1;
               exit;
            end if;
         end loop;
         Timeout_Ms := PG_Driver.Next_Reconnect_Timeout_Ms
           (Srv.PG, Timeout_Ms);

         if Srv.Shutting_Down then
            if Clock >= Srv.Deadline then
               exit Event_Loop;
            end if;
            declare
               Rem_Ms : constant Integer :=
                 Integer (To_Duration (Srv.Deadline - Clock) * 1_000.0);
            begin
               Timeout_Ms := Integer'Max (1, Integer'Min (Timeout_Ms, Rem_Ms));
            end;
         end if;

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
         end if;
      end loop Event_Loop;

      for I in Srv.Conns'Range loop
         declare
            C    : constant HTTP_Conn_Access := Srv.Conns (I);
            Stat : HTTP2.Types.Protocol_Status;
         begin
            if C /= null and then C.Active then
               if C.Conn.State /= HTTP2.Connection.Closed then
                  HTTP2.Connection.Queue_GoAway
                    (C.Conn,
                     C.Conn.Streams.Last_Peer_Stream_ID,
                     HTTP2.Types.Err_No_Error,
                     Stat);
                  if not HTTP2.Types.Is_OK (Stat) then
                     null;
                  end if;
               end if;
               Flush_HTTP_Tx (C, Send_OK);
               Close_HTTP_Conn (Srv, I);
            end if;
         end;
      end loop;

      PG_Driver.Shutdown_And_Close_All (Srv.PG);
      POSIX.Close_FD (Srv.Listen_FD);
      POSIX.Close_FD (Srv.Sig_FD);
   end Run;

end HTTP2_Webserver.Server;
