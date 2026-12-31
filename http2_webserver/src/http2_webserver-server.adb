--  Implementation of HTTP2_Webserver.Server (SPARK_Mode => Off).
--  Drives HTTP2.Connection directly so raw request headers (X-Forwarded-For,
--  X-Request-ID, X-Cloud-Trace-Context, :method, :path) flow cleanly into
--  rate limiting and zero-allocation structured JSON access logging while
--  preserving exact HTTP2_Router semantics and two-phase GOAWAY SIGTERM drain.

with Ada.Real_Time;
with Interfaces.C;
with HTTP2.Frames;
with HTTP2.Settings;
with HTTP2.Streams;
with HTTP2.Connection;
with HTTP2_Router.Auth;
with HTTP2_Router.Params;
with HTTP2_Router.Pipeline;
with HTTP2_Router.Health;
with HTTP_Client.Types;
with Rate_Limiter.Types;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.POSIX;
with HTTP2_Webserver.PG_Driver;
with HTTP2_Webserver.HTTP_Client_Driver;

package body HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP2_Webserver.Config;
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Types.Error_Scope;
   use type HTTP2.Types.Window_Size;
   use type HTTP2.Types.UInt24;
   use type HTTP2.Connection.Connection_State;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Dispatch.Match_Outcome;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;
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
      Slot_Streaming_Response,
      Slot_Streaming_External);

   type Stream_Slot is record
      Phase             : Slot_Phase := Slot_Unused;
      ID                : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Head              : HTTP2_Router.Types.Request_Head :=
        HTTP2_Router.Types.Empty_Request_Head;
      Meta              : App.Request_Metadata := App.Empty_Request_Metadata;
      Started_At        : Time := Time_First;
      Match             : HTTP2_Router.Dispatch.Match_Result;
      Body_Buf          : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Request_Body_Size) := [others => 0];
      Body_Len          : HTTP2_Router.Types.Request_Body_Len_Type := 0;
      Body_Overflowed   : Boolean := False;
      Resp_Buf          : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Resp_Len          : HTTP2_Router.Types.Response_Body_Len_Type := 0;
      Resp_Sent         : HTTP2_Router.Types.Response_Body_Len_Type := 0;
      Stream_Tag        : Interfaces.Unsigned_32 := 0;
      Stream_Status     : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_200_OK;
      Stream_Bytes_Sent : Unsigned_64 := 0;
      Stream_EOF        : Boolean := False;
      Ctx               : Stream_Context := Empty_Context;
      Steps             : Step_Count_Type := 0;
   end record;

   type Stream_Slot_Array is array (Session_Slot_Index) of Stream_Slot;

   type Field_List_Access is access HTTP2.HPACK.Field_List;
   type Field_List_Access_Array is
     array (Session_Slot_Index) of Field_List_Access;

   Active_Request_Fields : Field_List_Access := null;
   Active_Request_Trace  : Traceparent.Trace_Context :=
     Traceparent.Empty_Trace_Context;

   Empty_Slot : constant Stream_Slot :=
     (Phase             => Slot_Unused,
      ID                => 1,
      Head              => HTTP2_Router.Types.Empty_Request_Head,
      Meta              => App.Empty_Request_Metadata,
      Started_At        => Time_First,
      Match             =>
        (Outcome         => HTTP2_Router.Dispatch.Match_Not_Found,
         HTTP_Status     => HTTP2_Router.Types.Status_404_Not_Found,
         Matched_Index   => 0,
         Target          => HTTP2_Router.Dispatch.Target_None,
         Handler         => HTTP2_Router.Dispatch.No_Handler,
         Max_Body_Bytes  => HTTP2_Router.Types.Max_Request_Body_Size,
         Allowed_Methods => HTTP2_Router.Types.No_Methods,
         Auth_Policy     => HTTP2_Router.Auth.Default_Deny_Policy,
         Pipeline        => HTTP2_Router.Pipeline.Default_Route_Pipeline,
         Params          => HTTP2_Router.Params.Empty_Path_Params),
      Body_Buf          => [others => 0],
      Body_Len          => 0,
      Body_Overflowed   => False,
      Resp_Buf          => [others => 0],
      Resp_Len          => 0,
      Resp_Sent         => 0,
      Stream_Tag        => 0,
      Stream_Status     => HTTP2_Router.Types.Status_200_OK,
      Stream_Bytes_Sent => 0,
      Stream_EOF        => False,
      Ctx               => Empty_Context,
      Steps             => 0);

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
      Slot_Fields    : Field_List_Access_Array         := [others => null];
      Tx_Buf         : HTTP2.Types.Octet_Array (1 .. Tx_Buf_Cap) :=
        [others => 0];
      Tx_Len         : Natural                         := 0;
      Last_Activity  : Time                            := Time_First;
      GoAway_Queued  : Boolean                         := False;
      Close_After_Tx : Boolean                         := False;
      Pending_DB     : Natural                         := 0;
      Pending_HTTP   : Natural                         := 0;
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
        (1 .. HTTP2_Router.Types.Max_Request_Body_Size) := [others => 0];
      Scratch_Resp  : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Scratch_PG    : PG_Wire.Types.Octet_Array (1 .. Max_DB_Query_Bytes)
        := [others => 0];
      Scratch_Out   : HTTP2.Types.Octet_Array
        (1 .. Max_Outbound_HTTP_Body_Bytes) := [others => 0];
      Scratch_Next  : Next_Action;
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

   procedure Mint_Root_Trace (Ctx : out Traceparent.Trace_Context);

   procedure Flush_Pending_Responses
     (Srv : Server_Access;
      C   : HTTP_Conn_Access);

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
   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean;

   procedure Pull_Outbound (C : HTTP_Conn_Access);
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
      Body_Len : HTTP2_Router.Types.Request_Body_Len_Type;
      Overflow : Boolean);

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
      if Meta.Has_Traceparent
        and then Traceparent.Is_Valid_Context (Meta.Traceparent_Ctx)
      then
         Traceparent.Format_Trace_ID (Meta.Traceparent_Ctx, Item.Trace_ID);
         Item.Has_Trace_ID := True;
         Traceparent.Format_Span_ID (Meta.Traceparent_Ctx, Item.Span_ID);
         Item.Has_Span_ID := True;
      end if;
      Item.Rate_Limited := Rate_Limited;
      Item.Retry_After  := Retry_After;

      Logger.Log_Access (Item);
   end Emit_Access_Log;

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
      S_Found    : Boolean;
      S_Slot     : HTTP2.Streams.Stream_Slot_Index;
      Remaining  : Natural;
      Strm_Win   : HTTP2.Types.Window_Size;
      Conn_Win   : Natural;
      Max_F      : Positive;
      Out_Space  : Natural;
      Chunk      : Natural;
      Sent       : Natural;
      Is_End     : Boolean;
      Stat       : HTTP2.Types.Protocol_Status;
      Empty_Data : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
   begin
      if C.Conn.State = HTTP2.Connection.Closed then
         return;
      end if;

      for I in Session_Slot_Index loop
         exit when C.Conn.State = HTTP2.Connection.Closed;
         if C.Slots (I).Phase = Slot_Sending_Buffered then
            Pull_Outbound (C);
            Conn_Win := Natural (C.Conn.Send_Conn_Window);
            exit when Conn_Win = 0;

            HTTP2.Streams.Find_Slot
              (C.Conn.Streams, C.Slots (I).ID, S_Found, S_Slot);
            if not S_Found then
               C.Slots (I) := Empty_Slot;
            else
               Strm_Win := C.Conn.Streams.Entries (S_Slot).Send_Window;
               Out_Space :=
                 HTTP2.Connection.Max_Outbound_Buffer_Size - C.Conn.Out_Len;
               Remaining := C.Slots (I).Resp_Len - C.Slots (I).Resp_Sent;
               Max_F := Positive (C.Conn.Peer_Settings.Max_Frame_Size_Val);
               Chunk := Compute_Stream_Chunk_Size
                 (Remaining, Max_F, Conn_Win, Strm_Win, Out_Space);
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

         elsif C.Slots (I).Phase = Slot_Streaming_Response then
            for Pump_Iter in 1 .. 8 loop
               exit when C.Conn.State = HTTP2.Connection.Closed;
               exit when C.Slots (I).Phase /= Slot_Streaming_Response;

               Pull_Outbound (C);
               Out_Space :=
                 HTTP2.Connection.Max_Outbound_Buffer_Size - C.Conn.Out_Len;
               exit when Out_Space <= HTTP2.Types.Frame_Header_Size;

               HTTP2.Streams.Find_Slot
                 (C.Conn.Streams, C.Slots (I).ID, S_Found, S_Slot);
               if not S_Found then
                  C.Slots (I) := Empty_Slot;
                  exit;
               end if;

               Conn_Win := Natural (C.Conn.Send_Conn_Window);
               Strm_Win := C.Conn.Streams.Entries (S_Slot).Send_Window;

               --  Refill the slot's uniform Resp_Buf on demand when empty
               --  and peer flow-control windows allow sending.
               if C.Slots (I).Resp_Sent = C.Slots (I).Resp_Len
                 and then not C.Slots (I).Stream_EOF
               then
                  exit when Conn_Win = 0 or else Strm_Win <= 0;
                  declare
                     Prod_Len  : Natural := 0;
                     Prod_Done : Boolean := True;
                  begin
                     Srv.Handlers.On_Stream_Chunk
                       (Stream_Tag => C.Slots (I).Stream_Tag,
                        Ctx        => C.Slots (I).Ctx,
                        Chunk_Buf  => C.Slots (I).Resp_Buf,
                        Chunk_Len  => Prod_Len,
                        Done       => Prod_Done);
                     if Prod_Len > C.Slots (I).Resp_Buf'Length then
                        Prod_Len := C.Slots (I).Resp_Buf'Length;
                     end if;
                     C.Slots (I).Resp_Len  := Prod_Len;
                     C.Slots (I).Resp_Sent := 0;
                     if Prod_Len = 0 and then not Prod_Done then
                        C.Slots (I).Stream_EOF := True;
                     else
                        C.Slots (I).Stream_EOF := Prod_Done;
                     end if;
                  end;
               end if;

               Remaining := C.Slots (I).Resp_Len - C.Slots (I).Resp_Sent;

               --  Final empty DATA frame with END_STREAM (exempt from flow
               --  control per RFC 9113 Section 6.9.1).
               if Remaining = 0 and then C.Slots (I).Stream_EOF then
                  HTTP2.Connection.Queue_Data
                    (C.Conn,
                     C.Slots (I).ID,
                     Empty_Data,
                     End_Stream => True,
                     Status     => Stat);
                  if HTTP2.Types.Is_OK (Stat) then
                     Emit_Access_Log
                       (C.Slots (I).Meta,
                        C.Slots (I).Started_At,
                        Natural (C.Slots (I).Stream_Status),
                        C.Slots (I).Stream_Bytes_Sent);
                     Notify_Response_Emit
                       (Srv, C.Slots (I).ID,
                        C.Slots (I).Head.Method, C.Slots (I).Head.Path,
                        C.Slots (I).Stream_Status,
                        C.Slots (I).Stream_Bytes_Sent);
                  end if;
                  C.Slots (I) := Empty_Slot;
                  exit;
               end if;

               Max_F := Positive (C.Conn.Peer_Settings.Max_Frame_Size_Val);
               Chunk := Compute_Stream_Chunk_Size
                 (Remaining, Max_F, Conn_Win, Strm_Win, Out_Space);
               exit when Chunk = 0;

               Sent   := C.Slots (I).Resp_Sent;
               Is_End := C.Slots (I).Stream_EOF
                         and then Sent + Chunk = C.Slots (I).Resp_Len;
               HTTP2.Connection.Queue_Data
                 (C.Conn,
                  C.Slots (I).ID,
                  C.Slots (I).Resp_Buf (Sent + 1 .. Sent + Chunk),
                  End_Stream => Is_End,
                  Status     => Stat);
               if not HTTP2.Types.Is_OK (Stat) then
                  C.Slots (I) := Empty_Slot;
                  exit;
               end if;

               C.Slots (I).Resp_Sent := Sent + Chunk;
               C.Slots (I).Stream_Bytes_Sent :=
                 C.Slots (I).Stream_Bytes_Sent + Unsigned_64 (Chunk);
               C.Last_Activity := Clock;

               if Is_End then
                  Emit_Access_Log
                    (C.Slots (I).Meta,
                     C.Slots (I).Started_At,
                     Natural (C.Slots (I).Stream_Status),
                     C.Slots (I).Stream_Bytes_Sent);
                  Notify_Response_Emit
                    (Srv, C.Slots (I).ID,
                     C.Slots (I).Head.Method, C.Slots (I).Head.Path,
                     C.Slots (I).Stream_Status,
                     C.Slots (I).Stream_Bytes_Sent);
                  C.Slots (I) := Empty_Slot;
                  exit;
               end if;

               Pull_Outbound (C);
               exit when Tx_Buf_Cap - C.Tx_Len <
                 HTTP2.Connection.Max_Outbound_Buffer_Size;
            end loop;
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
         if not Meta.Has_Traceparent then
            Mint_Root_Trace (Meta.Traceparent_Ctx);
            Meta.Has_Traceparent := True;
         end if;
         HTTP2_Router.Dispatch.Match_Request_Head (Srv.Table, Head, M);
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
         C.Slots (Slot).ID              := SID;
         C.Slots (Slot).Head            := Head;
         C.Slots (Slot).Meta            := Meta;
         C.Slots (Slot).Started_At      := Clock;
         C.Slots (Slot).Match           := M;
         C.Slots (Slot).Body_Len        := 0;
         C.Slots (Slot).Body_Overflowed := False;
         C.Slots (Slot).Resp_Len        := 0;
         C.Slots (Slot).Resp_Sent       := 0;
         C.Slots (Slot).Ctx             := Empty_Context;
         C.Slots (Slot).Steps           := 0;
         C.Slots (Slot).Phase           :=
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
         Flush_Pending_Responses (Srv, C);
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

   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase /= Slot_Unused then
            return True;
         end if;
      end loop;
      return False;
   end Has_Open_Stream_Slots;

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

   procedure Close_HTTP_Conn (Srv : Server_Access; Conn_Idx : Positive) is
      C : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
   begin
      if C = null or else not C.Active then
         return;
      end if;

      PG_Driver.Cancel_For_HTTP_Connection (Srv.PG, Conn_Idx);
      HTTP_Client_Driver.Cancel_For_HTTP_Connection (Srv.Out_HTTP, Conn_Idx);
      C.Pending_DB   := 0;
      C.Pending_HTTP := 0;

      for I in Session_Slot_Index loop
         C.Slots (I) := Empty_Slot;
      end loop;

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
     (Srv      : Server_Access;
      C        : HTTP_Conn_Access;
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
      C.Slots (Slot).Ctx       := Empty_Context;
      C.Slots (Slot).Steps     := 0;
      C.Slots (Slot).Phase     := Slot_Sending_Buffered;
      Flush_Pending_Responses (Srv, C);
      Pull_Outbound (C);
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
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Stat  : HTTP2.Types.Protocol_Status;
   begin
      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      HTTP2.Connection.Queue_Response_Headers
        (C.Conn, SID, Headers, End_Stream => Head_Only,
         Use_Huffman => True, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         C.Slots (Slot) := Empty_Slot;
         return;
      end if;

      if Head_Only then
         Emit_Access_Log
           (C.Slots (Slot).Meta, C.Slots (Slot).Started_At,
            Natural (HTTP_Status), 0);
         Notify_Response_Emit
           (Srv, SID, C.Slots (Slot).Head.Method, C.Slots (Slot).Head.Path,
            HTTP_Status, 0);
         C.Slots (Slot) := Empty_Slot;
         Pull_Outbound (C);
         return;
      end if;

      C.Slots (Slot).Resp_Len          := 0;
      C.Slots (Slot).Resp_Sent         := 0;
      C.Slots (Slot).Stream_Tag        := Stream_Tag;
      C.Slots (Slot).Stream_Status     := HTTP_Status;
      C.Slots (Slot).Stream_Bytes_Sent := 0;
      C.Slots (Slot).Stream_EOF        := False;
      C.Slots (Slot).Phase             := Slot_Streaming_Response;
      Flush_Pending_Responses (Srv, C);
      Pull_Outbound (C);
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

   procedure Ensure_Probe_Routes
     (Table : in out HTTP2_Router.Dispatch.Route_Table);

   procedure Ensure_Probe_Routes
     (Table : in out HTTP2_Router.Dispatch.Route_Table)
   is
      M  : HTTP2_Router.Dispatch.Match_Result;
      OK : Boolean;
   begin
      HTTP2_Router.Dispatch.Match_Route
        (Table,
         HTTP2_Router.Types.Method_GET,
         HTTP2_Router.Types.Make_Path ("/healthz"),
         False,
         M);
      if M.Outcome /= HTTP2_Router.Dispatch.Match_OK
        or else M.Target /= HTTP2_Router.Dispatch.Target_Health_Live
      then
         HTTP2_Router.Dispatch.Add_Route
           (Table, HTTP2_Router.Health.Liveness_Route, OK);
      end if;

      HTTP2_Router.Dispatch.Match_Route
        (Table,
         HTTP2_Router.Types.Method_GET,
         HTTP2_Router.Types.Make_Path ("/readyz"),
         False,
         M);
      if M.Outcome /= HTTP2_Router.Dispatch.Match_OK
        or else M.Target /= HTTP2_Router.Dispatch.Target_Health_Ready
      then
         HTTP2_Router.Dispatch.Add_Route
           (Table, HTTP2_Router.Health.Readiness_Route, OK);
      end if;
   end Ensure_Probe_Routes;

   procedure Execute_Next_Action
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Slot_Idx : Session_Slot_Index)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        C.Slots (Slot_Idx).ID;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        C.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        C.Slots (Slot_Idx).Meta;
      Started_At : constant Time := C.Slots (Slot_Idx).Started_At;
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
           (C.Slots (Slot_Idx).Steps, Srv.Scratch_Next.Kind, Allowed);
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
               case Srv.Scratch_Next.Kind is
                  when Action_Query_DB =>
                     PG_Driver.Submit_Query
                       (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                        Head_Only, Srv.Scratch_PG,
                        Srv.Scratch_Next.PG_Query_Len, Accepted);
                  when Action_Tx_Begin =>
                     PG_Driver.Submit_Tx_Begin
                       (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                        Head_Only, Accepted);
                  when Action_Tx_Query =>
                     PG_Driver.Submit_Tx_Query
                       (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                        Head_Only, Srv.Scratch_PG,
                        Srv.Scratch_Next.PG_Query_Len, Accepted);
                  when Action_Tx_Commit =>
                     PG_Driver.Submit_Tx_Commit
                       (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                        Head_Only, Accepted);
                  when Action_Tx_Rollback =>
                     PG_Driver.Submit_Tx_Rollback
                       (Srv.PG, Conn_Idx, SID, Srv.Scratch_Next.Query_Tag,
                        Head_Only, Accepted);
                  when others =>
                     Accepted := False;
               end case;
               if Accepted then
                  C.Pending_DB := C.Pending_DB + 1;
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
                        Ctx       => C.Slots (Slot_Idx).Ctx,
                        Next      => Srv.Scratch_Next,
                        Resp_Body => Srv.Scratch_Resp,
                        PG_Query  => Srv.Scratch_PG,
                        Out_Body  => Srv.Scratch_Out);
                  end;
               end if;

            when Action_Call_HTTP =>
               HTTP_Client_Driver.Submit_Request
                 (Drv          => Srv.Out_HTTP,
                  HTTP_Conn    => Conn_Idx,
                  Stream_ID    => SID,
                  Request_Tag  => Srv.Scratch_Next.Request_Tag,
                  Head_Only    => Head_Only,
                  Req          => Srv.Scratch_Next.Out_Req,
                  Req_Body     => Srv.Scratch_Out,
                  Req_Body_Len => Srv.Scratch_Next.Out_Body_Len,
                  Proto_Pref   => Srv.Scratch_Next.Proto_Pref,
                  Timeout_Ms   => Srv.Scratch_Next.Timeout_Ms,
                  CA_File      => Srv.Scratch_Next.CA_File
                    (1 .. Srv.Scratch_Next.CA_File_Len),
                  Parent_Trace => Meta.Traceparent_Ctx,
                  Accepted     => Accepted);
               if Accepted then
                  C.Pending_HTTP := C.Pending_HTTP + 1;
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
                        Ctx           => C.Slots (Slot_Idx).Ctx,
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
      Body_Len : HTTP2_Router.Types.Request_Body_Len_Type;
      Overflow : Boolean)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      SID        : constant HTTP2.Types.Non_Zero_Stream_ID :=
        C.Slots (Slot_Idx).ID;
      Match      : constant HTTP2_Router.Dispatch.Match_Result :=
        C.Slots (Slot_Idx).Match;
      Head       : constant HTTP2_Router.Types.Request_Head :=
        C.Slots (Slot_Idx).Head;
      Meta       : constant App.Request_Metadata :=
        C.Slots (Slot_Idx).Meta;
      Started_At : constant Time := C.Slots (Slot_Idx).Started_At;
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

      Active_Request_Fields := C.Slot_Fields (Slot_Idx);
      Active_Request_Trace  := Meta.Traceparent_Ctx;
      Srv.Handlers.On_Request
        (Match           => Match,
         Head            => Head,
         Request_Body    => Srv.Scratch_Body (1 .. Body_Len),
         Body_Overflowed => Overflow,
         Ctx             => C.Slots (Slot_Idx).Ctx,
         Next            => Srv.Scratch_Next,
         Resp_Body       => Srv.Scratch_Resp,
         PG_Query        => Srv.Scratch_PG,
         Out_Body        => Srv.Scratch_Out);
      Active_Request_Fields := null;
      Active_Request_Trace  := Traceparent.Empty_Trace_Context;

      Execute_Next_Action (Srv, Conn_Idx, Slot_Idx);
   end Dispatch_Matched_Request;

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
         C.Slots (Slot_Idx).Ctx      := Empty_Context;
         C.Slots (Slot_Idx).Steps    := 0;
         C.Last_Activity             := Clock;
         Head_Only := (Head.Method = HTTP2_Router.Types.Method_HEAD);

         --  0. Global outer entry bookend (before pipeline entry).
         Req_Info :=
           (Stream_ID      => SID,
            Method         => Head.Method,
            Path           => Head.Path,
            Has_Request_ID => Meta.Has_Request_ID,
            Request_ID     => Meta.Request_ID,
            Has_Trace      => Meta.Has_Trace,
            Trace_Context  => Meta.Trace_Context,
            Matched        => (Match.Outcome = HTTP2_Router.Dispatch.Match_OK),
            Handler        => Match.Handler);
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
         if C /= null and then C.Active then
            if C.Pending_DB > 0 then
               C.Pending_DB := C.Pending_DB - 1;
            end if;
            C.Last_Activity := Clock;

            Find_Slot (C.Slots, Reply.Stream_ID, Slot_Found, Slot_Idx);
            if Slot_Found then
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
                  Ctx       => C.Slots (Slot_Idx).Ctx,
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
         if C /= null and then C.Active then
            if C.Pending_HTTP > 0 then
               C.Pending_HTTP := C.Pending_HTTP - 1;
            end if;
            C.Last_Activity := Clock;

            Find_Slot (C.Slots, Reply.Stream_ID, Slot_Found, Slot_Idx);
            if Slot_Found then
               Srv.Handlers.On_HTTP_Reply
                 (Request_Tag   => Reply.Request_Tag,
                  Outcome       => Reply.Outcome,
                  Upstream_Body =>
                    (if Reply.Resp_Body_Len > 0 and then Body_Buf /= null
                     then Body_Buf (1 .. Reply.Resp_Body_Len)
                     else Empty_Body),
                  Head_Only     => Reply.Head_Only,
                  Ctx           => C.Slots (Slot_Idx).Ctx,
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
               C.Pending_HTTP   := 0;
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
            while Offset < N_Read and then not Should_Close_Conn (C) loop
               Feed_Bytes (Srv, C, Read_Buf (Offset + 1 .. N_Read), Consumed);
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

            exit when Should_Close_Conn (C);
         end loop;
      end if;

      for Step in 1 .. 4 loop
         exit when Should_Close_Conn (C);
         exit when C.Rx_Len = 0 and then C.Conn.Out_Len = 0;
         Feed_Bytes (Srv, C, Empty_Data, Consumed);
         Drain_Pending_Requests (Srv, Conn_Idx);
         Flush_Pending_Responses (Srv, C);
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
      if PG_Driver.In_Flight_Count (Srv.PG) > 0
        or else HTTP_Client_Driver.In_Flight_Count (Srv.Out_HTTP) > 0
      then
         return False;
      end if;
      for I in Srv.Conns'Range loop
         C := Srv.Conns (I);
         if C /= null and then C.Active then
            if C.Tx_Len > 0
              or else C.Conn.Out_Len > 0
              or else Has_Pending_Request (C)
              or else C.Pending_DB > 0
              or else C.Pending_HTTP > 0
              or else Has_Open_Stream_Slots (C)
            then
               return False;
            end if;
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
      Ensure_Probe_Routes (Srv.Table);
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
         PG_Driver.Maintain_Connections (Srv.PG);
         Deliver_DB_Replies (Srv);
         HTTP_Client_Driver.Check_Timeouts (Srv.Out_HTTP);
         Deliver_HTTP_Replies (Srv);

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
                    and then C.Pending_HTTP = 0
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
                  Flush_Pending_Responses (Srv, C);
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
         HTTP_Client_Driver.Append_Poll_FDs
           (Srv.Out_HTTP, FDs, Count, Out_Map, Out_First, Out_Last);

         Timeout_Ms := PG_Driver.Next_Reconnect_Timeout_Ms
           (Srv.PG, 100);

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

            if Out_Last >= Out_First then
               HTTP_Client_Driver.Step
                 (Srv.Out_HTTP, FDs, Out_First, Out_Last, Out_Map);
               Deliver_HTTP_Replies (Srv);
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

      HTTP_Client_Driver.Shutdown_And_Close_All (Srv.Out_HTTP);
      PG_Driver.Shutdown_And_Close_All (Srv.PG);
      POSIX.Close_FD (Srv.Listen_FD);
      POSIX.Close_FD (Srv.Sig_FD);
   end Run;

end HTTP2_Webserver.Server;
