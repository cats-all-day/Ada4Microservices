--  Implementation of HTTP2_Router.Session pure Sans-I/O HTTP/2 glue.

with HTTP2.Frames;   use HTTP2.Frames;
with HTTP2.Settings; use HTTP2.Settings;
with HTTP2.Streams;

package body HTTP2_Router.Session
  with SPARK_Mode => On
is
   procedure Shift_Rx_Buffer
     (Buf   : in out Rx_Buffer;
      Len   : in out Rx_Len_Type;
      Count : Natural)
     with Pre  => Count <= Len,
          Post => Len = Len'Old - Count;

   procedure Find_Slot
     (Slots : Stream_Slot_Array;
      SID   : Non_Zero_Stream_ID;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
     with Post =>
       (if Found then
          Slots (Slot).Phase /= Slot_Unused and then Slots (Slot).ID = SID);

   procedure Alloc_Slot
     (Slots : Stream_Slot_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index);

   procedure Send_Builtin_Response
     (Sess      : in out Routed_Session;
      Slot      : Session_Slot_Index;
      Readiness : Readiness_State)
     with Pre  => Session_Valid (Sess)
                  and then Sess.Slots (Slot).Phase /= Slot_Unused,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Handle_Headers_Event
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Evt       : Inbound_Event)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Handle_Data_Event
     (Sess      : in out Routed_Session;
      Readiness : Readiness_State;
      Hdr       : Frame_Header;
      Evt       : Inbound_Event;
      Pay_End   : Rx_Len_Type)
     with Pre  => Session_Valid (Sess)
                  and then Frame_Header_Size + Natural (Hdr.Length) = Pay_End
                  and then Pay_End <= Sess.Rx_Len,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Check_Preface (Sess : in out Routed_Session)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   procedure Dispatch_Inbound_Event
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Hdr       : Frame_Header;
      Evt       : Inbound_Event;
      Pay_End   : Rx_Len_Type)
     with Pre  => Session_Valid (Sess)
                  and then Frame_Header_Size + Natural (Hdr.Length) = Pay_End
                  and then Pay_End <= Sess.Rx_Len,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Process_Buffered_Frames
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   procedure Shift_Rx_Buffer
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
   end Shift_Rx_Buffer;

   procedure Find_Slot
     (Slots : Stream_Slot_Array;
      SID   : Non_Zero_Stream_ID;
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

   function Is_Builtin_Match (M : Match_Result) return Boolean is
     (M.Outcome /= Match_OK
      or else M.Target = Target_Health_Live
      or else M.Target = Target_Health_Ready
      or else M.Target = Target_None);

   procedure Send_Builtin_Response
     (Sess      : in out Routed_Session;
      Slot      : Session_Slot_Index;
      Readiness : Readiness_State)
   is
      SID      : constant Non_Zero_Stream_ID := Sess.Slots (Slot).ID;
      M        : constant Match_Result := Sess.Slots (Slot).Match;
      Method   : constant HTTP_Method := Sess.Slots (Slot).Head.Method;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_B   : Octet_Array (1 .. Max_Health_Body_Size) := [others => 0];
      Body_L   : Natural;
      Code     : HTTP_Status_Code;
      Stat     : Protocol_Status;
      End_Flag : Boolean;
   begin
      if M.Outcome /= Match_OK then
         Build_Dispatch_Error_Response (M, Method, Hdrs, Body_B, Body_L);
      elsif M.Target = Target_Health_Live then
         Handle_Liveness (Method, Hdrs, Body_B, Body_L, Code);
         pragma Assert (Code > 0);
      elsif M.Target = Target_Health_Ready then
         Handle_Readiness (Method, Readiness, Hdrs, Body_B, Body_L, Code);
         pragma Assert (Code > 0);
      else
         Build_Basic_Response_Headers
           (Status_404_Not_Found, Content_Type_JSON, 0, Hdrs);
         Body_L := 0;
      end if;

      End_Flag := (Body_L = 0);
      Queue_Response_Headers
        (Sess.Conn, SID, Hdrs, End_Stream => End_Flag,
         Use_Huffman => True, Status => Stat);
      if not Is_OK (Stat) or else End_Flag then
         Sess.Slots (Slot) := Empty_Slot;
         return;
      end if;

      Sess.Slots (Slot).Resp_Buf := [others => 0];
      for I in 1 .. Body_L loop
         Sess.Slots (Slot).Resp_Buf (I) := Body_B (I);
      end loop;
      Sess.Slots (Slot).Resp_Len  := Body_L;
      Sess.Slots (Slot).Resp_Sent := 0;
      Sess.Slots (Slot).Phase     := Slot_Sending_Buffered;
   end Send_Builtin_Response;

   procedure Handle_Headers_Event
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Evt       : Inbound_Event)
   is
      SID   : Non_Zero_Stream_ID;
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Head  : Request_Head;
      M     : Match_Result;
   begin
      if Evt.Stream = Connection_Stream_ID then
         return;
      end if;
      SID := Non_Zero_Stream_ID (Evt.Stream);

      Find_Slot (Sess.Slots, SID, Found, Slot);
      if not Found then
         Alloc_Slot (Sess.Slots, Found, Slot);
         if not Found then
            return;
         end if;
         Extract_Request_Head (Evt.Fields, Head);
         Match_Request_Head (Table, Head, M);
         Sess.Slots (Slot) := Empty_Slot;
         Sess.Slots (Slot).ID    := SID;
         Sess.Slots (Slot).Head  := Head;
         Sess.Slots (Slot).Match := M;
         Sess.Slots (Slot).Phase :=
           (if Evt.End_Stream then Slot_Pending_App else Slot_Receiving_Body);
      else
         --  Trailers or continuation headers closing the request body.
         if Evt.End_Stream
           and then Sess.Slots (Slot).Phase = Slot_Receiving_Body
         then
            Sess.Slots (Slot).Phase := Slot_Pending_App;
         end if;
      end if;

      if Sess.Slots (Slot).Phase = Slot_Pending_App
        and then Is_Builtin_Match (Sess.Slots (Slot).Match)
      then
         Send_Builtin_Response (Sess, Slot, Readiness);
      end if;
   end Handle_Headers_Event;

   procedure Handle_Data_Event
     (Sess      : in out Routed_Session;
      Readiness : Readiness_State;
      Hdr       : Frame_Header;
      Evt       : Inbound_Event;
      Pay_End   : Rx_Len_Type)
   is
      Stat    : Protocol_Status;
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
      A_Found : Boolean;
      A_Slot  : Session_Slot_Index;
      SID     : Non_Zero_Stream_ID;
   begin
      if Evt.Stream = Connection_Stream_ID then
         return;
      end if;
      SID := Non_Zero_Stream_ID (Evt.Stream);

      if Hdr.Length > 0 and then Sess.Conn.State /= Closed then
         if Window_Size (Hdr.Length)
           <= Max_Window_Size - Sess.Conn.Recv_Conn_Window
         then
            Queue_Window_Update
              (Sess.Conn, Connection_Stream_ID,
               Window_Increment (Hdr.Length), Stat);
            if not Is_OK (Stat) then
               Sess.Should_Close := True;
            end if;
         end if;

         if not Evt.End_Stream then
            HTTP2.Streams.Find_Slot (Sess.Conn.Streams, SID, S_Found, S_Slot);
            if S_Found
              and then Long_Long_Integer
                         (Sess.Conn.Streams.Entries (S_Slot).Recv_Window)
                       + Long_Long_Integer (Hdr.Length)
                       <= Long_Long_Integer (Max_Window_Size)
            then
               Queue_Window_Update
                 (Sess.Conn, SID, Window_Increment (Hdr.Length), Stat);
               if not Is_OK (Stat) and then Stat.Scope = Connection_Error then
                  Sess.Should_Close := True;
               end if;
            end if;
         end if;
      end if;

      Find_Slot (Sess.Slots, SID, A_Found, A_Slot);
      if not A_Found then
         return;
      end if;

      if Sess.Slots (A_Slot).Phase = Slot_Receiving_Body
        and then not Is_Builtin_Match (Sess.Slots (A_Slot).Match)
        and then Evt.Data_Length > 0
      then
         declare
            Data_Start : constant Natural :=
              Frame_Header_Size + Natural (Evt.Data_Offset) + 1;
            Data_Len   : constant Natural := Natural (Evt.Data_Length);
            Limit      : constant Request_Body_Len_Type :=
              Sess.Slots (A_Slot).Match.Max_Body_Bytes;
            Cur_Len    : constant Request_Body_Len_Type :=
              Sess.Slots (A_Slot).Body_Len;
         begin
            if Data_Len <= Pay_End
              and then Data_Start - 1 <= Pay_End - Data_Len
            then
               if Sess.Slots (A_Slot).Body_Overflowed
                 or else Data_Len > Limit - Cur_Len
               then
                  Sess.Slots (A_Slot).Body_Overflowed := True;
               else
                  for I in 0 .. Data_Len - 1 loop
                     pragma Loop_Invariant
                       (Cur_Len + Data_Len <= Limit);
                     Sess.Slots (A_Slot).Body_Buf (Cur_Len + 1 + I) :=
                       Sess.Rx_Buf (Data_Start + I);
                  end loop;
                  Sess.Slots (A_Slot).Body_Len := Cur_Len + Data_Len;
               end if;
            end if;
         end;
      end if;

      if Evt.End_Stream
        and then Sess.Slots (A_Slot).Phase = Slot_Receiving_Body
      then
         Sess.Slots (A_Slot).Phase := Slot_Pending_App;
         if Is_Builtin_Match (Sess.Slots (A_Slot).Match) then
            Send_Builtin_Response (Sess, A_Slot, Readiness);
         end if;
      end if;
   end Handle_Data_Event;

   procedure Check_Preface (Sess : in out Routed_Session) is
      Consumed : Natural;
      Stat     : Protocol_Status;
   begin
      if Sess.Preface_Done or else Sess.Rx_Len < Client_Preface_Length then
         return;
      end if;

      Consume_Client_Preface
        (Sess.Conn, Sess.Rx_Buf (1 .. Sess.Rx_Len), Consumed, Stat);
      if Is_OK (Stat) and then Consumed <= Sess.Rx_Len then
         Shift_Rx_Buffer (Sess.Rx_Buf, Sess.Rx_Len, Consumed);
         Sess.Preface_Done := True;
      else
         Sess.Should_Close := True;
      end if;
   end Check_Preface;

   procedure Dispatch_Inbound_Event
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Hdr       : Frame_Header;
      Evt       : Inbound_Event;
      Pay_End   : Rx_Len_Type)
   is
      Stat    : Protocol_Status;
      A_Found : Boolean;
      A_Slot  : Session_Slot_Index;
   begin
      case Evt.Kind is
         when Event_Headers_Received =>
            Handle_Headers_Event (Sess, Table, Readiness, Evt);

         when Event_Data_Received =>
            Handle_Data_Event (Sess, Readiness, Hdr, Evt, Pay_End);

         when Event_RST_Stream_Received | Event_Stream_Error =>
            if Evt.Stream /= Connection_Stream_ID then
               Find_Slot
                 (Sess.Slots, Non_Zero_Stream_ID (Evt.Stream),
                  A_Found, A_Slot);
               if A_Found then
                  Sess.Slots (A_Slot) := Empty_Slot;
               end if;
            end if;

         when Event_GoAway_Received =>
            Sess.Peer_GoAway := True;

         when Event_Connection_Error =>
            if Sess.Conn.State /= Closed then
               Queue_GoAway
                 (Sess.Conn, Sess.Conn.Streams.Last_Peer_Stream_ID,
                  Evt.Status.Conn_Err_Code, Stat);
               if not Is_OK (Stat) then
                  Sess.Conn.State := Closed;
               end if;
            end if;
            Sess.Should_Close := True;

         when Event_None
            | Event_Settings_Received
            | Event_Settings_Ack
            | Event_Ping_Received
            | Event_Ping_Ack
            | Event_Push_Promise_Received
            | Event_Window_Update_Received =>
            null;
      end case;
   end Dispatch_Inbound_Event;

   procedure Process_Buffered_Frames
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State)
   is
      Hdr       : Frame_Header;
      Pay_Len   : Natural;
      Total_Len : Natural;
      Evt       : Inbound_Event;
      Stat      : Protocol_Status;
   begin
      while Sess.Preface_Done
        and then not Sess.Should_Close
        and then Sess.Conn.State /= Closed
        and then Sess.Rx_Len >= Frame_Header_Size
      loop
         pragma Loop_Invariant (Session_Valid (Sess));
         pragma Loop_Variant (Decreases => Sess.Rx_Len);

         Hdr := Decode_Header (Sess.Rx_Buf (1 .. Frame_Header_Size));

         Pay_Len := Natural (Hdr.Length);
         if Pay_Len > Max_Rx_Payload_Size then
            Queue_GoAway
              (Sess.Conn, Sess.Conn.Streams.Last_Peer_Stream_ID,
               Err_Frame_Size_Error, Stat);
            if not Is_OK (Stat) then
               Sess.Conn.State := Closed;
            end if;
            Sess.Should_Close := True;
            return;
         end if;

         Total_Len := Frame_Header_Size + Pay_Len;
         exit when Sess.Rx_Len < Total_Len;

         Process_Frame
           (Sess.Conn,
            Hdr,
            Sess.Rx_Buf (Frame_Header_Size + 1 .. Total_Len),
            Evt);

         Dispatch_Inbound_Event
           (Sess, Table, Readiness, Hdr, Evt, Total_Len);
         Shift_Rx_Buffer (Sess.Rx_Buf, Sess.Rx_Len, Total_Len);
      end loop;
   end Process_Buffered_Frames;

   procedure Initialize_Session (Sess : out Routed_Session) is
      Entries : constant Setting_Entry_Array (1 .. 1) :=
        [1 => (ID    => Settings_Max_Concurrent_Streams,
               Value => Max_Session_Concurrent_Streams)];
      Stat    : Protocol_Status;
   begin
      Sess.Preface_Done := False;
      Sess.Should_Close := False;
      Sess.Peer_GoAway  := False;
      Sess.Rx_Buf       := [others => 0];
      Sess.Rx_Len       := 0;
      Sess.Slots        := [others => Empty_Slot];
      Initialize_With_Settings (Sess.Conn, Server, Entries, Stat);
      if not Is_OK (Stat) then
         Sess.Should_Close := True;
      end if;
   end Initialize_Session;

   procedure Feed_Bytes
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Input     : Octet_Array;
      Consumed  : out Natural)
   is
      Space : constant Natural := Max_Rx_Buffer_Size - Sess.Rx_Len;
      Copy  : constant Natural := Natural'Min (Space, Input'Length);
   begin
      for I in 0 .. Copy - 1 loop
         Sess.Rx_Buf (Sess.Rx_Len + 1 + I) := Input (Input'First + I);
      end loop;
      Sess.Rx_Len := Sess.Rx_Len + Copy;
      Consumed    := Copy;

      if not Sess.Preface_Done then
         Check_Preface (Sess);
      end if;

      if Sess.Preface_Done and then not Sess.Should_Close then
         Process_Buffered_Frames (Sess, Table, Readiness);
         Flush_Pending_Responses (Sess);
      end if;
   end Feed_Bytes;

   function Has_Pending_Request (Sess : Routed_Session) return Boolean is
   begin
      for I in Session_Slot_Index loop
         if Sess.Slots (I).Phase = Slot_Pending_App then
            return True;
         end if;
      end loop;
      return False;
   end Has_Pending_Request;

   procedure Find_Pending_Slot
     (Slots : Stream_Slot_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
     with Post =>
       (if Found then Slots (Slot).Phase = Slot_Pending_App);

   procedure Find_Pending_Slot
     (Slots : Stream_Slot_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
   is
   begin
      for I in Session_Slot_Index loop
         if Slots (I).Phase = Slot_Pending_App then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
      Found := False;
      Slot  := 1;
   end Find_Pending_Slot;

   procedure Take_Pending_Request
     (Sess            : in out Routed_Session;
      Found           : out Boolean;
      SID             : out Non_Zero_Stream_ID;
      Match           : out Match_Result;
      Head            : out Request_Head;
      Body_Buf        : out Octet_Array;
      Body_Len        : out Request_Body_Len_Type;
      Body_Overflowed : out Boolean)
   is
      Slot : Session_Slot_Index;
   begin
      SID             := 1;
      Match           := Empty_Slot.Match;
      Head            := Empty_Request_Head;
      Body_Buf        := [others => 0];
      Body_Len        := 0;
      Body_Overflowed := False;

      Find_Pending_Slot (Sess.Slots, Found, Slot);
      if not Found then
         return;
      end if;

      SID             := Sess.Slots (Slot).ID;
      Match           := Sess.Slots (Slot).Match;
      Head            := Sess.Slots (Slot).Head;
      Body_Len        := Sess.Slots (Slot).Body_Len;
      Body_Overflowed := Sess.Slots (Slot).Body_Overflowed;
      for K in 0 .. Body_Len - 1 loop
         Body_Buf (Body_Buf'First + K) :=
           Sess.Slots (Slot).Body_Buf (1 + K);
      end loop;
      Sess.Slots (Slot).Phase    := Slot_Streaming_External;
      Sess.Slots (Slot).Body_Len := 0;
   end Take_Pending_Request;

   procedure Submit_Buffered_Response
     (Sess      : in out Routed_Session;
      SID       : Non_Zero_Stream_ID;
      Headers   : HTTP2.HPACK.Field_List;
      Body_Data : Octet_Array;
      Body_Len  : Response_Body_Len_Type;
      OK        : out Boolean)
   is
      Found    : Boolean;
      Slot     : Session_Slot_Index;
      Stat     : Protocol_Status;
      End_Flag : constant Boolean := (Body_Len = 0);
   begin
      OK := False;
      Find_Slot (Sess.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      Queue_Response_Headers
        (Sess.Conn, SID, Headers, End_Stream => End_Flag,
         Use_Huffman => True, Status => Stat);
      if not Is_OK (Stat) then
         Sess.Slots (Slot) := Empty_Slot;
         return;
      end if;

      OK := True;
      if End_Flag then
         Sess.Slots (Slot) := Empty_Slot;
         return;
      end if;

      Sess.Slots (Slot).Resp_Buf := [others => 0];
      for I in 0 .. Body_Len - 1 loop
         Sess.Slots (Slot).Resp_Buf (1 + I) := Body_Data (Body_Data'First + I);
      end loop;
      Sess.Slots (Slot).Resp_Len  := Body_Len;
      Sess.Slots (Slot).Resp_Sent := 0;
      Sess.Slots (Slot).Phase     := Slot_Sending_Buffered;
      Flush_Pending_Responses (Sess);
   end Submit_Buffered_Response;

   procedure Begin_Stream_Response
     (Sess       : in out Routed_Session;
      SID        : Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      End_Stream : Boolean;
      OK         : out Boolean)
   is
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Stat  : Protocol_Status;
   begin
      OK := False;
      Find_Slot (Sess.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      Queue_Response_Headers
        (Sess.Conn, SID, Headers, End_Stream => End_Stream,
         Use_Huffman => True, Status => Stat);
      if not Is_OK (Stat) or else End_Stream then
         OK := Is_OK (Stat);
         Sess.Slots (Slot) := Empty_Slot;
         return;
      end if;

      Sess.Slots (Slot).Phase := Slot_Streaming_External;
      OK := True;
   end Begin_Stream_Response;

   function Available_Send_Window
     (Sess : Routed_Session;
      SID  : Non_Zero_Stream_ID) return Natural
   is
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
      Max_F   : constant Natural :=
        Natural (Sess.Conn.Peer_Settings.Max_Frame_Size_Val);
      Conn_W  : constant Natural := Natural (Sess.Conn.Send_Conn_Window);
      Strm_W  : Window_Size;
   begin
      if Sess.Conn.State = Closed or else Conn_W = 0 then
         return 0;
      end if;

      HTTP2.Streams.Find_Slot (Sess.Conn.Streams, SID, S_Found, S_Slot);
      if not S_Found then
         return 0;
      end if;

      Strm_W := Sess.Conn.Streams.Entries (S_Slot).Send_Window;
      if Strm_W <= 0 then
         return 0;
      end if;

      return Natural'Min (Max_F, Natural'Min (Conn_W, Natural (Strm_W)));
   end Available_Send_Window;

   procedure Send_Stream_Chunk
     (Sess       : in out Routed_Session;
      SID        : Non_Zero_Stream_ID;
      Chunk      : Octet_Array;
      End_Stream : Boolean;
      OK         : out Boolean)
   is
      Found : Boolean;
      Slot  : Session_Slot_Index;
      Stat  : Protocol_Status;
   begin
      OK := False;
      Find_Slot (Sess.Slots, SID, Found, Slot);
      if not Found then
         return;
      end if;

      Queue_Data
        (Sess.Conn, SID, Chunk, End_Stream => End_Stream, Status => Stat);
      if not Is_OK (Stat) or else End_Stream then
         OK := Is_OK (Stat);
         Sess.Slots (Slot) := Empty_Slot;
         return;
      end if;

      OK := True;
   end Send_Stream_Chunk;

   procedure Flush_Pending_Responses (Sess : in out Routed_Session) is
      S_Found   : Boolean;
      S_Slot    : HTTP2.Streams.Stream_Slot_Index;
      Remaining : Natural;
      Strm_Win  : Window_Size;
      Conn_Win  : Natural;
      Max_F     : Natural;
      Chunk     : Natural;
      Sent      : Natural;
      Is_End    : Boolean;
      Stat      : Protocol_Status;
   begin
      if Sess.Conn.State = Closed then
         return;
      end if;

      for I in Session_Slot_Index loop
         pragma Loop_Invariant (Session_Valid (Sess));
         exit when Sess.Conn.State = Closed;

         if Sess.Slots (I).Phase = Slot_Sending_Buffered then
            Conn_Win := Natural (Sess.Conn.Send_Conn_Window);
            exit when Conn_Win = 0;

            HTTP2.Streams.Find_Slot
              (Sess.Conn.Streams, Sess.Slots (I).ID, S_Found, S_Slot);
            if not S_Found then
               Sess.Slots (I) := Empty_Slot;
            else
               Strm_Win := Sess.Conn.Streams.Entries (S_Slot).Send_Window;
               if Strm_Win > 0 then
                  Remaining :=
                    Sess.Slots (I).Resp_Len - Sess.Slots (I).Resp_Sent;
                  Max_F     :=
                    Natural (Sess.Conn.Peer_Settings.Max_Frame_Size_Val);
                  Chunk     := Natural'Min
                    (Remaining,
                     Natural'Min
                       (Max_F, Natural'Min (Conn_Win, Natural (Strm_Win))));
                  if Chunk > 0 then
                     Sent   := Sess.Slots (I).Resp_Sent;
                     Is_End := (Sent + Chunk = Sess.Slots (I).Resp_Len);
                     Queue_Data
                       (Sess.Conn,
                        Sess.Slots (I).ID,
                        Sess.Slots (I).Resp_Buf (Sent + 1 .. Sent + Chunk),
                        End_Stream => Is_End,
                        Status     => Stat);
                     if not Is_OK (Stat) or else Is_End then
                        Sess.Slots (I) := Empty_Slot;
                     else
                        Sess.Slots (I).Resp_Sent := Sent + Chunk;
                     end if;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Flush_Pending_Responses;

   procedure Take_Outbound
     (Sess    : in out Routed_Session;
      Output  : out Octet_Array;
      Out_Len : out Natural)
   is
   begin
      Drain_Outbound (Sess.Conn, Output, Out_Len);
   end Take_Outbound;

end HTTP2_Router.Session;
