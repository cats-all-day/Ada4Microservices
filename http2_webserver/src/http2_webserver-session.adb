with Interfaces;
with HTTP2.Frames;   use HTTP2.Frames;
with HTTP2.Settings; use HTTP2.Settings;
with HTTP2.HPACK;    use HTTP2.HPACK;

package body HTTP2_Webserver.Session
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   procedure Shift_Rx_Buffer
     (Buf   : in out Rx_Buffer;
      Len   : in out Rx_Len_Type;
      Count : Natural)
     with Pre  => Count <= Len,
          Post => Len = Len'Old - Count;

   procedure Find_App_Slot
     (Streams : Stream_App_Array;
      SID     : Non_Zero_Stream_ID;
      Found   : out Boolean;
      Slot    : out App_Slot_Index)
     with Post =>
       (if Found then
          Streams (Slot).In_Use and then Streams (Slot).ID = SID);

   procedure Alloc_App_Slot
     (Streams : Stream_App_Array;
      Found   : out Boolean;
      Slot    : out App_Slot_Index);

   procedure Start_Stream_Response
     (Sess : in out Server_Session;
      Slot : App_Slot_Index)
     with Pre  => Session_Valid (Sess)
                  and then Sess.App_Streams (Slot).In_Use,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Handle_Headers_Event
     (Sess : in out Server_Session;
      Evt  : Inbound_Event)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Handle_Data_Event
     (Sess    : in out Server_Session;
      Hdr     : Frame_Header;
      Evt     : Inbound_Event;
      Pay_End : Rx_Len_Type)
     with Pre  => Session_Valid (Sess)
                  and then Frame_Header_Size + Natural (Hdr.Length)
                           = Pay_End
                  and then Pay_End <= Sess.Rx_Len,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Check_Preface (Sess : in out Server_Session)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   procedure Dispatch_Inbound_Event
     (Sess    : in out Server_Session;
      Hdr     : Frame_Header;
      Evt     : Inbound_Event;
      Pay_End : Rx_Len_Type)
     with Pre  => Session_Valid (Sess)
                  and then Frame_Header_Size + Natural (Hdr.Length)
                           = Pay_End
                  and then Pay_End <= Sess.Rx_Len,
          Post => Session_Valid (Sess)
                  and then Sess.Rx_Len = Sess.Rx_Len'Old;

   procedure Process_Buffered_Frames (Sess : in out Server_Session)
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

   procedure Find_App_Slot
     (Streams : Stream_App_Array;
      SID     : Non_Zero_Stream_ID;
      Found   : out Boolean;
      Slot    : out App_Slot_Index)
   is
   begin
      for I in App_Slot_Index loop
         if Streams (I).In_Use and then Streams (I).ID = SID then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
      Found := False;
      Slot  := 1;
   end Find_App_Slot;

   procedure Alloc_App_Slot
     (Streams : Stream_App_Array;
      Found   : out Boolean;
      Slot    : out App_Slot_Index)
   is
   begin
      for I in App_Slot_Index loop
         if not Streams (I).In_Use then
            Found := True;
            Slot  := I;
            return;
         end if;
      end loop;
      Found := False;
      Slot  := 1;
   end Alloc_App_Slot;

   procedure Start_Stream_Response
     (Sess : in out Server_Session;
      Slot : App_Slot_Index)
   is
      SID       : constant Non_Zero_Stream_ID := Sess.App_Streams (Slot).ID;
      Rt        : constant Route_Kind := Sess.App_Streams (Slot).Route;
      Head_Only : constant Boolean := Sess.App_Streams (Slot).Is_Head;
      Body_Len  : constant Natural :=
        (if Rt = Route_Echo then
           Sess.App_Streams (Slot).Echo_Len
         else
           Static_Body_Length (Rt));
      Omit_Body : constant Boolean := Head_Only or else Body_Len = 0;
      Rsp       : Field_List;
      Stat      : Protocol_Status;
   begin
      Build_Response_Headers (Rt, Body_Len, Rsp);
      Queue_Response_Headers
        (Sess.Conn, SID, Rsp, End_Stream => Omit_Body,
         Use_Huffman => True, Status => Stat);
      if not Is_OK (Stat) or else Omit_Body then
         Sess.App_Streams (Slot) := Empty_App_State;
      else
         Sess.App_Streams (Slot).Headers_Sent     := True;
         Sess.App_Streams (Slot).Body_Total_Len   := Body_Len;
         Sess.App_Streams (Slot).Body_Sent_Offset := 0;
      end if;
   end Start_Stream_Response;

   procedure Handle_Headers_Event
     (Sess : in out Server_Session;
      Evt  : Inbound_Event)
   is
      SID     : Non_Zero_Stream_ID;
      Found   : Boolean;
      Slot    : App_Slot_Index;
      Summary : Request_Summary;
   begin
      if Evt.Stream = Connection_Stream_ID then
         return;
      end if;
      SID := Non_Zero_Stream_ID (Evt.Stream);

      Find_App_Slot (Sess.App_Streams, SID, Found, Slot);
      if not Found then
         Alloc_App_Slot (Sess.App_Streams, Found, Slot);
         if not Found then
            return;
         end if;
         Classify_Request (Evt.Fields, Summary);
         Sess.App_Streams (Slot) :=
           (In_Use           => True,
            ID               => SID,
            Route            => Summary.Route,
            Is_Head          => Summary.Is_Head,
            Request_Done     => Evt.End_Stream,
            Headers_Sent     => False,
            Body_Total_Len   => 0,
            Body_Sent_Offset => 0,
            Echo_Data        => [others => 0],
            Echo_Len         => 0);
      else
         if Evt.End_Stream then
            Sess.App_Streams (Slot).Request_Done := True;
         end if;
      end if;

      if Sess.App_Streams (Slot).Request_Done
        and then not Sess.App_Streams (Slot).Headers_Sent
      then
         Start_Stream_Response (Sess, Slot);
      end if;
   end Handle_Headers_Event;

   procedure Handle_Data_Event
     (Sess    : in out Server_Session;
      Hdr     : Frame_Header;
      Evt     : Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      Stat    : Protocol_Status;
      S_Found : Boolean;
      S_Slot  : HTTP2.Streams.Stream_Slot_Index;
      A_Found : Boolean;
      A_Slot  : App_Slot_Index;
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

      Find_App_Slot (Sess.App_Streams, SID, A_Found, A_Slot);
      if not A_Found then
         return;
      end if;

      if Sess.App_Streams (A_Slot).Route = Route_Echo
        and then Natural (Evt.Data_Offset) <= Natural (Hdr.Length)
        and then Natural (Evt.Data_Length)
                 <= Natural (Hdr.Length) - Natural (Evt.Data_Offset)
      then
         declare
            Cur_Len : constant Natural := Sess.App_Streams (A_Slot).Echo_Len;
            Cap     : constant Natural := Max_Echo_Body_Size - Cur_Len;
            D_Len   : constant Natural := Natural (Evt.Data_Length);
            Take    : constant Natural :=
              (if D_Len <= Cap then D_Len else Cap);
            Base    : constant Natural :=
              Frame_Header_Size + Natural (Evt.Data_Offset);
         begin
            if Pay_End >= Base + Take then
               for I in 1 .. Take loop
                  Sess.App_Streams (A_Slot).Echo_Data (Cur_Len + I) :=
                    Sess.Rx_Buf (Base + I);
               end loop;
               Sess.App_Streams (A_Slot).Echo_Len := Cur_Len + Take;
            end if;
         end;
      end if;

      if Evt.End_Stream then
         Sess.App_Streams (A_Slot).Request_Done := True;
         if not Sess.App_Streams (A_Slot).Headers_Sent then
            Start_Stream_Response (Sess, A_Slot);
         end if;
      end if;
   end Handle_Data_Event;

   procedure Initialize_Session (Sess : out Server_Session) is
      Init_Entries : constant Setting_Entry_Array (1 .. 1) :=
        [(ID    => Settings_Max_Concurrent_Streams,
          Value => Server_Max_Concurrent_Streams)];
      Stat         : Protocol_Status;
   begin
      Sess.Preface_Done := False;
      Sess.Peer_GoAway  := False;
      Sess.Rx_Buf       := [others => 0];
      Sess.Rx_Len       := 0;
      Sess.App_Streams  := [others => Empty_App_State];
      Initialize_With_Settings (Sess.Conn, Server, Init_Entries, Stat);
      Sess.Should_Close := not Is_OK (Stat);
   end Initialize_Session;

   procedure Check_Preface (Sess : in out Server_Session) is
      Check_Len : constant Natural :=
        (if Sess.Rx_Len < Client_Preface_Length then Sess.Rx_Len
         else Client_Preface_Length);
      Stat      : Protocol_Status;
      Consumed  : Natural;
   begin
      for I in 0 .. Check_Len - 1 loop
         if Sess.Rx_Buf (1 + I) /= Client_Connection_Preface (I) then
            Queue_GoAway
              (Sess.Conn, Connection_Stream_ID, Err_Protocol_Error, Stat);
            if not Is_OK (Stat) then
               Sess.Conn.State := Closed;
            end if;
            Sess.Should_Close := True;
            Sess.Rx_Len       := 0;
            return;
         end if;
      end loop;

      if Sess.Rx_Len < Client_Preface_Length then
         return;
      end if;

      Consume_Client_Preface
        (Sess.Conn, Sess.Rx_Buf (1 .. Client_Preface_Length), Consumed, Stat);
      if not Is_OK (Stat) or else Consumed /= Client_Preface_Length then
         Sess.Should_Close := True;
         Sess.Rx_Len       := 0;
         return;
      end if;

      Shift_Rx_Buffer (Sess.Rx_Buf, Sess.Rx_Len, Client_Preface_Length);
      Sess.Preface_Done := True;
   end Check_Preface;

   procedure Dispatch_Inbound_Event
     (Sess    : in out Server_Session;
      Hdr     : Frame_Header;
      Evt     : Inbound_Event;
      Pay_End : Rx_Len_Type)
   is
      Found : Boolean;
      Slot  : App_Slot_Index;
   begin
      case Evt.Kind is
         when Event_Connection_Error =>
            Sess.Should_Close := True;

         when Event_GoAway_Received =>
            Sess.Peer_GoAway := True;

         when Event_RST_Stream_Received | Event_Stream_Error =>
            if Evt.Stream /= Connection_Stream_ID then
               Find_App_Slot
                 (Sess.App_Streams, Non_Zero_Stream_ID (Evt.Stream),
                  Found, Slot);
               if Found then
                  Sess.App_Streams (Slot) := Empty_App_State;
               end if;
            end if;

         when Event_Headers_Received =>
            Handle_Headers_Event (Sess, Evt);

         when Event_Data_Received =>
            Handle_Data_Event (Sess, Hdr, Evt, Pay_End);

         when Event_None | Event_Settings_Received | Event_Settings_Ack
           | Event_Ping_Received | Event_Ping_Ack
           | Event_Push_Promise_Received | Event_Window_Update_Received =>
            null;
      end case;
   end Dispatch_Inbound_Event;

   procedure Process_Buffered_Frames (Sess : in out Server_Session) is
      Hdr       : Frame_Header;
      Pay_Len   : Natural;
      Total_Len : Natural;
      Evt       : Inbound_Event;
      Stat      : Protocol_Status;
      Err_Code  : Error_Code;
   begin
      while Sess.Preface_Done
        and then not Sess.Should_Close
        and then Sess.Conn.State /= Closed
        and then Sess.Rx_Len >= Frame_Header_Size
        and then Sess.Conn.Out_Len <= Max_Outbound_Buffer_Size / 2
      loop
         pragma Loop_Invariant (Session_Valid (Sess));
         pragma Loop_Variant (Decreases => Sess.Rx_Len);

         Hdr     := Decode_Header (Sess.Rx_Buf (1 .. Frame_Header_Size));
         Pay_Len := Natural (Hdr.Length);

         if Pay_Len > Max_Rx_Payload_Size then
            if Sess.Conn.State = Awaiting_Initial_Settings
              and then (Hdr.Frame_Type /= Frame_Settings
                        or else Hdr.Stream /= Connection_Stream_ID
                        or else Has_Flag (Hdr.Flags, Flag_Ack))
            then
               Err_Code := Err_Protocol_Error;
            elsif Sess.Conn.Expecting_Continuation
              and then (Hdr.Frame_Type /= Frame_Continuation
                        or else Hdr.Stream /= Sess.Conn.Continuation_Stream)
            then
               Err_Code := Err_Protocol_Error;
            else
               Err_Code := Err_Frame_Size_Error;
            end if;
            Queue_GoAway
              (Sess.Conn, Sess.Conn.Streams.Last_Peer_Stream_ID,
               Err_Code, Stat);
            if not Is_OK (Stat) then
               Sess.Conn.State := Closed;
            end if;
            Sess.Should_Close := True;
            exit;
         end if;

         Total_Len := Frame_Header_Size + Pay_Len;
         if Sess.Rx_Len < Total_Len then
            exit;
         end if;

         Process_Frame
           (Sess.Conn, Hdr,
            Sess.Rx_Buf (Frame_Header_Size + 1 .. Total_Len), Evt);

         Dispatch_Inbound_Event (Sess, Hdr, Evt, Total_Len);
         Shift_Rx_Buffer (Sess.Rx_Buf, Sess.Rx_Len, Total_Len);
      end loop;
   end Process_Buffered_Frames;

   procedure Flush_Pending_Responses (Sess : in out Server_Session) is
      S_Found   : Boolean;
      S_Slot    : HTTP2.Streams.Stream_Slot_Index;
      Avail_Win : Natural;
      Out_Free  : Natural;
      Max_Peer  : Natural;
      Rem_Len   : Natural;
      Chunk     : Natural;
      Offset    : Natural;
      Total     : Natural;
      End_Str   : Boolean;
      Data_Buf  : Octet_Array (1 .. Max_Body_Size);
      Stat      : Protocol_Status;
      Rt        : Route_Kind;
      SID       : Non_Zero_Stream_ID;
   begin
      if Sess.Should_Close or else Sess.Conn.State = Closed then
         return;
      end if;

      for I in App_Slot_Index loop
         pragma Loop_Invariant (Session_Valid (Sess));
         exit when Sess.Should_Close or else Sess.Conn.State = Closed;
         exit when Sess.Conn.Send_Conn_Window = 0;

         Out_Free := Max_Outbound_Buffer_Size - Sess.Conn.Out_Len;
         exit when Out_Free <= Frame_Header_Size;

         if Sess.App_Streams (I).In_Use
           and then Sess.App_Streams (I).Headers_Sent
           and then Sess.App_Streams (I).Body_Sent_Offset
                    < Sess.App_Streams (I).Body_Total_Len
         then
            SID := Sess.App_Streams (I).ID;
            HTTP2.Streams.Find_Slot (Sess.Conn.Streams, SID, S_Found, S_Slot);
            if not S_Found
              or else Sess.Conn.Streams.Entries (S_Slot).State
                        not in HTTP2.Streams.Open
                             | HTTP2.Streams.Half_Closed_Remote
            then
               Sess.App_Streams (I) := Empty_App_State;
            elsif Sess.Conn.Streams.Entries (S_Slot).Send_Window > 0 then
               Avail_Win :=
                 Natural
                   (Window_Size'Min
                      (Sess.Conn.Send_Conn_Window,
                       Sess.Conn.Streams.Entries (S_Slot).Send_Window));
               Max_Peer :=
                 Natural (Sess.Conn.Peer_Settings.Max_Frame_Size_Val);
               Offset   := Sess.App_Streams (I).Body_Sent_Offset;
               Total    := Sess.App_Streams (I).Body_Total_Len;
               Rem_Len  := Total - Offset;

               Chunk :=
                 Natural'Min
                   (Rem_Len,
                    Natural'Min
                      (Max_Peer,
                       Natural'Min (Avail_Win, Out_Free - Frame_Header_Size)));

               if Chunk > 0 then
                  Rt       := Sess.App_Streams (I).Route;
                  Data_Buf := [others => 0];
                  if Rt = Route_Echo then
                     for J in 1 .. Chunk loop
                        Data_Buf (J) :=
                          Sess.App_Streams (I).Echo_Data (Offset + J);
                     end loop;
                  else
                     Copy_Static_Body_Chunk
                       (Rt, Offset, Chunk, Data_Buf (1 .. Chunk));
                  end if;

                  End_Str := (Offset + Chunk = Total);
                  Queue_Data
                    (Sess.Conn, SID, Data_Buf (1 .. Chunk), End_Str, Stat);
                  if not Is_OK (Stat) or else End_Str then
                     Sess.App_Streams (I) := Empty_App_State;
                  else
                     Sess.App_Streams (I).Body_Sent_Offset := Offset + Chunk;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Flush_Pending_Responses;

   procedure Feed_Bytes
     (Sess     : in out Server_Session;
      Input    : Octet_Array;
      Consumed : out Natural)
   is
      Free_Space : Natural;
      Rem_In     : Natural;
      Take       : Natural;
   begin
      Consumed := 0;

      if Input'Length = 0 then
         if not Sess.Preface_Done then
            Check_Preface (Sess);
         end if;
         Process_Buffered_Frames (Sess);
         Flush_Pending_Responses (Sess);
         return;
      end if;

      while Consumed < Input'Length
        and then not Sess.Should_Close
        and then Sess.Conn.State /= Closed
        and then Sess.Conn.Out_Len <= Max_Outbound_Buffer_Size / 2
      loop
         pragma Loop_Invariant (Session_Valid (Sess));
         pragma Loop_Invariant (Consumed < Input'Length);
         pragma Loop_Variant (Decreases => Input'Length - Consumed);

         Free_Space := Max_Rx_Buffer_Size - Sess.Rx_Len;
         exit when Free_Space = 0;

         Rem_In := Input'Length - Consumed;
         Take   := (if Rem_In <= Free_Space then Rem_In else Free_Space);

         for I in 0 .. Take - 1 loop
            Sess.Rx_Buf (Sess.Rx_Len + 1 + I) :=
              Input (Input'First + Consumed + I);
         end loop;
         Sess.Rx_Len := Sess.Rx_Len + Take;
         Consumed    := Consumed + Take;

         if not Sess.Preface_Done then
            Check_Preface (Sess);
         end if;
         Process_Buffered_Frames (Sess);
         Flush_Pending_Responses (Sess);
      end loop;
   end Feed_Bytes;

   procedure Take_Outbound
     (Sess    : in out Server_Session;
      Output  : out Octet_Array;
      Out_Len : out Natural)
   is
   begin
      if Sess.Conn.Out_Len = 0 then
         Flush_Pending_Responses (Sess);
      end if;
      Drain_Outbound (Sess.Conn, Output, Out_Len);
   end Take_Outbound;

end HTTP2_Webserver.Session;
