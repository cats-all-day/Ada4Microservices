--  Pure SPARK Gold implementation of HTTP2_Webserver.Server_Core.

with HTTP2.Settings;
with HTTP2.Streams;
with HTTP2_Router.Health;

package body HTTP2_Webserver.Server_Core
  with SPARK_Mode => On
is
   use Interfaces;
   use HTTP2_Webserver.Server_Logic;
   use type HTTP2.Types.Error_Scope;
   use type HTTP2.Types.Window_Size;
   use type HTTP2.Types.UInt24;
   use type HTTP2_Router.Dispatch.Match_Outcome;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;

   function Connection_State_Valid
     (Conn : HTTP2.Connection.Connection) return Boolean
   is (HTTP2.Connection.Connection_Valid (Conn));

   procedure Reset_Stream_Slot (S : out Stream_Slot_Core) is
   begin
      S :=
        (Phase             => Slot_Unused,
         ID                => 1,
         Head              => HTTP2_Router.Types.Empty_Request_Head,
         Meta              => App.Empty_Request_Metadata,
         Has_Deadline      => False,
         Deadline_Ms       => 0,
         Pending_DB        => False,
         Pending_HTTP      => False,
         Streamed_Inbound  => False,
         Inbound_Aborted   => False,
         Match             => Default_Match_Result,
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
         Steps             => 0);
   end Reset_Stream_Slot;

   procedure Find_Slot
     (Slots : Stream_Slot_Core_Array;
      SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
   is
   begin
      Found := False;
      Slot  := 1;
      for I in Session_Slot_Index loop
         if Slots (I).Phase /= Slot_Unused and then Slots (I).ID = SID then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
   end Find_Slot;

   procedure Alloc_Slot
     (Slots : Stream_Slot_Core_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
   is
   begin
      Found := False;
      Slot  := 1;
      for I in Session_Slot_Index loop
         if Slots (I).Phase = Slot_Unused then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
   end Alloc_Slot;

   procedure Initialize_Conn_Core
     (C  : out HTTP_Conn_Core;
      OK : out Boolean)
   is
      Entries : constant HTTP2.Settings.Setting_Entry_Array (1 .. 1) :=
        [1 => (ID    => HTTP2.Types.Settings_Max_Concurrent_Streams,
               Value => HTTP2.Types.UInt32 (Max_Session_Streams))];
      Stat    : HTTP2.Types.Protocol_Status;
      Empty_S : Stream_Slot_Core;
   begin
      Reset_Stream_Slot (Empty_S);
      C.Active         := False;
      C.Peer_IP        := [others => ' '];
      C.Peer_IP_Len    := 0;
      HTTP2.Connection.Initialize_With_Settings
        (C.Conn, HTTP2.Types.Server, Entries, Stat);
      OK               := HTTP2.Types.Is_OK (Stat);
      C.Preface_Done   := False;
      C.Should_Close   := not OK;
      C.Peer_GoAway    := False;
      C.Rx_Buf         := [others => 0];
      C.Rx_Len         := 0;
      C.Slots          := [others => Empty_S];
      C.Tx_Buf         := [others => 0];
      C.Tx_Len         := 0;
      C.GoAway_Queued  := False;
      C.Close_After_Tx := False;
      C.Pending_DB     := 0;
      C.Pending_HTTP   := 0;
      Pull_Outbound (C);
   end Initialize_Conn_Core;

   procedure Pull_Outbound (C : in out HTTP_Conn_Core) is
      Out_Len : Natural;
   begin
      while C.Conn.Out_Len > 0 loop
         pragma Loop_Invariant (Conn_Core_Valid (C));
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

   procedure Consume_Tx_Bytes
     (C    : in out HTTP_Conn_Core;
      Sent : Natural)
   is
      L : Natural := C.Tx_Len;
   begin
      Shift_Octets (C.Tx_Buf, L, Sent);
      C.Tx_Len := L;
   end Consume_Tx_Bytes;

   procedure Append_Rx_Bytes
     (C        : in out HTTP_Conn_Core;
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
   end Append_Rx_Bytes;

   procedure Consume_Rx_Frame
     (C         : in out HTTP_Conn_Core;
      Total_Len : Natural)
   is
      L : Natural := C.Rx_Len;
   begin
      Shift_Octets (C.Rx_Buf, L, Total_Len);
      C.Rx_Len := L;
   end Consume_Rx_Frame;

   procedure Check_Preface (C : in out HTTP_Conn_Core) is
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
         Consume_Rx_Frame (C, Consumed);
         C.Preface_Done := True;
      else
         C.Should_Close := True;
      end if;
   end Check_Preface;

   procedure Pop_Next_Frame
     (C         : in out HTTP_Conn_Core;
      Has_Frame : out Boolean;
      Hdr       : out HTTP2.Frames.Frame_Header;
      Evt       : out HTTP2.Connection.Inbound_Event;
      Total_Len : out Rx_Len_Type)
   is
      Pay_Len     : Natural;
      Stat        : HTTP2.Types.Protocol_Status;
      Default_Evt : HTTP2.Connection.Inbound_Event;
   begin
      Has_Frame := False;
      Hdr       :=
        (Length     => 0,
         Frame_Type => 0,
         Flags      => 0,
         Stream     => 0);
      Evt       := Default_Evt;
      Total_Len := 0;

      if not C.Preface_Done
        or else C.Should_Close
        or else C.Conn.State = HTTP2.Connection.Closed
        or else C.Rx_Len < HTTP2.Types.Frame_Header_Size
      then
         return;
      end if;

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

      if C.Rx_Len < HTTP2.Types.Frame_Header_Size + Pay_Len then
         return;
      end if;

      Total_Len := HTTP2.Types.Frame_Header_Size + Pay_Len;
      HTTP2.Connection.Process_Frame
        (C.Conn, Hdr,
         C.Rx_Buf (HTTP2.Types.Frame_Header_Size + 1 .. Total_Len), Evt);
      Has_Frame := True;
   end Pop_Next_Frame;

   procedure Apply_Data_Window_Updates
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Frame_Len  : HTTP2.Types.UInt24;
      End_Stream : Boolean)
   is
      Stat    : HTTP2.Types.Protocol_Status;
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
   begin
      if Frame_Len = 0 or else C.Conn.State = HTTP2.Connection.Closed then
         return;
      end if;

      if Can_Send_Conn_Window_Update (C.Conn.Recv_Conn_Window, Frame_Len) then
         HTTP2.Connection.Queue_Window_Update
           (C.Conn, HTTP2.Types.Connection_Stream_ID,
            HTTP2.Types.Window_Increment (Frame_Len), Stat);
         if not HTTP2.Types.Is_OK (Stat) then
            C.Should_Close := True;
         end if;
      end if;

      if not End_Stream then
         HTTP2.Streams.Find_Slot (C.Conn.Streams, SID, S_Found, S_Slot);
         if S_Found
           and then Can_Send_Stream_Window_Update
                      (C.Conn.Streams.Entries (S_Slot).Recv_Window, Frame_Len)
         then
            HTTP2.Connection.Queue_Window_Update
              (C.Conn, SID,
               HTTP2.Types.Window_Increment (Frame_Len), Stat);
            if not HTTP2.Types.Is_OK (Stat)
              and then Stat.Scope = HTTP2.Types.Connection_Error
            then
               C.Should_Close := True;
            end if;
         end if;
      end if;
   end Apply_Data_Window_Updates;

   procedure Apply_Buffered_Data_Frame
     (C       : in out HTTP_Conn_Core;
      Slot    : Session_Slot_Index;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      Is_Builtin : constant Boolean :=
        Is_Builtin_Route (C.Slots (Slot).Match);
   begin
      if C.Slots (Slot).Phase = Slot_Receiving_Body
        and then not Is_Builtin
        and then Evt.Data_Length > 0
      then
         declare
            Data_Start : constant Natural :=
              HTTP2.Types.Frame_Header_Size
              + Natural (Evt.Data_Offset) + 1;
            Data_Len   : constant Natural := Natural (Evt.Data_Length);
            Limit      : constant Natural :=
              Effective_Inbound_Body_Limit
                (C.Slots (Slot).Match.Max_Body_Bytes,
                 HTTP2_Webserver.Config.Max_Inbound_Body_Bytes);
            Cur_Len    : Natural := C.Slots (Slot).Body_Len;
         begin
            if Data_Len <= Pay_End
              and then Data_Start - 1 <= Pay_End - Data_Len
              and then Cur_Len <= Limit
            then
               Step_Buffered_Data
                 (Buf        => C.Slots (Slot).Body_Buf,
                  Body_Len   => Cur_Len,
                  Overflowed => C.Slots (Slot).Body_Overflowed,
                  Limit      => Limit,
                  Payload    =>
                    C.Rx_Buf (Data_Start .. Data_Start + Data_Len - 1));
               C.Slots (Slot).Body_Len := Cur_Len;
            elsif Data_Len > 0 then
               C.Slots (Slot).Body_Overflowed := True;
            end if;
         end;
      end if;

      if Evt.End_Stream
        and then C.Slots (Slot).Phase = Slot_Receiving_Body
      then
         C.Slots (Slot).Phase := Slot_Pending_App;
      end if;
   end Apply_Buffered_Data_Frame;

   procedure Init_New_Stream_Slot
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : HTTP2_Webserver.App.Request_Metadata;
      Match      : HTTP2_Router.Dispatch.Match_Result;
      End_Stream : Boolean;
      Now_Ms     : Interfaces.Unsigned_64;
      Timeout_Ms : Positive;
      Allocated  : out Boolean;
      Slot       : out Session_Slot_Index)
   is
   begin
      Alloc_Slot (C.Slots, Allocated, Slot);
      if not Allocated then
         return;
      end if;
      C.Slots (Slot).ID               := SID;
      C.Slots (Slot).Head             := Head;
      C.Slots (Slot).Meta             := Meta;
      C.Slots (Slot).Has_Deadline     := True;
      C.Slots (Slot).Deadline_Ms      :=
        Compute_Deadline_Ms (Now_Ms, Timeout_Ms);
      C.Slots (Slot).Pending_DB       := False;
      C.Slots (Slot).Pending_HTTP     := False;
      C.Slots (Slot).Streamed_Inbound := False;
      C.Slots (Slot).Inbound_Aborted  := False;
      C.Slots (Slot).Match            := Match;
      C.Slots (Slot).Body_Len         := 0;
      C.Slots (Slot).Body_Overflowed  := False;
      C.Slots (Slot).Resp_Len         := 0;
      C.Slots (Slot).Resp_Sent        := 0;
      C.Slots (Slot).Steps            := 0;
      C.Slots (Slot).Phase            :=
        (if End_Stream then Slot_Pending_App else Slot_Receiving_Body);
   end Init_New_Stream_Slot;

   procedure Apply_Stream_Reset_Or_Error
     (C           : in out HTTP_Conn_Core;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      Was_Found   : out Boolean;
      Cancel_DB   : out Boolean;
      Abort_Tx    : out Boolean;
      Cancel_HTTP : out Boolean;
      Reset_Slot  : out Session_Slot_Index)
   is
   begin
      Cancel_DB   := False;
      Abort_Tx    := False;
      Cancel_HTTP := False;
      Find_Slot (C.Slots, SID, Was_Found, Reset_Slot);
      if not Was_Found then
         return;
      end if;
      if C.Slots (Reset_Slot).Pending_DB then
         Cancel_DB    := True;
         C.Pending_DB := Dec_Pending (C.Pending_DB);
      else
         Abort_Tx := True;
      end if;
      if C.Slots (Reset_Slot).Pending_HTTP then
         Cancel_HTTP    := True;
         C.Pending_HTTP := Dec_Pending (C.Pending_HTTP);
      end if;
      Reset_Stream_Slot (C.Slots (Reset_Slot));
   end Apply_Stream_Reset_Or_Error;

   procedure Apply_Connection_Error
     (C   : in out HTTP_Conn_Core;
      Err : HTTP2.Types.Error_Code)
   is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      if C.Conn.State /= HTTP2.Connection.Closed then
         HTTP2.Connection.Queue_GoAway
           (C.Conn, C.Conn.Streams.Last_Peer_Stream_ID, Err, Stat);
         if not HTTP2.Types.Is_OK (Stat) then
            C.Conn.State := HTTP2.Connection.Closed;
         end if;
      end if;
      C.Should_Close := True;
   end Apply_Connection_Error;

   procedure Flush_Buffered_Responses (C : in out HTTP_Conn_Core) is
      S_Found   : Boolean;
      S_Slot    : HTTP2.Streams.Stream_Slot_Index;
      Remaining : Natural;
      Strm_Win  : HTTP2.Types.Window_Size;
      Conn_Win  : Natural;
      Max_F     : Positive;
      Out_Space : Natural;
      Chunk     : Natural;
      Sent      : Natural;
      Is_End    : Boolean;
      Stat      : HTTP2.Types.Protocol_Status;
   begin
      if C.Conn.State = HTTP2.Connection.Closed then
         return;
      end if;

      for I in Session_Slot_Index loop
         pragma Loop_Invariant (Conn_Core_Valid (C));
         pragma Loop_Invariant (C.Active = C.Active'Loop_Entry);
         exit when C.Conn.State = HTTP2.Connection.Closed;
         if C.Slots (I).Phase = Slot_Sending_Buffered then
            Pull_Outbound (C);
            if C.Conn.Send_Conn_Window = 0 then
               exit;
            end if;
            Conn_Win := Natural (C.Conn.Send_Conn_Window);

            HTTP2.Streams.Find_Slot
              (C.Conn.Streams, C.Slots (I).ID, S_Found, S_Slot);
            if not S_Found then
               Reset_Stream_Slot (C.Slots (I));
            else
               Strm_Win  := C.Conn.Streams.Entries (S_Slot).Send_Window;
               Out_Space :=
                 HTTP2.Connection.Max_Outbound_Buffer_Size - C.Conn.Out_Len;
               if C.Slots (I).Resp_Sent <= C.Slots (I).Resp_Len then
                  Remaining := C.Slots (I).Resp_Len - C.Slots (I).Resp_Sent;
               else
                  Remaining := 0;
               end if;
               Max_F := Positive (C.Conn.Peer_Settings.Max_Frame_Size_Val);
               Chunk := HTTP2_Webserver.Workflow.Compute_Stream_Chunk_Size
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
                     Reset_Stream_Slot (C.Slots (I));
                  else
                     C.Slots (I).Resp_Sent := Sent + Chunk;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Flush_Buffered_Responses;

   procedure Queue_Buffered_Response
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      Body_Buf   : HTTP2.Types.Octet_Array;
      Body_Len   : Natural;
      Reset_Ctx  : out Boolean;
      Reset_Slot : out Session_Slot_Index)
   is
      Found    : Boolean;
      Slot     : Session_Slot_Index;
      Stat     : HTTP2.Types.Protocol_Status;
      End_Flag : constant Boolean := (Body_Len = 0);
   begin
      Reset_Ctx  := False;
      Reset_Slot := 1;
      Find_Slot (C.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      HTTP2.Connection.Queue_Response_Headers
        (C.Conn, SID, Headers, End_Stream => End_Flag,
         Use_Huffman => True, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         Reset_Stream_Slot (C.Slots (Slot));
         Reset_Ctx  := True;
         Reset_Slot := Slot;
         return;
      end if;

      if End_Flag then
         Reset_Stream_Slot (C.Slots (Slot));
         Reset_Ctx  := True;
         Reset_Slot := Slot;
         Pull_Outbound (C);
         return;
      end if;

      C.Slots (Slot).Resp_Buf := [others => 0];
      for I in 0 .. Body_Len - 1 loop
         C.Slots (Slot).Resp_Buf (1 + I) := Body_Buf (Body_Buf'First + I);
      end loop;
      C.Slots (Slot).Resp_Len  := Body_Len;
      C.Slots (Slot).Resp_Sent := 0;
      C.Slots (Slot).Steps     := 0;
      C.Slots (Slot).Phase     := Slot_Sending_Buffered;
      Reset_Ctx                := True;
      Reset_Slot               := Slot;
      Flush_Buffered_Responses (C);
      Pull_Outbound (C);
   end Queue_Buffered_Response;

   procedure Start_Streaming_Response
     (C              : in out HTTP_Conn_Core;
      SID            : HTTP2.Types.Non_Zero_Stream_ID;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Headers        : HTTP2.HPACK.Field_List;
      Stream_Tag     : Interfaces.Unsigned_32;
      Head_Only      : Boolean;
      Slot_Found     : out Boolean;
      Slot_Used      : out Session_Slot_Index;
      Completed_Head : out Boolean)
   is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      Completed_Head := False;
      Find_Slot (C.Slots, SID, Slot_Found, Slot_Used);
      if not Slot_Found then
         return;
      end if;

      HTTP2.Connection.Queue_Response_Headers
        (C.Conn, SID, Headers, End_Stream => Head_Only,
         Use_Huffman => True, Status => Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         Reset_Stream_Slot (C.Slots (Slot_Used));
         Slot_Found := False;
         return;
      end if;

      if Head_Only then
         Completed_Head := True;
         Pull_Outbound (C);
         return;
      end if;

      C.Slots (Slot_Used).Resp_Len          := 0;
      C.Slots (Slot_Used).Resp_Sent         := 0;
      C.Slots (Slot_Used).Stream_Tag        := Stream_Tag;
      C.Slots (Slot_Used).Stream_Status     := HTTP_Status;
      C.Slots (Slot_Used).Stream_Bytes_Sent := 0;
      C.Slots (Slot_Used).Stream_EOF        := False;
      C.Slots (Slot_Used).Phase             := Slot_Streaming_Response;
      Pull_Outbound (C);
   end Start_Streaming_Response;

   procedure Step_Streaming_Slot
     (C           : in out HTTP_Conn_Core;
      Slot        : Session_Slot_Index;
      Need_Refill : out Boolean;
      Sent_Any    : out Boolean;
      Completed   : out Boolean;
      Reset_Now   : out Boolean)
   is
      S_Found    : Boolean;
      S_Slot     : HTTP2.Streams.Stream_Slot_Index;
      Conn_Win   : Natural;
      Strm_Win   : HTTP2.Types.Window_Size;
      Out_Space  : Natural;
      Remaining  : Natural;
      Max_F      : Positive;
      Chunk      : Natural;
      Sent       : Natural;
      Is_End     : Boolean;
      Stat       : HTTP2.Types.Protocol_Status;
      Empty_Data : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
   begin
      Need_Refill := False;
      Sent_Any    := False;
      Completed   := False;
      Reset_Now   := False;

      if C.Conn.State = HTTP2.Connection.Closed
        or else C.Slots (Slot).Phase /= Slot_Streaming_Response
      then
         return;
      end if;

      Pull_Outbound (C);
      Out_Space := HTTP2.Connection.Max_Outbound_Buffer_Size - C.Conn.Out_Len;
      if Out_Space <= HTTP2.Types.Frame_Header_Size then
         return;
      end if;

      HTTP2.Streams.Find_Slot
        (C.Conn.Streams, C.Slots (Slot).ID, S_Found, S_Slot);
      if not S_Found then
         Reset_Stream_Slot (C.Slots (Slot));
         Reset_Now := True;
         return;
      end if;

      if C.Conn.Send_Conn_Window > 0 then
         Conn_Win := Natural (C.Conn.Send_Conn_Window);
      else
         Conn_Win := 0;
      end if;
      Strm_Win := C.Conn.Streams.Entries (S_Slot).Send_Window;

      if C.Slots (Slot).Resp_Sent = C.Slots (Slot).Resp_Len
        and then not C.Slots (Slot).Stream_EOF
      then
         if Conn_Win > 0 and then Strm_Win > 0 then
            Need_Refill := True;
         end if;
         return;
      end if;

      if C.Slots (Slot).Resp_Sent <= C.Slots (Slot).Resp_Len then
         Remaining := C.Slots (Slot).Resp_Len - C.Slots (Slot).Resp_Sent;
      else
         Remaining := 0;
      end if;

      if Remaining = 0 and then C.Slots (Slot).Stream_EOF then
         HTTP2.Connection.Queue_Data
           (C.Conn, C.Slots (Slot).ID, Empty_Data,
            End_Stream => True, Status => Stat);
         if HTTP2.Types.Is_OK (Stat) then
            Completed := True;
         end if;
         Reset_Now := True;
         Pull_Outbound (C);
         return;
      end if;

      Max_F := Positive (C.Conn.Peer_Settings.Max_Frame_Size_Val);
      Chunk := HTTP2_Webserver.Workflow.Compute_Stream_Chunk_Size
        (Remaining, Max_F, Conn_Win, Strm_Win, Out_Space);
      if Chunk = 0 then
         return;
      end if;

      Sent   := C.Slots (Slot).Resp_Sent;
      Is_End := C.Slots (Slot).Stream_EOF
                and then Sent + Chunk = C.Slots (Slot).Resp_Len;
      HTTP2.Connection.Queue_Data
        (C.Conn,
         C.Slots (Slot).ID,
         C.Slots (Slot).Resp_Buf (Sent + 1 .. Sent + Chunk),
         End_Stream => Is_End,
         Status     => Stat);
      if not HTTP2.Types.Is_OK (Stat) then
         Reset_Stream_Slot (C.Slots (Slot));
         Reset_Now := True;
         return;
      end if;

      C.Slots (Slot).Resp_Sent := Sent + Chunk;
      if Unsigned_64 (Chunk) <=
        Unsigned_64'Last - C.Slots (Slot).Stream_Bytes_Sent
      then
         C.Slots (Slot).Stream_Bytes_Sent :=
           C.Slots (Slot).Stream_Bytes_Sent + Unsigned_64 (Chunk);
      end if;
      Sent_Any := True;
      if Is_End then
         Completed := True;
         Reset_Now := True;
      end if;
      Pull_Outbound (C);
   end Step_Streaming_Slot;

   procedure Queue_Stream_Cancel
     (C   : in out HTTP_Conn_Core;
      SID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      if C.Conn.State /= HTTP2.Connection.Closed then
         HTTP2.Connection.Queue_RST_Stream
           (C.Conn, SID, HTTP2.Types.Err_Cancel, Stat);
         pragma Unreferenced (Stat);
      end if;
   end Queue_Stream_Cancel;

   procedure Queue_Graceful_GoAway (C : in out HTTP_Conn_Core) is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      if not C.Active or else C.GoAway_Queued then
         return;
      end if;
      if C.Conn.State = HTTP2.Connection.Open then
         HTTP2.Connection.Queue_GoAway
           (C.Conn, HTTP2.Types.Stream_ID'Last,
            HTTP2.Types.Err_No_Error, Stat);
         if HTTP2.Types.Is_OK (Stat) then
            C.GoAway_Queued := True;
         end if;
         Pull_Outbound (C);
      end if;
   end Queue_Graceful_GoAway;

   procedure Queue_Final_GoAway
     (C   : in out HTTP_Conn_Core;
      Err : HTTP2.Types.Error_Code := HTTP2.Types.Err_No_Error)
   is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      if C.Conn.State /= HTTP2.Connection.Closed then
         HTTP2.Connection.Queue_GoAway
           (C.Conn, C.Conn.Streams.Last_Peer_Stream_ID, Err, Stat);
         if not HTTP2.Types.Is_OK (Stat) then
            C.Conn.State := HTTP2.Connection.Closed;
         end if;
         Pull_Outbound (C);
      end if;
   end Queue_Final_GoAway;

   function Has_Pending_Request (C : HTTP_Conn_Core) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase = Slot_Pending_App then
            return True;
         end if;
      end loop;
      return False;
   end Has_Pending_Request;

   function Has_Open_Stream_Slots (C : HTTP_Conn_Core) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if C.Slots (I).Phase /= Slot_Unused then
            return True;
         end if;
      end loop;
      return False;
   end Has_Open_Stream_Slots;

   procedure Update_Earliest_Deadline
     (C           : HTTP_Conn_Core;
      Now_Ms      : Interfaces.Unsigned_64;
      Best_Found  : in out Boolean;
      Best_Rem_Ms : in out Natural)
   is
      Rem_Ms : Natural;
   begin
      if not C.Active then
         return;
      end if;
      for S in Session_Slot_Index loop
         if C.Slots (S).Phase /= Slot_Unused
           and then C.Slots (S).Has_Deadline
         then
            Rem_Ms := Remaining_Budget_Ms (Now_Ms, C.Slots (S).Deadline_Ms);
            if not Best_Found or else Rem_Ms < Best_Rem_Ms then
               Best_Found  := True;
               Best_Rem_Ms := Rem_Ms;
            end if;
         end if;
      end loop;
   end Update_Earliest_Deadline;

   procedure Ensure_Probe_Routes
     (Table    : in out HTTP2_Router.Dispatch.Route_Table;
      Added_OK : out Boolean)
   is
      M   : HTTP2_Router.Dispatch.Match_Result;
      OK1 : Boolean := True;
      OK2 : Boolean := True;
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
           (Table, HTTP2_Router.Health.Liveness_Route, OK1);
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
           (Table, HTTP2_Router.Health.Readiness_Route, OK2);
      end if;

      Added_OK := OK1 and then OK2;
   end Ensure_Probe_Routes;

end HTTP2_Webserver.Server_Core;
