with HTTP2.Fields; use HTTP2.Fields;

package body HTTP2.Connection
  with SPARK_Mode => On
is
   function Peer_Role (Role : Endpoint_Role) return Endpoint_Role is
     (case Role is
        when Client => Server,
        when Server => Client);

   function Empty_Event return Inbound_Event is
     (Kind            => Event_None,
      Stream          => Connection_Stream_ID,
      Promised_Stream => Connection_Stream_ID,
      End_Stream      => False,
      Status          => Status_OK,
      Fields          => Empty_Field_List,
      Has_Priority    => False,
      Priority        => (Exclusive => False, Dependency => 0, Weight => 0),
      Pad_Length      => 0,
      Data_Offset     => 0,
      Data_Length     => 0,
      Ping_Payload    => [others => 0],
      Error           => Err_No_Error,
      Last_Stream     => Connection_Stream_ID);

   procedure Append_Outbound_Bytes
     (Out_Buf : in out Outbound_Buffer;
      Out_Len : in out Outbound_Len_Type;
      Data    : Octet_Array;
      OK      : out Boolean)
     with Pre  => Data'Length <= Max_Outbound_Buffer_Size,
          Post =>
            (if Data'Length <= Max_Outbound_Buffer_Size - Out_Len'Old then
               OK and then Out_Len = Out_Len'Old + Data'Length
             else
               not OK and then Out_Len = Out_Len'Old);

   procedure Append_Outbound_Bytes
     (Out_Buf : in out Outbound_Buffer;
      Out_Len : in out Outbound_Len_Type;
      Data    : Octet_Array;
      OK      : out Boolean)
   is
   begin
      if Data'Length > Max_Outbound_Buffer_Size - Out_Len then
         OK := False;
         return;
      end if;

      for I in 0 .. Data'Length - 1 loop
         Out_Buf (Out_Len + 1 + I) := Data (Data'First + I);
      end loop;
      Out_Len := Out_Len + Data'Length;
      OK := True;
   end Append_Outbound_Bytes;

   procedure Append_Outbound_Frame
     (Out_Buf    : in out Outbound_Buffer;
      Out_Len    : in out Outbound_Len_Type;
      Frame_Type : Frame_Type_Code;
      Flags      : Frame_Flags;
      Stream     : Stream_ID;
      Payload    : Octet_Array;
      OK         : out Boolean)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size),
          Post =>
            (if Payload'Length
                <= Max_Outbound_Buffer_Size - Frame_Header_Size
                and then Frame_Header_Size + Payload'Length
                         <= Max_Outbound_Buffer_Size - Out_Len'Old
             then
               OK
               and then Out_Len =
                 Out_Len'Old + Frame_Header_Size + Payload'Length
             else
               not OK and then Out_Len = Out_Len'Old);

   procedure Append_Outbound_Frame
     (Out_Buf    : in out Outbound_Buffer;
      Out_Len    : in out Outbound_Len_Type;
      Frame_Type : Frame_Type_Code;
      Flags      : Frame_Flags;
      Stream     : Stream_ID;
      Payload    : Octet_Array;
      OK         : out Boolean)
   is
      Hdr_Buf : Octet_Array (0 .. Frame_Header_Size - 1);
      Hdr     : constant Frame_Header :=
        (Length     => UInt24 (Payload'Length),
         Frame_Type => Frame_Type,
         Flags      => Flags,
         Stream     => Stream);
      Step_OK : Boolean;
   begin
      if Payload'Length > Max_Outbound_Buffer_Size - Frame_Header_Size then
         OK := False;
         return;
      end if;
      if Frame_Header_Size + Payload'Length
        > Max_Outbound_Buffer_Size - Out_Len
      then
         OK := False;
         return;
      end if;

      Encode_Header (Hdr, Hdr_Buf);
      Append_Outbound_Bytes (Out_Buf, Out_Len, Hdr_Buf, Step_OK);
      if not Step_OK then
         OK := False;
         return;
      end if;

      if Payload'Length > 0 then
         Append_Outbound_Bytes (Out_Buf, Out_Len, Payload, Step_OK);
         OK := Step_OK;
      else
         OK := True;
      end if;
   end Append_Outbound_Frame;

   procedure Emit_Connection_Error
     (Conn  : in out Connection;
      Code  : Error_Code;
      Event : out Inbound_Event)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old
                  and then Conn.State = Closed;

   procedure Emit_Connection_Error
     (Conn  : in out Connection;
      Code  : Error_Code;
      Event : out Inbound_Event)
   is
      GA_Payload : Octet_Array (0 .. GoAway_Min_Size - 1);
      Last_Peer  : constant Stream_ID := Conn.Streams.Last_Peer_Stream_ID;
      Send_Last  : constant Stream_ID :=
        (if Last_Peer < Conn.GoAway_Sent_Last_Stream then
           Last_Peer
         else
           Conn.GoAway_Sent_Last_Stream);
      Dummy_OK   : Boolean;
   begin
      if not Conn.GoAway_Sent_Flag
        or else Send_Last <= Conn.GoAway_Sent_Last_Stream
      then
         Encode_GoAway_Prefix (Send_Last, Code, GA_Payload);
         Append_Outbound_Frame
           (Conn.Out_Buf, Conn.Out_Len, Frame_GoAway, Flag_None,
            Connection_Stream_ID, GA_Payload, Dummy_OK);
         Conn.GoAway_Sent_Flag        := True;
         Conn.GoAway_Sent_Last_Stream := Send_Last;
      end if;
      Conn.State := Closed;

      Event        := Empty_Event;
      Event.Kind   := Event_Connection_Error;
      Event.Error  := Code;
      Event.Status := Make_Connection_Error (Code);
   end Emit_Connection_Error;

   procedure Emit_Stream_Error
     (Conn      : in out Connection;
      Stream    : Non_Zero_Stream_ID;
      Code      : Error_Code;
      Has_Slot  : Boolean;
      Slot      : Stream_Slot_Index;
      Event     : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then (if Has_Slot then
                              Conn.Streams.Entries (Slot).In_Use),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Emit_Stream_Error
     (Conn      : in out Connection;
      Stream    : Non_Zero_Stream_ID;
      Code      : Error_Code;
      Has_Slot  : Boolean;
      Slot      : Stream_Slot_Index;
      Event     : out Inbound_Event)
   is
      RST_Buf  : Octet_Array (0 .. RST_Stream_Payload_Size - 1);
      Dummy_OK : Boolean;
   begin
      Encode_RST_Stream (Code, RST_Buf);
      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_RST_Stream, Flag_None, Stream,
         RST_Buf, Dummy_OK);

      if Has_Slot then
         Set_Stream_State
           (Conn.Streams, Slot, Closed, Closed_By_Local_RST => True);
      end if;

      Event        := Empty_Event;
      Event.Kind   := Event_Stream_Error;
      Event.Stream := Stream;
      Event.Error  := Code;
      Event.Status := Make_Stream_Error (Stream, Code);
   end Emit_Stream_Error;

   procedure Init_Base
     (Conn : out Connection;
      Role : Endpoint_Role)
     with Post => Connection_Valid (Conn)
                  and then Conn.Role = Role
                  and then Conn.Pending_Local_Settings.Count = 0
                  and then
                    (if Role = Client then
                       Conn.Out_Len = Client_Preface_Length
                     else
                       Conn.Out_Len = 0);

   procedure Init_Base
     (Conn : out Connection;
      Role : Endpoint_Role)
   is
      OK           : Boolean;
      Loc_Settings : constant Settings_State := Default_Settings (Role);
   begin
      Conn :=
        (Role                         => Role,
         State                        =>
           (if Role = Server then Awaiting_Preface
            else Awaiting_Initial_Settings),
         Local_Settings               => Loc_Settings,
         Pending_Local_Settings       =>
           (Items => [others => Default_Settings (Client)], Count => 0),
         Peer_Settings                => Default_Settings (Peer_Role (Role)),
         Send_Conn_Window             =>
           Connection_Window (Default_Initial_Window_Size),
         Recv_Conn_Window             =>
           Connection_Window (Default_Initial_Window_Size),
         Streams                      => Init_Table (Role),
         Encoder                      => Init_Context,
         Decoder                      => Init_Context,
         Expecting_Continuation       => False,
         Continuation_Stream          => 0,
         Continuation_Is_Push_Promise => False,
         Continuation_Promised_Stream => 0,
         Continuation_End_Stream      => False,
         Field_Block_Buf              => [others => 0],
         Field_Block_Len              => 0,
         GoAway_Sent_Flag             => False,
         GoAway_Sent_Last_Stream      => Stream_ID'Last,
         GoAway_Recv_Flag             => False,
         GoAway_Recv_Last_Stream      => Stream_ID'Last,
         GoAway_Recv_Error            => Err_No_Error,
         Out_Buf                      => [others => 0],
         Out_Len                      => 0);

      if Role = Client then
         Append_Outbound_Bytes
           (Conn.Out_Buf, Conn.Out_Len, Client_Connection_Preface, OK);
         pragma Assert (OK);
      end if;
   end Init_Base;

   procedure Initialize
     (Conn : out Connection;
      Role : Endpoint_Role)
   is
      Empty_Payload : constant Octet_Array (1 .. 0) := [others => 0];
      OK            : Boolean;
      Loc_Settings  : constant Settings_State := Default_Settings (Role);
   begin
      Init_Base (Conn, Role);
      Enqueue_Pending (Conn.Pending_Local_Settings, Loc_Settings, OK);
      pragma Assert (OK);
      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Settings, Flag_None,
         Connection_Stream_ID, Empty_Payload, OK);
      pragma Assert (OK);
   end Initialize;

   procedure Initialize_With_Settings
     (Conn    : out Connection;
      Role    : Endpoint_Role;
      Entries : Setting_Entry_Array;
      Status  : out Protocol_Status)
   is
      Payload      : Octet_Array (1 .. Max_Outbound_Buffer_Size);
      Pay_Len      : Natural;
      Loc_Settings : Settings_State := Default_Settings (Role);
      Stat         : Protocol_Status;
      OK           : Boolean;
   begin
      Init_Base (Conn, Role);

      for I in Entries'Range loop
         Apply_Setting (Loc_Settings, Role, Entries (I), Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
      end loop;

      Encode_Settings_Payload (Entries, Payload, Pay_Len);
      Enqueue_Pending (Conn.Pending_Local_Settings, Loc_Settings, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Settings, Flag_None,
         Connection_Stream_ID, Payload (1 .. Pay_Len), OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Status := Status_OK;
   end Initialize_With_Settings;

   procedure Consume_Client_Preface
     (Conn     : in out Connection;
      Input    : Octet_Array;
      Consumed : out Natural;
      Status   : out Protocol_Status)
   is
      Evt : Inbound_Event;
   begin
      Consumed := 0;
      if Conn.Role /= Server or else Conn.State /= Awaiting_Preface then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      if Input'Length < Client_Preface_Length then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      if not Matches_Client_Preface (Input) then
         Emit_Connection_Error (Conn, Err_Protocol_Error, Evt);
         Status := Evt.Status;
         return;
      end if;

      Consumed   := Client_Preface_Length;
      Conn.State := Awaiting_Initial_Settings;
      Status     := Status_OK;
   end Consume_Client_Preface;

   procedure Handle_Settings_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Payload'Length <= Natural (Max_Max_Frame_Size)
                  and then Natural (Header.Length) = Payload'Length,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Settings_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Empty_Payload : constant Octet_Array (1 .. 0) := [others => 0];
      Acked         : Settings_State;
      Stat          : Protocol_Status;
      Apply_Res     : Settings_Apply_Result;
      Win_Stat      : Protocol_Status;
      OK            : Boolean;
   begin
      if Has_Flag (Header.Flags, Flag_Ack) then
         Acknowledge_Oldest (Conn.Pending_Local_Settings, Acked, Stat);
         if not Is_OK (Stat) then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
            return;
         end if;

         if Acked.Header_Table_Size < Conn.Local_Settings.Header_Table_Size
         then
            Notify_Settings_Table_Size_Change
              (Conn.Decoder, Acked.Header_Table_Size,
               Acked.Header_Table_Size, For_Encoder => False);
         else
            Conn.Decoder.Protocol_Max_Size := Acked.Header_Table_Size;
         end if;
         Conn.Local_Settings := Acked;

         Event      := Empty_Event;
         Event.Kind := Event_Settings_Ack;
         return;
      end if;

      if Payload'Length mod Setting_Entry_Size /= 0 then
         Emit_Connection_Error (Conn, Err_Frame_Size_Error, Event);
         return;
      end if;

      Apply_Settings_Payload
        (Conn.Peer_Settings, Peer_Role (Conn.Role), Payload, Apply_Res);
      if not Is_OK (Apply_Res.Status) then
         Emit_Connection_Error
           (Conn, Apply_Res.Status.Conn_Err_Code, Event);
         return;
      end if;

      if Apply_Res.Initial_Window_Changed then
         Adjust_All_Send_Windows
           (Conn.Streams, Apply_Res.Old_Initial_Window,
            Apply_Res.New_Initial_Window, Win_Stat);
         if not Is_OK (Win_Stat) then
            Emit_Connection_Error (Conn, Win_Stat.Conn_Err_Code, Event);
            return;
         end if;
      end if;

      if Apply_Res.Header_Table_Size_Changed then
         Notify_Settings_Table_Size_Change
           (Conn.Encoder, Conn.Peer_Settings.Header_Table_Size,
            Apply_Res.Min_Header_Table_Size_Seen, For_Encoder => True);
      else
         Conn.Encoder.Protocol_Max_Size :=
           Conn.Peer_Settings.Header_Table_Size;
      end if;

      if Conn.State = Awaiting_Initial_Settings then
         Conn.State := Open;
      end if;

      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Settings, Flag_Ack,
         Connection_Stream_ID, Empty_Payload, OK);
      if not OK then
         Emit_Connection_Error (Conn, Err_Internal_Error, Event);
         return;
      end if;

      Event      := Empty_Event;
      Event.Kind := Event_Settings_Received;
   end Handle_Settings_Frame;

   procedure Handle_Ping_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Payload'Length = Ping_Payload_Size,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Ping_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Data : constant Ping_Data := Decode_Ping (Payload);
      OK   : Boolean;
   begin
      Event              := Empty_Event;
      Event.Ping_Payload := Data;

      if Has_Flag (Header.Flags, Flag_Ack) then
         Event.Kind := Event_Ping_Ack;
      else
         Append_Outbound_Frame
           (Conn.Out_Buf, Conn.Out_Len, Frame_Ping, Flag_Ack,
            Connection_Stream_ID, Data, OK);
         if not OK then
            Emit_Connection_Error (Conn, Err_Internal_Error, Event);
            return;
         end if;
         Event.Kind := Event_Ping_Received;
      end if;
   end Handle_Ping_Frame;

   procedure Handle_Window_Update_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Payload'Length = Window_Update_Payload_Size,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Window_Update_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Inc       : Window_Increment;
      Stat      : Protocol_Status;
      Found     : Boolean;
      Slot      : Stream_Slot_Index;
      Cur_State : Stream_State;
   begin
      Decode_Window_Update (Header.Stream, Payload, Inc, Stat);
      if not Is_OK (Stat) then
         if Stat.Scope = Connection_Error then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         else
            Find_Slot (Conn.Streams, Non_Zero_Stream_ID (Header.Stream),
                       Found, Slot);
            Emit_Stream_Error
              (Conn, Non_Zero_Stream_ID (Header.Stream),
               Stat.Stream_Err_Code, Found, Slot, Event);
         end if;
         return;
      end if;

      if Header.Stream = Connection_Stream_ID then
         Apply_Connection_Window_Update (Conn.Send_Conn_Window, Inc, Stat);
         if not Is_OK (Stat) then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
            return;
         end if;
      else
         Cur_State :=
           Lookup_State (Conn.Streams, Non_Zero_Stream_ID (Header.Stream));
         if Cur_State = Idle then
            Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
            return;
         end if;

         Find_Slot (Conn.Streams, Non_Zero_Stream_ID (Header.Stream),
                    Found, Slot);
         if Found then
            Apply_Slot_Send_Window_Update (Conn.Streams, Slot, Inc, Stat);
            if not Is_OK (Stat) then
               Emit_Stream_Error
                 (Conn, Non_Zero_Stream_ID (Header.Stream),
                  Stat.Stream_Err_Code, True, Slot, Event);
               return;
            end if;
         end if;
      end if;

      Event        := Empty_Event;
      Event.Kind   := Event_Window_Update_Received;
      Event.Stream := Header.Stream;
   end Handle_Window_Update_Frame;

   procedure Handle_RST_Stream_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Header.Stream /= Connection_Stream_ID
                  and then Payload'Length = RST_Stream_Payload_Size,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_RST_Stream_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      SID       : constant Non_Zero_Stream_ID :=
        Non_Zero_Stream_ID (Header.Stream);
      Code      : constant Error_Code := Decode_RST_Stream (Payload);
      Cur_State : constant Stream_State := Lookup_State (Conn.Streams, SID);
      Found     : Boolean;
      Slot      : Stream_Slot_Index;
   begin
      if Cur_State = Idle then
         Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
         return;
      end if;

      Find_Slot (Conn.Streams, SID, Found, Slot);
      if Found and then Conn.Streams.Entries (Slot).State /= Closed then
         Set_Stream_State (Conn.Streams, Slot, Closed);
      end if;

      Event        := Empty_Event;
      Event.Kind   := Event_RST_Stream_Received;
      Event.Stream := SID;
      Event.Error  := Code;
   end Handle_RST_Stream_Frame;

   procedure Handle_GoAway_Frame
     (Conn    : in out Connection;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Payload'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_GoAway_Frame
     (Conn    : in out Connection;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Info : GoAway_Info;
      Stat : Protocol_Status;
   begin
      Decode_GoAway_Payload (Payload, Info, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Conn.GoAway_Recv_Flag := True;
      if Info.Last_Stream < Conn.GoAway_Recv_Last_Stream then
         Conn.GoAway_Recv_Last_Stream := Info.Last_Stream;
      end if;
      Conn.GoAway_Recv_Error := Info.Error;
      if Conn.State = Open then
         Conn.State := GoAway_Received;
      end if;

      Event             := Empty_Event;
      Event.Kind        := Event_GoAway_Received;
      Event.Last_Stream := Info.Last_Stream;
      Event.Error       := Info.Error;
   end Handle_GoAway_Frame;

   procedure Handle_Data_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Header.Stream /= Connection_Stream_ID
                  and then Payload'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Data_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      SID        : constant Non_Zero_Stream_ID :=
        Non_Zero_Stream_ID (Header.Stream);
      End_Stream : constant Boolean :=
        Has_Flag (Header.Flags, Flag_End_Stream);
      Slice      : Payload_Slice;
      Pad        : Octet;
      Stat       : Protocol_Status;
      Found      : Boolean;
      Slot       : Stream_Slot_Index;
      Cur_State  : Stream_State;
      Next_State : Stream_State;
      Ignored    : Boolean;
   begin
      --  RFC 9113 Section 6.9: Always account for full DATA payload against
      --  connection flow-control window (unless connection error).
      Consume_Recv_Connection_Window
        (Conn.Recv_Conn_Window, Header.Length, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Decode_Data_Payload (Header.Flags, Payload, Slice, Pad, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Find_Slot (Conn.Streams, SID, Found, Slot);
      Cur_State := Lookup_State (Conn.Streams, SID);

      --  Check if stream is past GOAWAY cutoff (Section 6.8).
      Ignored :=
        Conn.GoAway_Sent_Flag
        and then Is_Peer_Initiated (Conn.Role, SID)
        and then SID > Conn.GoAway_Sent_Last_Stream;

      if Cur_State = Closed then
         if (Found and then Conn.Streams.Entries (Slot).Closed_By_Local_RST)
           or else Ignored
         then
            Event := Empty_Event;
            return;
         end if;
         Emit_Connection_Error (Conn, Err_Stream_Closed, Event);
         return;
      end if;

      Transition_On_Recv
        (Cur_State, Frame_Data, End_Stream, SID, Conn.Role,
         (Found and then Conn.Streams.Entries (Slot).Closed_By_Local_RST),
         Next_State, Stat);
      if not Is_OK (Stat) then
         if Stat.Scope = Connection_Error then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         else
            Emit_Stream_Error
              (Conn, SID, Stat.Stream_Err_Code, Found, Slot, Event);
         end if;
         return;
      end if;

      if not Found then
         Emit_Connection_Error (Conn, Err_Internal_Error, Event);
         return;
      end if;

      Consume_Slot_Recv_Window (Conn.Streams, Slot, Header.Length, Stat);
      if not Is_OK (Stat) then
         Emit_Stream_Error
           (Conn, SID, Stat.Stream_Err_Code, True, Slot, Event);
         return;
      end if;

      if Ignored then
         Set_Stream_State (Conn.Streams, Slot, Next_State);
         Event := Empty_Event;
         return;
      end if;

      if Conn.Streams.Entries (Slot).Recv_Phase /= Expect_Data_Or_Trailers then
         Emit_Stream_Error (Conn, SID, Err_Protocol_Error, True, Slot, Event);
         return;
      end if;

      --  Accumulate application payload bytes for content-length verification.
      if UInt32 (Slice.Length)
        > UInt32'Last - Conn.Streams.Entries (Slot).Received_Data_Bytes
      then
         Emit_Stream_Error (Conn, SID, Err_Protocol_Error, True, Slot, Event);
         return;
      end if;

      declare
         New_Bytes : constant UInt32 :=
           Conn.Streams.Entries (Slot).Received_Data_Bytes
           + UInt32 (Slice.Length);
      begin
         if End_Stream then
            if not Validate_Content_Length_Match
                     (Conn.Streams.Entries (Slot).Has_Expected_Content_Len,
                      Conn.Streams.Entries (Slot).Expected_Content_Len,
                      New_Bytes,
                      Conn.Streams.Entries (Slot).Expects_No_Body)
            then
               Emit_Stream_Error
                 (Conn, SID, Err_Protocol_Error, True, Slot, Event);
               return;
            end if;
            Set_Slot_Recv_Data_Progress
              (Conn.Streams, Slot, New_Bytes, Complete);
         else
            Set_Slot_Recv_Data_Progress
              (Conn.Streams, Slot, New_Bytes, Expect_Data_Or_Trailers);
         end if;
      end;

      Set_Stream_State (Conn.Streams, Slot, Next_State);

      Event             := Empty_Event;
      Event.Kind        := Event_Data_Received;
      Event.Stream      := SID;
      Event.End_Stream  := End_Stream;
      Event.Data_Offset := Slice.Offset;
      Event.Data_Length := Slice.Length;
      Event.Pad_Length  := Pad;
   end Handle_Data_Frame;

   procedure Append_Field_Fragment
     (Buf      : in out Field_Block_Buffer;
      Buf_Len  : in out Field_Block_Len_Type;
      Payload  : Octet_Array;
      Fragment : Payload_Slice;
      OK       : out Boolean)
     with Pre => Natural (Fragment.Offset)
                 + Natural (Fragment.Length) <= Payload'Length;

   procedure Append_Field_Fragment
     (Buf      : in out Field_Block_Buffer;
      Buf_Len  : in out Field_Block_Len_Type;
      Payload  : Octet_Array;
      Fragment : Payload_Slice;
      OK       : out Boolean)
   is
      Frag_Len : constant Natural := Natural (Fragment.Length);
      Frag_Off : constant Natural := Natural (Fragment.Offset);
   begin
      if Frag_Len > Max_Field_Block_Size - Buf_Len then
         OK := False;
         return;
      end if;

      for I in 0 .. Frag_Len - 1 loop
         Buf (Buf_Len + 1 + I) := Payload (Payload'First + Frag_Off + I);
      end loop;
      Buf_Len := Buf_Len + Frag_Len;
      OK := True;
   end Append_Field_Fragment;

   procedure Complete_Field_Block
     (Conn  : in out Connection;
      Event : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Conn.Continuation_Stream /= Connection_Stream_ID,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Complete_Field_Block
     (Conn  : in out Connection;
      Event : out Inbound_Event)
   is
      SID           : constant Non_Zero_Stream_ID :=
        Non_Zero_Stream_ID (Conn.Continuation_Stream);
      Is_Push       : constant Boolean := Conn.Continuation_Is_Push_Promise;
      Promised_Raw  : constant Stream_ID := Conn.Continuation_Promised_Stream;
      End_Stream    : constant Boolean := Conn.Continuation_End_Stream;
      Block_Len     : constant Field_Block_Len_Type := Conn.Field_Block_Len;
      Fields        : Field_List;
      Stat          : Protocol_Status;
      Found         : Boolean;
      Slot          : Stream_Slot_Index;
      Cur_State     : Stream_State;
      Next_State    : Stream_State;
      Ignored       : Boolean;
      Req_Info      : Validated_Request_Info;
      Rsp_Info      : Validated_Response_Info;
      Promised_Slot : Stream_Slot_Index;
   begin
      Conn.Expecting_Continuation := False;
      Conn.Field_Block_Len        := 0;

      --  RFC 9113 Section 4.3: Always decompress the reassembled field block.
      Decode_Field_Block
        (Conn.Decoder, Conn.Field_Block_Buf (1 .. Block_Len), Fields, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Find_Slot (Conn.Streams, SID, Found, Slot);
      Cur_State := Lookup_State (Conn.Streams, SID);

      Ignored :=
        Conn.GoAway_Sent_Flag
        and then Is_Peer_Initiated (Conn.Role, SID)
        and then SID > Conn.GoAway_Sent_Last_Stream;

      if Is_Push then
         if Promised_Raw = Connection_Stream_ID
           or else not Is_Server_Stream_ID (Promised_Raw)
         then
            Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
            return;
         end if;

         declare
            Promised_ID : constant Non_Zero_Stream_ID :=
              Non_Zero_Stream_ID (Promised_Raw);
            Target_St   : constant Stream_State :=
              Lookup_State (Conn.Streams, Promised_ID);
         begin
            if Cur_State = Closed
              and then (not Found
                        or else not Conn.Streams.Entries (Slot)
                                      .Closed_By_Local_RST)
            then
               Emit_Connection_Error (Conn, Err_Stream_Closed, Event);
               return;
            end if;

            if Cur_State not in Open | Half_Closed_Local | Closed then
               Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
               return;
            end if;

            Transition_On_Push_Promise_Target
              (Target_St, Is_Send => False, Next => Next_State,
               Status => Stat);
            if not Is_OK (Stat) then
               Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
               return;
            end if;

            Open_New_Stream
              (Conn.Streams, Promised_ID, Next_State,
               Stream_Window (Conn.Peer_Settings.Initial_Window_Size),
               Stream_Window (Conn.Local_Settings.Initial_Window_Size),
               Conn.Local_Settings.Has_Max_Concurrent_Streams,
               Conn.Local_Settings.Max_Concurrent_Streams,
               Promised_Slot, Stat);
            if not Is_OK (Stat) then
               if Stat.Scope = Connection_Error then
                  Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
               else
                  Emit_Stream_Error
                    (Conn, Promised_ID, Stat.Stream_Err_Code, False, 1,
                     Event);
               end if;
               return;
            end if;

            Validate_Request_Headers
              (Fields, Is_Push_Promise => True, Stream => Promised_ID,
               Info => Req_Info, Status => Stat);
            if not Is_OK (Stat) then
               Emit_Stream_Error
                 (Conn, Promised_ID, Stat.Stream_Err_Code, True,
                  Promised_Slot, Event);
               return;
            end if;

            Set_Slot_Expects_No_Body
              (Conn.Streams, Promised_Slot, Req_Info.Is_Head);

            Event                 := Empty_Event;
            Event.Kind            := Event_Push_Promise_Received;
            Event.Stream          := SID;
            Event.Promised_Stream := Promised_ID;
            Event.Fields          := Fields;
            return;
         end;
      end if;

      --  HEADERS frame completion (new stream or existing stream).
      if Cur_State = Idle then
         if not (Conn.Role = Server and then Is_Client_Stream_ID (SID)) then
            Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
            return;
         end if;

         Transition_On_Recv
           (Idle, Frame_Headers, End_Stream, SID, Conn.Role, False,
            Next_State, Stat);
         if not Is_OK (Stat) then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
            return;
         end if;

         Open_New_Stream
           (Conn.Streams, SID, Next_State,
            Stream_Window (Conn.Peer_Settings.Initial_Window_Size),
            Stream_Window (Conn.Local_Settings.Initial_Window_Size),
            Conn.Local_Settings.Has_Max_Concurrent_Streams,
            Conn.Local_Settings.Max_Concurrent_Streams,
            Slot, Stat);
         if not Is_OK (Stat) then
            if Stat.Scope = Connection_Error then
               Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
            else
               Emit_Stream_Error
                 (Conn, SID, Stat.Stream_Err_Code, False, 1, Event);
            end if;
            return;
         end if;

         if Ignored then
            Event := Empty_Event;
            return;
         end if;

         Validate_Request_Headers
           (Fields, Is_Push_Promise => False, Stream => SID,
            Info => Req_Info, Status => Stat);
         if not Is_OK (Stat) then
            Emit_Stream_Error
              (Conn, SID, Stat.Stream_Err_Code, True, Slot, Event);
            return;
         end if;

         if End_Stream then
            if not Validate_Content_Length_Match
                     (Req_Info.Has_Content_Length, Req_Info.Content_Length,
                      0, Req_Info.Is_Head)
            then
               Emit_Stream_Error
                 (Conn, SID, Err_Protocol_Error, True, Slot, Event);
               return;
            end if;
            Set_Slot_Recv_Headers_Info
              (Conn.Streams, Slot, Req_Info.Is_Connect, Req_Info.Is_Head,
               Req_Info.Has_Content_Length, Req_Info.Content_Length,
               Complete);
         else
            Set_Slot_Recv_Headers_Info
              (Conn.Streams, Slot, Req_Info.Is_Connect, Req_Info.Is_Head,
               Req_Info.Has_Content_Length, Req_Info.Content_Length,
               Expect_Data_Or_Trailers);
         end if;

         Event            := Empty_Event;
         Event.Kind       := Event_Headers_Received;
         Event.Stream     := SID;
         Event.End_Stream := End_Stream;
         Event.Fields     := Fields;
         return;
      end if;

      if Cur_State = Closed then
         if (Found and then Conn.Streams.Entries (Slot).Closed_By_Local_RST)
           or else Ignored
         then
            Event := Empty_Event;
            return;
         end if;
         Emit_Connection_Error (Conn, Err_Stream_Closed, Event);
         return;
      end if;

      Transition_On_Recv
        (Cur_State, Frame_Headers, End_Stream, SID, Conn.Role,
         (Found and then Conn.Streams.Entries (Slot).Closed_By_Local_RST),
         Next_State, Stat);
      if not Is_OK (Stat) then
         if Stat.Scope = Connection_Error then
            Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         else
            Emit_Stream_Error
              (Conn, SID, Stat.Stream_Err_Code, Found, Slot, Event);
         end if;
         return;
      end if;

      if not Found then
         Emit_Connection_Error (Conn, Err_Internal_Error, Event);
         return;
      end if;

      if Conn.Streams.Entries (Slot).Is_Connect_Tunnel then
         Emit_Stream_Error (Conn, SID, Err_Protocol_Error, True, Slot, Event);
         return;
      end if;

      if Conn.Streams.Entries (Slot).Recv_Phase = Expect_Initial_Headers then
         if Conn.Role = Client then
            Validate_Response_Headers
              (Fields, End_Stream, SID, Rsp_Info, Stat);
            if not Is_OK (Stat) then
               Emit_Stream_Error
                 (Conn, SID, Stat.Stream_Err_Code, True, Slot, Event);
               return;
            end if;

            if Rsp_Info.Is_Informational then
               null;
            else
               declare
                  No_Body : constant Boolean :=
                    Conn.Streams.Entries (Slot).Expects_No_Body
                    or else Rsp_Info.No_Content_Status;
               begin
                  if End_Stream then
                     if not Validate_Content_Length_Match
                              (Rsp_Info.Has_Content_Length,
                               Rsp_Info.Content_Length, 0, No_Body)
                     then
                        Emit_Stream_Error
                          (Conn, SID, Err_Protocol_Error, True, Slot, Event);
                        return;
                     end if;
                     Set_Slot_Recv_Headers_Info
                       (Conn.Streams, Slot, False, No_Body,
                        Rsp_Info.Has_Content_Length, Rsp_Info.Content_Length,
                        Complete);
                  else
                     Set_Slot_Recv_Headers_Info
                       (Conn.Streams, Slot, False, No_Body,
                        Rsp_Info.Has_Content_Length, Rsp_Info.Content_Length,
                        Expect_Data_Or_Trailers);
                  end if;
               end;
            end if;
         else
            Emit_Stream_Error
              (Conn, SID, Err_Protocol_Error, True, Slot, Event);
            return;
         end if;

      elsif Conn.Streams.Entries (Slot).Recv_Phase = Expect_Data_Or_Trailers
      then
         Validate_Trailers (Fields, End_Stream, SID, Stat);
         if not Is_OK (Stat) then
            Emit_Stream_Error
              (Conn, SID, Stat.Stream_Err_Code, True, Slot, Event);
            return;
         end if;
         if not Validate_Content_Length_Match
                  (Conn.Streams.Entries (Slot).Has_Expected_Content_Len,
                   Conn.Streams.Entries (Slot).Expected_Content_Len,
                   Conn.Streams.Entries (Slot).Received_Data_Bytes,
                   Conn.Streams.Entries (Slot).Expects_No_Body)
         then
            Emit_Stream_Error
              (Conn, SID, Err_Protocol_Error, True, Slot, Event);
            return;
         end if;
         Set_Slot_Recv_Data_Progress
           (Conn.Streams, Slot,
            Conn.Streams.Entries (Slot).Received_Data_Bytes, Complete);
      else
         Emit_Stream_Error (Conn, SID, Err_Protocol_Error, True, Slot, Event);
         return;
      end if;

      Set_Stream_State (Conn.Streams, Slot, Next_State);

      Event            := Empty_Event;
      Event.Kind       := Event_Headers_Received;
      Event.Stream     := SID;
      Event.End_Stream := End_Stream;
      Event.Fields     := Fields;
   end Complete_Field_Block;

   procedure Handle_Headers_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Header.Stream /= Connection_Stream_ID
                  and then Payload'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Headers_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Has_Prio : Boolean;
      Prio     : Priority_Spec;
      Frag     : Payload_Slice;
      Pad      : Octet;
      Stat     : Protocol_Status;
      Frag_OK  : Boolean;
   begin
      Decode_Headers_Payload
        (Header.Flags, Payload, Has_Prio, Prio, Frag, Pad, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Conn.Field_Block_Len              := 0;
      Conn.Expecting_Continuation       := True;
      Conn.Continuation_Stream          := Header.Stream;
      Conn.Continuation_Is_Push_Promise := False;
      Conn.Continuation_Promised_Stream := 0;
      Conn.Continuation_End_Stream      :=
        Has_Flag (Header.Flags, Flag_End_Stream);

      Append_Field_Fragment
        (Conn.Field_Block_Buf, Conn.Field_Block_Len, Payload, Frag, Frag_OK);
      if not Frag_OK then
         Conn.Expecting_Continuation := False;
         Emit_Connection_Error (Conn, Err_Compression_Error, Event);
         return;
      end if;

      if Has_Flag (Header.Flags, Flag_End_Headers) then
         Complete_Field_Block (Conn, Event);
         if Event.Kind = Event_Headers_Received then
            Event.Has_Priority := Has_Prio;
            Event.Priority     := Prio;
            Event.Pad_Length   := Pad;
         end if;
      else
         Event              := Empty_Event;
         Event.Has_Priority := Has_Prio;
         Event.Priority     := Prio;
         Event.Pad_Length   := Pad;
      end if;
   end Handle_Headers_Frame;

   procedure Handle_Push_Promise_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Header.Stream /= Connection_Stream_ID
                  and then Payload'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Push_Promise_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Promised : Stream_ID;
      Frag     : Payload_Slice;
      Pad      : Octet;
      Stat     : Protocol_Status;
      Frag_OK  : Boolean;
   begin
      --  RFC 9113 Section 8.4 & 6.5.2: Server MUST NOT receive PUSH_PROMISE,
      --  and Client with acknowledged ENABLE_PUSH=0 rejects PUSH_PROMISE.
      if Conn.Role = Server or else not Conn.Local_Settings.Enable_Push then
         Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
         return;
      end if;

      Decode_Push_Promise_Payload
        (Header.Flags, Payload, Promised, Frag, Pad, Stat);
      if not Is_OK (Stat) then
         Emit_Connection_Error (Conn, Stat.Conn_Err_Code, Event);
         return;
      end if;

      Conn.Field_Block_Len              := 0;
      Conn.Expecting_Continuation       := True;
      Conn.Continuation_Stream          := Header.Stream;
      Conn.Continuation_Is_Push_Promise := True;
      Conn.Continuation_Promised_Stream := Promised;
      Conn.Continuation_End_Stream      := False;

      Append_Field_Fragment
        (Conn.Field_Block_Buf, Conn.Field_Block_Len, Payload, Frag, Frag_OK);
      if not Frag_OK then
         Conn.Expecting_Continuation := False;
         Emit_Connection_Error (Conn, Err_Compression_Error, Event);
         return;
      end if;

      if Has_Flag (Header.Flags, Flag_End_Headers) then
         Complete_Field_Block (Conn, Event);
         if Event.Kind = Event_Push_Promise_Received then
            Event.Pad_Length := Pad;
         end if;
      else
         Event            := Empty_Event;
         Event.Pad_Length := Pad;
      end if;
   end Handle_Push_Promise_Frame;

   procedure Handle_Continuation_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Header.Stream /= Connection_Stream_ID
                  and then Payload'Length <= Natural (Max_Max_Frame_Size)
                  and then Natural (Header.Length) = Payload'Length,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Handle_Continuation_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Frag    : constant Payload_Slice :=
        (Offset => 0, Length => Header.Length);
      Frag_OK : Boolean;
   begin
      if not Conn.Expecting_Continuation
        or else Header.Stream /= Conn.Continuation_Stream
      then
         Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
         return;
      end if;

      Append_Field_Fragment
        (Conn.Field_Block_Buf, Conn.Field_Block_Len, Payload, Frag, Frag_OK);
      if not Frag_OK then
         Conn.Expecting_Continuation := False;
         Emit_Connection_Error (Conn, Err_Compression_Error, Event);
         return;
      end if;

      if Has_Flag (Header.Flags, Flag_End_Headers) then
         Complete_Field_Block (Conn, Event);
      else
         Event := Empty_Event;
      end if;
   end Handle_Continuation_Frame;

   procedure Process_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
   is
      Hdr_Stat : Protocol_Status;
      Found    : Boolean;
      Slot     : Stream_Slot_Index;
   begin
      if Conn.State = Awaiting_Preface or else Conn.State = Closed then
         Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
         return;
      end if;

      --  RFC 9113 Section 3.4: First frame received MUST be non-ACK SETTINGS.
      if Conn.State = Awaiting_Initial_Settings then
         if Header.Frame_Type /= Frame_Settings
           or else Header.Stream /= Connection_Stream_ID
           or else Has_Flag (Header.Flags, Flag_Ack)
         then
            Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
            return;
         end if;
      end if;

      --  RFC 9113 Section 4.3, 5.5, 6.10: No other frame type (even unknown
      --  extensions) or stream ID may interrupt a field block sequence.
      if Conn.Expecting_Continuation then
         if Header.Frame_Type /= Frame_Continuation
           or else Header.Stream /= Conn.Continuation_Stream
         then
            Emit_Connection_Error (Conn, Err_Protocol_Error, Event);
            return;
         end if;
      end if;

      Hdr_Stat :=
        Validate_Frame_Header (Header, Conn.Local_Settings.Max_Frame_Size_Val);
      if not Is_OK (Hdr_Stat) then
         if Hdr_Stat.Scope = Connection_Error then
            Emit_Connection_Error (Conn, Hdr_Stat.Conn_Err_Code, Event);
         else
            Find_Slot (Conn.Streams, Non_Zero_Stream_ID (Header.Stream),
                       Found, Slot);
            Emit_Stream_Error
              (Conn, Non_Zero_Stream_ID (Header.Stream),
               Hdr_Stat.Stream_Err_Code, Found, Slot, Event);
         end if;
         return;
      end if;

      case Header.Frame_Type is
         when Frame_Data =>
            Handle_Data_Frame (Conn, Header, Payload, Event);

         when Frame_Headers =>
            Handle_Headers_Frame (Conn, Header, Payload, Event);

         when Frame_Priority =>
            Event := Empty_Event;

         when Frame_RST_Stream =>
            Handle_RST_Stream_Frame (Conn, Header, Payload, Event);

         when Frame_Settings =>
            Handle_Settings_Frame (Conn, Header, Payload, Event);

         when Frame_Push_Promise =>
            Handle_Push_Promise_Frame (Conn, Header, Payload, Event);

         when Frame_Ping =>
            Handle_Ping_Frame (Conn, Header, Payload, Event);

         when Frame_GoAway =>
            Handle_GoAway_Frame (Conn, Payload, Event);

         when Frame_Window_Update =>
            Handle_Window_Update_Frame (Conn, Header, Payload, Event);

         when Frame_Continuation =>
            Handle_Continuation_Frame (Conn, Header, Payload, Event);

         when others =>
            --  RFC 9113 Section 4.1 & 5.5: Discard unknown frame types.
            Event := Empty_Event;
      end case;
   end Process_Frame;

   procedure Emit_Header_Block_Frames
     (Out_Buf      : in out Outbound_Buffer;
      Out_Len      : in out Outbound_Len_Type;
      Max_Frame_Sz : Max_Frame_Size;
      First_Type   : Frame_Type_Code;
      First_Flag   : Frame_Flags;
      Stream       : Non_Zero_Stream_ID;
      Prefix       : Octet_Array;
      Block        : Octet_Array;
      OK           : out Boolean)
     with Pre => First_Type in Frame_Headers | Frame_Push_Promise
                 and then Prefix'Length <= Push_Promise_Min_Size
                 and then Block'Length <= Max_Field_Block_Size;

   procedure Emit_Header_Block_Frames
     (Out_Buf      : in out Outbound_Buffer;
      Out_Len      : in out Outbound_Len_Type;
      Max_Frame_Sz : Max_Frame_Size;
      First_Type   : Frame_Type_Code;
      First_Flag   : Frame_Flags;
      Stream       : Non_Zero_Stream_ID;
      Prefix       : Octet_Array;
      Block        : Octet_Array;
      OK           : out Boolean)
   is
      Max_Pay   : constant Natural := Natural (Max_Frame_Sz);
      First_Cap : constant Natural := Max_Pay - Prefix'Length;
      Take      : constant Natural :=
        (if Block'Length <= First_Cap then Block'Length else First_Cap);
      Pos       : Natural := Take;
      First_Buf : Octet_Array (1 .. Max_Field_Block_Size + 4) := [others => 0];
      Flags_Val : Frame_Flags := First_Flag;
      Step_OK   : Boolean;
   begin
      if Prefix'Length + Take > Max_Field_Block_Size + 4 then
         OK := False;
         return;
      end if;

      for I in 0 .. Prefix'Length - 1 loop
         First_Buf (1 + I) := Prefix (Prefix'First + I);
      end loop;
      for I in 0 .. Take - 1 loop
         First_Buf (1 + Prefix'Length + I) := Block (Block'First + I);
      end loop;

      if Pos = Block'Length then
         Flags_Val := Flags_Val or Flag_End_Headers;
      end if;

      Append_Outbound_Frame
        (Out_Buf, Out_Len, First_Type, Flags_Val, Stream,
         First_Buf (1 .. Prefix'Length + Take), Step_OK);
      if not Step_OK then
         OK := False;
         return;
      end if;

      while Pos < Block'Length loop
         pragma Loop_Invariant (Pos < Block'Length);
         pragma Loop_Variant (Decreases => Block'Length - Pos);

         declare
            Rem_Len : constant Natural := Block'Length - Pos;
            Chunk   : constant Natural :=
              (if Rem_Len <= Max_Pay then Rem_Len else Max_Pay);
            C_Flags : constant Frame_Flags :=
              (if Pos + Chunk = Block'Length then Flag_End_Headers
               else Flag_None);
         begin
            Append_Outbound_Frame
              (Out_Buf, Out_Len, Frame_Continuation, C_Flags, Stream,
               Block (Block'First + Pos .. Block'First + Pos + Chunk - 1),
               Step_OK);
            if not Step_OK then
               OK := False;
               return;
            end if;
            Pos := Pos + Chunk;
         end;
      end loop;

      OK := True;
   end Emit_Header_Block_Frames;

   procedure Queue_Request_Headers
     (Conn        : in out Connection;
      Stream      : Non_Zero_Stream_ID;
      Fields      : Field_List;
      End_Stream  : Boolean;
      Use_Huffman : Boolean;
      Status      : out Protocol_Status)
   is
      Req_Info   : Validated_Request_Info;
      Stat       : Protocol_Status;
      Cur_State  : Stream_State;
      Next_State : Stream_State;
      Slot       : Stream_Slot_Index;
      Block      : Field_Block_Buffer;
      Block_Len  : Natural;
      OK         : Boolean;
      Empty_Pfx  : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      if Conn.Role /= Client
        or else Conn.State = Closed
        or else Conn.GoAway_Recv_Flag
        or else not Is_Client_Stream_ID (Stream)
      then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Validate_Request_Headers
        (Fields, Is_Push_Promise => False, Stream => Stream,
         Info => Req_Info, Status => Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Cur_State := Lookup_State (Conn.Streams, Stream);
      if Cur_State /= Idle then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Transition_On_Send
        (Cur_State, Frame_Headers, End_Stream, Stream, Conn.Role,
         Next_State, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Open_New_Stream
        (Conn.Streams, Stream, Next_State,
         Stream_Window (Conn.Peer_Settings.Initial_Window_Size),
         Stream_Window (Conn.Local_Settings.Initial_Window_Size),
         Conn.Peer_Settings.Has_Max_Concurrent_Streams,
         Conn.Peer_Settings.Max_Concurrent_Streams,
         Slot, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Set_Slot_Send_Headers_Info
        (Conn.Streams, Slot, Req_Info.Is_Connect, Req_Info.Is_Head,
         (if End_Stream then Complete else Expect_Data_Or_Trailers));

      Encode_Field_Block
        (Conn.Encoder, Fields, Use_Huffman, Block, Block_Len, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Emit_Header_Block_Frames
        (Conn.Out_Buf, Conn.Out_Len, Conn.Peer_Settings.Max_Frame_Size_Val,
         Frame_Headers,
         (if End_Stream then Flag_End_Stream else Flag_None),
         Stream, Empty_Pfx, Block (1 .. Block_Len), OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Status := Status_OK;
   end Queue_Request_Headers;

   procedure Queue_Response_Headers
     (Conn        : in out Connection;
      Stream      : Non_Zero_Stream_ID;
      Fields      : Field_List;
      End_Stream  : Boolean;
      Use_Huffman : Boolean;
      Status      : out Protocol_Status)
   is
      Found      : Boolean;
      Slot       : Stream_Slot_Index;
      Cur_State  : Stream_State;
      Next_State : Stream_State;
      Rsp_Info   : Validated_Response_Info;
      Stat       : Protocol_Status;
      Block      : Field_Block_Buffer;
      Block_Len  : Natural;
      OK         : Boolean;
      Empty_Pfx  : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      if Conn.Role /= Server or else Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Find_Slot (Conn.Streams, Stream, Found, Slot);
      Cur_State := Lookup_State (Conn.Streams, Stream);
      if not Found then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Transition_On_Send
        (Cur_State, Frame_Headers, End_Stream, Stream, Conn.Role,
         Next_State, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      if Conn.Streams.Entries (Slot).Send_Phase = Expect_Initial_Headers then
         Validate_Response_Headers
           (Fields, End_Stream, Stream, Rsp_Info, Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
         if not Rsp_Info.Is_Informational then
            Set_Slot_Send_Phase
              (Conn.Streams, Slot,
               (if End_Stream then Complete else Expect_Data_Or_Trailers));
         end if;
      elsif Conn.Streams.Entries (Slot).Send_Phase = Expect_Data_Or_Trailers
      then
         Validate_Trailers (Fields, End_Stream, Stream, Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
         Set_Slot_Send_Phase (Conn.Streams, Slot, Complete);
      else
         Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         return;
      end if;

      Set_Stream_State (Conn.Streams, Slot, Next_State);

      Encode_Field_Block
        (Conn.Encoder, Fields, Use_Huffman, Block, Block_Len, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Emit_Header_Block_Frames
        (Conn.Out_Buf, Conn.Out_Len, Conn.Peer_Settings.Max_Frame_Size_Val,
         Frame_Headers,
         (if End_Stream then Flag_End_Stream else Flag_None),
         Stream, Empty_Pfx, Block (1 .. Block_Len), OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Status := Status_OK;
   end Queue_Response_Headers;

   procedure Queue_Data
     (Conn       : in out Connection;
      Stream     : Non_Zero_Stream_ID;
      Data       : Octet_Array;
      End_Stream : Boolean;
      Status     : out Protocol_Status)
   is
      Found      : Boolean;
      Slot       : Stream_Slot_Index;
      Cur_State  : Stream_State;
      Next_State : Stream_State;
      Stat       : Protocol_Status;
      OK         : Boolean;
   begin
      if Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      if Data'Length > Natural (Conn.Peer_Settings.Max_Frame_Size_Val) then
         Status := Make_Connection_Error (Err_Frame_Size_Error);
         return;
      end if;

      Find_Slot (Conn.Streams, Stream, Found, Slot);
      Cur_State := Lookup_State (Conn.Streams, Stream);
      if not Found then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Transition_On_Send
        (Cur_State, Frame_Data, End_Stream, Stream, Conn.Role,
         Next_State, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Consume_Slot_Send_Windows
        (Conn.Streams, Slot, Conn.Send_Conn_Window, UInt24 (Data'Length),
         Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Data,
         (if End_Stream then Flag_End_Stream else Flag_None),
         Stream, Data, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Set_Stream_State (Conn.Streams, Slot, Next_State);
      if End_Stream then
         Set_Slot_Send_Phase (Conn.Streams, Slot, Complete);
      end if;

      Status := Status_OK;
   end Queue_Data;

   procedure Queue_Settings
     (Conn    : in out Connection;
      Entries : Setting_Entry_Array;
      Status  : out Protocol_Status)
   is
      Pay_Len   : Natural;
      New_Snap  : Settings_State := Conn.Local_Settings;
      Stat      : Protocol_Status;
      Queue_OK  : Boolean;
      Frame_OK  : Boolean;
   begin
      if Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      if Entries'Length >
        (Max_Outbound_Buffer_Size - Frame_Header_Size) / Setting_Entry_Size
      then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      for I in Entries'Range loop
         Apply_Setting (New_Snap, Conn.Role, Entries (I), Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
      end loop;

      Enqueue_Pending (Conn.Pending_Local_Settings, New_Snap, Queue_OK);
      if not Queue_OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      declare
         Payload : Octet_Array (1 .. Max_Outbound_Buffer_Size);
      begin
         Encode_Settings_Payload (Entries, Payload, Pay_Len);
         Append_Outbound_Frame
           (Conn.Out_Buf, Conn.Out_Len, Frame_Settings, Flag_None,
            Connection_Stream_ID, Payload (1 .. Pay_Len), Frame_OK);
      end;
      if not Frame_OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Status := Status_OK;
   end Queue_Settings;

   procedure Queue_Push_Promise
     (Conn            : in out Connection;
      Assoc_Stream    : Non_Zero_Stream_ID;
      Promised_Stream : Non_Zero_Stream_ID;
      Fields          : Field_List;
      Use_Huffman     : Boolean;
      Status          : out Protocol_Status)
   is
      Assoc_State : Stream_State;
      Target_St   : Stream_State;
      Next_Target : Stream_State;
      Req_Info    : Validated_Request_Info;
      Stat        : Protocol_Status;
      Slot        : Stream_Slot_Index;
      Pfx         : Octet_Array (0 .. Push_Promise_Min_Size - 1);
      Block       : Field_Block_Buffer;
      Block_Len   : Natural;
      OK          : Boolean;
   begin
      if Conn.Role /= Server
        or else Conn.State = Closed
        or else not Conn.Peer_Settings.Enable_Push
        or else not Is_Server_Stream_ID (Promised_Stream)
      then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Assoc_State := Lookup_State (Conn.Streams, Assoc_Stream);
      if Assoc_State not in Open | Half_Closed_Remote then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Target_St := Lookup_State (Conn.Streams, Promised_Stream);
      Transition_On_Push_Promise_Target
        (Target_St, Is_Send => True, Next => Next_Target, Status => Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Validate_Request_Headers
        (Fields, Is_Push_Promise => True, Stream => Promised_Stream,
         Info => Req_Info, Status => Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Open_New_Stream
        (Conn.Streams, Promised_Stream, Next_Target,
         Stream_Window (Conn.Peer_Settings.Initial_Window_Size),
         Stream_Window (Conn.Local_Settings.Initial_Window_Size),
         False, 0, Slot, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      Set_Slot_Expects_No_Body (Conn.Streams, Slot, Req_Info.Is_Head);

      Encode_Push_Promise_Prefix (Promised_Stream, Pfx);
      Encode_Field_Block
        (Conn.Encoder, Fields, Use_Huffman, Block, Block_Len, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Emit_Header_Block_Frames
        (Conn.Out_Buf, Conn.Out_Len, Conn.Peer_Settings.Max_Frame_Size_Val,
         Frame_Push_Promise, Flag_None, Assoc_Stream,
         Pfx, Block (1 .. Block_Len), OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Status := Status_OK;
   end Queue_Push_Promise;

   procedure Queue_Ping
     (Conn   : in out Connection;
      Data   : Ping_Data;
      Ack    : Boolean;
      Status : out Protocol_Status)
   is
      OK : Boolean;
   begin
      if Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Ping,
         (if Ack then Flag_Ack else Flag_None),
         Connection_Stream_ID, Data, OK);
      Status :=
        (if OK then Status_OK else Make_Connection_Error (Err_Internal_Error));
   end Queue_Ping;

   procedure Queue_Window_Update
     (Conn      : in out Connection;
      Stream    : Stream_ID;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
   is
      Pay   : Octet_Array (0 .. Window_Update_Payload_Size - 1);
      Stat  : Protocol_Status;
      Found : Boolean;
      Slot  : Stream_Slot_Index;
      OK    : Boolean;
   begin
      if Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      if Stream = Connection_Stream_ID then
         Apply_Connection_Window_Update
           (Conn.Recv_Conn_Window, Increment, Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
      else
         Find_Slot (Conn.Streams, Non_Zero_Stream_ID (Stream), Found, Slot);
         if not Found then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
         Apply_Slot_Recv_Window_Update (Conn.Streams, Slot, Increment, Stat);
         if not Is_OK (Stat) then
            Status := Stat;
            return;
         end if;
      end if;

      Encode_Window_Update (Increment, Pay);
      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_Window_Update, Flag_None, Stream,
         Pay, OK);
      Status :=
        (if OK then Status_OK else Make_Connection_Error (Err_Internal_Error));
   end Queue_Window_Update;

   procedure Queue_RST_Stream
     (Conn   : in out Connection;
      Stream : Non_Zero_Stream_ID;
      Error  : Error_Code;
      Status : out Protocol_Status)
   is
      Found : Boolean;
      Slot  : Stream_Slot_Index;
      Pay   : Octet_Array (0 .. RST_Stream_Payload_Size - 1);
      OK    : Boolean;
   begin
      if Conn.State = Closed or else Lookup_State (Conn.Streams, Stream) = Idle
      then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Find_Slot (Conn.Streams, Stream, Found, Slot);
      if Found then
         Set_Stream_State
           (Conn.Streams, Slot, Closed, Closed_By_Local_RST => True);
      end if;

      Encode_RST_Stream (Error, Pay);
      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_RST_Stream, Flag_None, Stream, Pay,
         OK);
      Status :=
        (if OK then Status_OK else Make_Connection_Error (Err_Internal_Error));
   end Queue_RST_Stream;

   procedure Queue_GoAway
     (Conn        : in out Connection;
      Last_Stream : Stream_ID;
      Error       : Error_Code;
      Status      : out Protocol_Status)
   is
      Pay : Octet_Array (0 .. GoAway_Min_Size - 1);
      OK  : Boolean;
   begin
      if Conn.State = Closed then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      --  RFC 9113 Section 6.8: Endpoints MUST NOT increase Last_Stream_ID.
      if Conn.GoAway_Sent_Flag
        and then Last_Stream > Conn.GoAway_Sent_Last_Stream
      then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Encode_GoAway_Prefix (Last_Stream, Error, Pay);
      Append_Outbound_Frame
        (Conn.Out_Buf, Conn.Out_Len, Frame_GoAway, Flag_None,
         Connection_Stream_ID, Pay, OK);
      if not OK then
         Status := Make_Connection_Error (Err_Internal_Error);
         return;
      end if;

      Conn.GoAway_Sent_Flag        := True;
      Conn.GoAway_Sent_Last_Stream := Last_Stream;
      if Conn.State = Open then
         Conn.State := GoAway_Sent;
      end if;
      Status := Status_OK;
   end Queue_GoAway;

   procedure Drain_Outbound
     (Conn    : in out Connection;
      Output  : out Octet_Array;
      Out_Len : out Natural)
   is
   begin
      Output := [others => 0];
      Out_Len := Conn.Out_Len;
      for I in 0 .. Out_Len - 1 loop
         Output (Output'First + I) := Conn.Out_Buf (1 + I);
      end loop;
      Conn.Out_Len := 0;
   end Drain_Outbound;

end HTTP2.Connection;
