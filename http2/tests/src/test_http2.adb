with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.Settings;
with HTTP2.Flow_Control;
with HTTP2.Streams;
with HTTP2.HPACK_Huffman;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2.TLS;
with HTTP2.Connection;

procedure Test_HTTP2 is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use HTTP2.Types;
   use HTTP2.Frames;
   use HTTP2.Settings;
   use HTTP2.Flow_Control;
   use HTTP2.Streams;
   use HTTP2.HPACK_Huffman;
   use HTTP2.HPACK;
   use HTTP2.Fields;
   use HTTP2.TLS;
   use HTTP2.Connection;

   procedure Assert (Condition : Boolean; Label : String);
   procedure Test_Types;
   procedure Test_Frames;
   procedure Test_Settings;
   procedure Test_Flow_Control;
   procedure Test_Streams;
   procedure Test_HPACK;
   procedure Test_Fields;
   procedure Test_TLS;
   procedure Test_Connection_End_To_End;
   procedure Test_Initialize_With_Settings;

   procedure Assert (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
         raise Program_Error with "Assertion failed: " & Label;
      end if;
   end Assert;

   procedure Test_Types is
      Short_Preface : constant Octet_Array (0 .. 10) := [others => 16#50#];
      Bad_Preface   : Octet_Array (0 .. 23) := Client_Connection_Preface;
      Extra_Preface : Octet_Array (10 .. 35) := [others => 16#00#];
   begin
      --  Stream ID parity & ownership (RFC 9113 Section 5.1.1)
      Assert (not Is_Client_Stream_ID (0), "Stream 0 not client");
      Assert (not Is_Server_Stream_ID (0), "Stream 0 not server");
      Assert (Is_Client_Stream_ID (1), "Stream 1 is client");
      Assert (Is_Server_Stream_ID (2), "Stream 2 is server");
      Assert (Is_Local_Initiated (Client, 1), "Client owns odd");
      Assert (Is_Peer_Initiated (Client, 2), "Client peer owns even");
      Assert (Is_Local_Initiated (Server, 2), "Server owns even");
      Assert (Is_Peer_Initiated (Server, 1), "Server peer owns odd");

      --  Client connection preface (RFC 9113 Section 3.4)
      Assert (Matches_Client_Preface (Client_Connection_Preface),
              "Exact client preface matches");
      Assert (not Matches_Client_Preface (Short_Preface),
              "Short buffer does not match preface");
      Bad_Preface (23) := 16#00#;
      Assert (not Matches_Client_Preface (Bad_Preface),
              "Corrupted final octet rejected");
      Extra_Preface (10 .. 33) := Client_Connection_Preface;
      Assert (Matches_Client_Preface (Extra_Preface),
              "Non-zero First buffer with trailing bytes matches");

      --  Flag masks & sanitization (RFC 9113 Section 4.1)
      Assert (Sanitize_Flags (Frame_Data, 16#FF#) = 16#09#,
              "DATA flags masked to END_STREAM | PADDED");
      Assert (Sanitize_Flags (Frame_Headers, 16#FF#) = 16#2D#,
              "HEADERS flags masked to 0x2D");
      Assert (Sanitize_Flags (Frame_Settings, 16#FF#) = 16#01#,
              "SETTINGS flags masked to ACK");
      Assert (Sanitize_Flags (Frame_Ping, 16#FF#) = 16#01#,
              "PING flags masked to ACK");
      Assert (Sanitize_Flags (Frame_Priority, 16#FF#) = 16#00#,
              "PRIORITY has no defined flags");
      Assert (Sanitize_Flags (16#FE#, 16#FF#) = 16#00#,
              "Unknown frame type has no defined flags");

      --  Protocol status constructors (RFC 9113 Section 5.4)
      Assert (Is_OK (Status_OK), "Status_OK is OK");
      Assert (not Is_OK (Make_Connection_Error (Err_Protocol_Error)),
              "Connection error is not OK");
      Assert (not Is_OK (Make_Stream_Error (1, Err_Stream_Closed)),
              "Stream error is not OK");
   end Test_Types;

   procedure Test_Frames is
      Buf      : Octet_Array (0 .. 15) := [others => 16#FF#];
      H_In     : Frame_Header;
      H_Out    : Frame_Header;
      P_Spec   : Priority_Spec;
      S_Entry  : Setting_Entry;
      P_Data   : constant Ping_Data :=
        [16#01#, 16#02#, 16#03#, 16#04#, 16#05#, 16#06#, 16#07#, 16#08#];
      Slice    : Payload_Slice;
      Pad      : Octet;
      Has_Prio : Boolean;
      Status   : Protocol_Status;
      Promised : Stream_ID;
      GA_Info  : GoAway_Info;
      Win_Inc  : Window_Increment;
   begin
      --  Header round-trip, reserved bit cleared, unused flags masked
      H_In :=
        (Length     => 16#123456#,
         Frame_Type => Frame_Headers,
         Flags      => 16#FF#,
         Stream     => 16#7ABCDEF1#);
      Encode_Header (H_In, Buf (0 .. 8));
      Assert ((Buf (5) and 16#80#) = 0, "Reserved bit cleared on encode");
      H_Out := Decode_Header (Buf (0 .. 8));
      Assert (H_Out.Length = 16#123456#, "Header length round-trip");
      Assert (H_Out.Frame_Type = Frame_Headers, "Header type round-trip");
      Assert (H_Out.Flags = 16#2D#, "Header unused flags cleared on encode");
      Assert (H_Out.Stream = 16#7ABCDEF1#, "Header stream ID round-trip");

      --  Reserved bit ignored on decode
      Buf (5) := Buf (5) or 16#80#;
      H_Out := Decode_Header (Buf (0 .. 8));
      Assert (H_Out.Stream = 16#7ABCDEF1#, "Reserved bit ignored on decode");

      --  Validate_Frame_Header error scoping (RFC 9113 Section 4.2 & 6)
      Assert
        (Validate_Frame_Header
           ((Length => 20_000, Frame_Type => Frame_Headers,
             Flags => 0, Stream => 1),
            Min_Max_Frame_Size)
         = Make_Connection_Error (Err_Frame_Size_Error),
         "Oversized HEADERS -> connection FRAME_SIZE_ERROR");
      Assert
        (Validate_Frame_Header
           ((Length => 20_000, Frame_Type => Frame_Data,
             Flags => 0, Stream => 3),
            Min_Max_Frame_Size)
         = Make_Stream_Error (3, Err_Frame_Size_Error),
         "Oversized DATA -> stream FRAME_SIZE_ERROR");
      Assert
        (Validate_Frame_Header
           ((Length => 4, Frame_Type => Frame_Priority,
             Flags => 0, Stream => 5),
            Min_Max_Frame_Size)
         = Make_Stream_Error (5, Err_Frame_Size_Error),
         "Wrong PRIORITY length -> stream FRAME_SIZE_ERROR");
      Assert
        (Validate_Frame_Header
           ((Length => 6, Frame_Type => Frame_Settings,
             Flags => Flag_Ack, Stream => 0),
            Min_Max_Frame_Size)
         = Make_Connection_Error (Err_Frame_Size_Error),
         "Non-empty SETTINGS ACK -> connection FRAME_SIZE_ERROR");
      Assert
        (Validate_Frame_Header
           ((Length => 5, Frame_Type => Frame_Settings,
             Flags => 0, Stream => 0),
            Min_Max_Frame_Size)
         = Make_Connection_Error (Err_Frame_Size_Error),
         "SETTINGS length not multiple of 6 -> connection FRAME_SIZE_ERROR");
      Assert
        (Validate_Frame_Header
           ((Length => 8, Frame_Type => Frame_Ping,
             Flags => 0, Stream => 1),
            Min_Max_Frame_Size)
         = Make_Connection_Error (Err_Protocol_Error),
         "PING on non-zero stream -> connection PROTOCOL_ERROR");
      Assert
        (Is_OK
           (Validate_Frame_Header
              ((Length => 12, Frame_Type => 16#FE#,
                Flags => 16#FF#, Stream => 0),
               Min_Max_Frame_Size)),
         "Unknown extension frame type accepted");

      --  DATA padding validation (Section 6.1)
      declare
         Padded_OK  : constant Octet_Array (0 .. 5) :=
           [2, 16#41#, 16#42#, 16#43#, 0, 0];
         Padded_Bad : constant Octet_Array (0 .. 2) := [3, 0, 0];
      begin
         Decode_Data_Payload (Flag_Padded, Padded_OK, Slice, Pad, Status);
         Assert (Is_OK (Status) and then Slice = (Offset => 1, Length => 3)
                 and then Pad = 2,
                 "Valid padded DATA decoded");
         Decode_Data_Payload (Flag_Padded, Padded_Bad, Slice, Pad, Status);
         Assert (Status = Make_Connection_Error (Err_Protocol_Error),
                 "Excessive DATA padding -> PROTOCOL_ERROR");
      end;

      --  PRIORITY, RST_STREAM, SETTINGS, PING, GOAWAY, WINDOW_UPDATE codecs
      Encode_Priority
        ((Exclusive => True, Dependency => 17, Weight => 42), Buf (0 .. 4));
      P_Spec := Decode_Priority (Buf (0 .. 4));
      Assert (P_Spec = (Exclusive => True, Dependency => 17, Weight => 42),
              "PRIORITY round-trip");

      Encode_RST_Stream (Err_Cancel, Buf (0 .. 3));
      Assert (Decode_RST_Stream (Buf (0 .. 3)) = Err_Cancel,
              "RST_STREAM round-trip");

      Encode_Setting
        ((ID => Settings_Max_Frame_Size, Value => 32_768), Buf (0 .. 5));
      S_Entry := Decode_Setting (Buf (0 .. 5));
      Assert (S_Entry = (ID => Settings_Max_Frame_Size, Value => 32_768),
              "SETTINGS entry round-trip");

      Encode_Ping (P_Data, Buf (0 .. 7));
      Assert (Decode_Ping (Buf (0 .. 7)) = P_Data, "PING round-trip");

      Encode_GoAway_Prefix (99, Err_No_Error, Buf (0 .. 7));
      Buf (8 .. 10) := [16#62#, 16#79#, 16#65#];
      Decode_GoAway_Payload (Buf (0 .. 10), GA_Info, Status);
      Assert (Is_OK (Status)
              and then GA_Info.Last_Stream = 99
              and then GA_Info.Error = Err_No_Error
              and then GA_Info.Debug_Data = (Offset => 8, Length => 3),
              "GOAWAY decode with debug data");

      --  HEADERS with both PADDED and PRIORITY
      Buf (0) := 2;
      Encode_Priority
        ((Exclusive => False, Dependency => 3, Weight => 16), Buf (1 .. 5));
      Buf (6 .. 8) := [16#82#, 16#84#, 16#86#];
      Buf (9 .. 10) := [0, 0];
      Decode_Headers_Payload
        (Flag_Padded or Flag_Priority or Flag_End_Headers,
         Buf (0 .. 10), Has_Prio, P_Spec, Slice, Pad, Status);
      Assert (Is_OK (Status) and then Has_Prio
              and then P_Spec = (Exclusive => False, Dependency => 3,
                                 Weight => 16)
              and then Slice = (Offset => 6, Length => 3)
              and then Pad = 2,
              "HEADERS with PADDED + PRIORITY decoded");

      --  PUSH_PROMISE decode
      Encode_Push_Promise_Prefix (4, Buf (0 .. 3));
      Buf (4 .. 6) := [16#82#, 16#84#, 16#86#];
      Decode_Push_Promise_Payload
        (Flag_End_Headers, Buf (0 .. 6), Promised, Slice, Pad, Status);
      Assert (Is_OK (Status) and then Promised = 4
              and then Slice = (Offset => 4, Length => 3),
              "PUSH_PROMISE decoded");

      --  WINDOW_UPDATE valid & zero-increment error scoping (Section 6.9)
      Encode_Window_Update (65_535, Buf (0 .. 3));
      Decode_Window_Update (0, Buf (0 .. 3), Win_Inc, Status);
      Assert (Is_OK (Status) and then Win_Inc = 65_535,
              "WINDOW_UPDATE round-trip");

      Buf (0 .. 3) := [0, 0, 0, 0];
      Decode_Window_Update (0, Buf (0 .. 3), Win_Inc, Status);
      Assert (Status = Make_Connection_Error (Err_Protocol_Error),
              "Zero WINDOW_UPDATE on stream 0 -> conn PROTOCOL_ERROR");
      Decode_Window_Update (7, Buf (0 .. 3), Win_Inc, Status);
      Assert (Status = Make_Stream_Error (7, Err_Protocol_Error),
              "Zero WINDOW_UPDATE on stream 7 -> stream PROTOCOL_ERROR");
   end Test_Frames;

   procedure Test_Settings is
      S         : Settings_State := Default_Settings (Client);
      S_Srv     : constant Settings_State := Default_Settings (Server);
      Stat      : Protocol_Status;
      Payload   : Octet_Array (0 .. 35) := [others => 0];
      Out_Len   : Natural;
      Apply_Res : Settings_Apply_Result;
      Queue     : Settings_Sync_Queue;
      Acked     : Settings_State;
      OK        : Boolean;
   begin
      Assert (S.Enable_Push and then not S_Srv.Enable_Push,
              "Default Enable_Push differs for Client vs Server");

      --  Individual validation rules (RFC 9113 Section 6.5.2)
      Apply_Setting (S, Server, (Settings_Enable_Push, 1), Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "Server sending ENABLE_PUSH=1 -> PROTOCOL_ERROR");
      Apply_Setting (S, Client, (Settings_Enable_Push, 2), Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "ENABLE_PUSH=2 -> PROTOCOL_ERROR");
      Apply_Setting (S, Client, (Settings_Enable_Push, 0), Stat);
      Assert (Is_OK (Stat) and then not S.Enable_Push,
              "Client ENABLE_PUSH=0 accepted");

      Apply_Setting
        (S, Server, (Settings_Initial_Window_Size, 16#80000000#), Stat);
      Assert (Stat = Make_Connection_Error (Err_Flow_Control_Error),
              "INITIAL_WINDOW_SIZE > 2^31-1 -> FLOW_CONTROL_ERROR");

      Apply_Setting (S, Server, (Settings_Max_Frame_Size, 16_383), Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "MAX_FRAME_SIZE < 16384 -> PROTOCOL_ERROR");
      Apply_Setting (S, Server, (Settings_Max_Frame_Size, 16_777_216), Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "MAX_FRAME_SIZE > 2^24-1 -> PROTOCOL_ERROR");

      --  Unknown setting ID ignored cleanly
      Apply_Setting (S, Server, (16#00FF#, 12_345), Stat);
      Assert (Is_OK (Stat), "Unknown setting ID ignored");

      --  Ordered application in payload & tracking min header table size
      Encode_Settings_Payload
        ([(Settings_Header_Table_Size, 1_024),
          (Settings_Header_Table_Size, 2_048),
          (Settings_Max_Concurrent_Streams, 100),
          (Settings_Initial_Window_Size, 32_768),
          (Settings_Max_Frame_Size, 32_768),
          (Settings_Max_Header_List_Size, 8_192)],
         Payload, Out_Len);
      Assert (Out_Len = 36, "Encoded 6 settings entries");
      S := Default_Settings (Client);
      Apply_Settings_Payload
        (S, Server, Payload (0 .. Out_Len - 1), Apply_Res);
      Assert (Is_OK (Apply_Res.Status)
              and then S.Header_Table_Size = 2_048
              and then Apply_Res.Header_Table_Size_Changed
              and then Apply_Res.Min_Header_Table_Size_Seen = 1_024
              and then Apply_Res.Initial_Window_Changed
              and then Apply_Res.Old_Initial_Window = 65_535
              and then Apply_Res.New_Initial_Window = 32_768
              and then S.Max_Concurrent_Streams = 100
              and then S.Max_Frame_Size_Val = 32_768
              and then S.Max_Header_List_Size = 8_192,
              "Ordered settings payload applied");

      --  Settings ACK sync queue FIFO + unexpected ACK check
      Acknowledge_Oldest (Queue, Acked, Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "Unexpected SETTINGS ACK rejected");
      Enqueue_Pending (Queue, S, OK);
      Assert (OK and then Pending_Count (Queue) = 1, "Enqueued snapshot 1");
      Enqueue_Pending (Queue, Default_Settings (Client), OK);
      Assert (OK and then Pending_Count (Queue) = 2, "Enqueued snapshot 2");
      Acknowledge_Oldest (Queue, Acked, Stat);
      Assert (Is_OK (Stat) and then Acked = S
              and then Pending_Count (Queue) = 1,
              "FIFO oldest snapshot acknowledged");
   end Test_Settings;

   procedure Test_Flow_Control is
      Conn_Win : Connection_Window :=
        Connection_Window (Default_Initial_Window_Size);
      Strm_Win : Stream_Window :=
        Stream_Window (Default_Initial_Window_Size);
      Stat     : Protocol_Status;
   begin
      --  Consume 60 KB (RFC 9113 Section 6.9.2 example)
      Consume_Send_Windows (Conn_Win, Strm_Win, 61_440, Stat);
      Assert (Is_OK (Stat) and then Conn_Win = 4_095
              and then Strm_Win = 4_095,
              "Consumed 60 KB from both windows");

      --  Reduce initial window size from 65535 to 16384 -> negative window
      Adjust_Stream_Window_On_Settings (Strm_Win, 65_535, 16_384, Stat);
      Assert (Is_OK (Stat) and then Strm_Win = -45_056,
              "Stream window became negative (-45056)");
      Assert (not Can_Send_Data (Conn_Win, Strm_Win, 1),
              "Cannot send 1 byte with negative stream window");
      Assert (Can_Send_Data (Conn_Win, Strm_Win, 0),
              "Zero-length DATA allowed with negative stream window");

      --  Replenish stream window past 0
      Apply_Stream_Window_Update (1, Strm_Win, 50_000, Stat);
      Assert (Is_OK (Stat) and then Strm_Win = 4_944,
              "WINDOW_UPDATE restored positive stream window");

      --  Overflow checks (Section 6.9.1 & 6.9.2)
      Apply_Connection_Window_Update (Conn_Win, Max_Window_Size, Stat);
      Assert (Stat = Make_Connection_Error (Err_Flow_Control_Error),
              "Connection window overflow -> conn FLOW_CONTROL_ERROR");
      Apply_Stream_Window_Update (3, Strm_Win, Max_Window_Size, Stat);
      Assert (Stat = Make_Stream_Error (3, Err_Flow_Control_Error),
              "Stream window overflow -> stream FLOW_CONTROL_ERROR");

      Strm_Win := Max_Window_Size - 10;
      Adjust_Stream_Window_On_Settings (Strm_Win, 16_384, 65_535, Stat);
      Assert (Stat = Make_Connection_Error (Err_Flow_Control_Error),
              "SETTINGS_INITIAL_WINDOW_SIZE overflow -> conn FLOW_CONTROL");

      --  Receive-side stream vs connection errors
      Conn_Win := 100;
      Consume_Recv_Connection_Window (Conn_Win, 101, Stat);
      Assert (Stat = Make_Connection_Error (Err_Flow_Control_Error),
              "Recv connection window exceeded -> conn FLOW_CONTROL_ERROR");
      Strm_Win := 100;
      Consume_Recv_Stream_Window (5, Strm_Win, 101, Stat);
      Assert (Stat = Make_Stream_Error (5, Err_Flow_Control_Error),
              "Recv stream window exceeded -> stream FLOW_CONTROL_ERROR");
   end Test_Flow_Control;

   procedure Test_Streams is
      T    : Stream_Table := Init_Table (Server);
      Next : Stream_State;
      Stat : Protocol_Status;
      Slot : Stream_Slot_Index;
   begin
      --  Figure 2 transitions on server receiving client stream
      Transition_On_Recv
        (Idle, Frame_Headers, False, 1, Server, False, Next, Stat);
      Assert (Is_OK (Stat) and then Next = Open,
              "Server recv HEADERS on idle odd stream -> Open");
      Transition_On_Recv
        (Idle, Frame_Headers, False, 2, Client, False, Next, Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "Client recv HEADERS on idle even stream -> PROTOCOL_ERROR");
      Transition_On_Recv
        (Idle, Frame_RST_Stream, False, 1, Server, False, Next, Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "Recv RST_STREAM on idle -> PROTOCOL_ERROR");
      Transition_On_Recv
        (Idle, Frame_Priority, False, 1, Server, False, Next, Stat);
      Assert (Is_OK (Stat) and then Next = Idle,
              "PRIORITY allowed on idle stream without transition");

      Transition_On_Recv
        (Half_Closed_Remote, Frame_Data, False, 1, Server, False, Next, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Stream_Closed),
              "Recv DATA on half-closed(remote) -> stream STREAM_CLOSED");

      Transition_On_Recv
        (Closed, Frame_Data, False, 1, Server, False, Next, Stat);
      Assert (Stat = Make_Connection_Error (Err_Stream_Closed),
              "Recv DATA on closed -> connection STREAM_CLOSED");
      Transition_On_Recv
        (Closed, Frame_Data, False, 1, Server, True, Next, Stat);
      Assert (Is_OK (Stat) and then Next = Closed,
              "Recv DATA after local RST_STREAM minimally discarded");

      --  Push promise target state transitions
      Transition_On_Push_Promise_Target (Idle, False, Next, Stat);
      Assert (Is_OK (Stat) and then Next = Reserved_Remote,
              "Recv PUSH_PROMISE reserves remote stream");
      Transition_On_Push_Promise_Target (Open, False, Next, Stat);
      Assert (Stat = Make_Connection_Error (Err_Protocol_Error),
              "PUSH_PROMISE targeting non-idle stream -> PROTOCOL_ERROR");

      --  Stream table: implicit close of skipped IDs + concurrency limit
      Open_New_Stream
        (T, 5, Open, 65_535, 65_535, True, 1, Slot, Stat);
      Assert (Is_OK (Stat) and then T.Active_Peer_Count = 1,
              "Opened stream 5 on server");
      Assert (Lookup_State (T, 1) = Closed
              and then Lookup_State (T, 3) = Closed,
              "Skipped lower client streams 1 and 3 implicitly closed");
      Assert (Lookup_State (T, 7) = Idle,
              "Higher stream 7 remains idle");

      Open_New_Stream
        (T, 7, Open, 65_535, 65_535, True, 1, Slot, Stat);
      Assert (Stat = Make_Stream_Error (7, Err_Refused_Stream),
              "Exceeding MAX_CONCURRENT_STREAMS -> REFUSED_STREAM");
      Assert (Lookup_State (T, 7) = Closed,
              "Refused stream 7 marked closed");

      --  Reserved streams do not count toward concurrency limit (Sec 5.1.2)
      Open_New_Stream
        (T, 2, Reserved_Local, 65_535, 65_535, True, 1, Slot, Stat);
      Assert (Is_OK (Stat) and then T.Active_Local_Count = 0,
              "Reserved_Local does not count as active");

      --  Adjust all active send windows on SETTINGS_INITIAL_WINDOW_SIZE
      Adjust_All_Send_Windows (T, 65_535, 16_384, Stat);
      Assert (Is_OK (Stat), "Adjusted all active send windows");
      Set_Stream_State (T, 1, Closed, Closed_By_Local_RST => True);
      Assert (T.Active_Peer_Count = 0,
              "Closing stream decrements Active_Peer_Count");
   end Test_Streams;

   procedure Test_HPACK is
      Buf      : Octet_Array (0 .. 511) := [others => 0];
      Pos      : Natural;
      Int_Val  : UInt32;
      OK       : Boolean;
      Stat     : Protocol_Status;
      Enc_Ctx  : HPACK_Context := Init_Context;
      Dec_Ctx  : HPACK_Context := Init_Context;
      Req_List : Field_List := Empty_Field_List;
      Out_List : Field_List;
      Out_Len  : Natural;

      function Field_Equals
        (F    : Field_Line;
         Name : String;
         Val  : String) return Boolean;

      function Field_Equals
        (F    : Field_Line;
         Name : String;
         Val  : String) return Boolean
      is
         Target : constant Field_Line := Make_Field_From_String (Name, Val);
      begin
         if F.Name_Len /= Target.Name_Len
           or else F.Value_Len /= Target.Value_Len
         then
            return False;
         end if;
         for I in 1 .. F.Name_Len loop
            if F.Name (I) /= Target.Name (I) then
               return False;
            end if;
         end loop;
         for I in 1 .. F.Value_Len loop
            if F.Value (I) /= Target.Value (I) then
               return False;
            end if;
         end loop;
         return True;
      end Field_Equals;
   begin
      --  RFC 7541 Appendix C.1 integer vectors: 10 (5-bit), 1337 (5-bit)
      Pos := 0;
      Encode_Integer (10, 5, 16#60#, Buf, Pos, OK);
      Assert (OK and then Pos = 1 and then Buf (0) = 16#6A#,
              "HPACK integer C.1.1 (10 in 5-bit prefix)");
      Pos := 0;
      Decode_Integer (Buf (0 .. 0), Pos, 5, Int_Val, Stat);
      Assert (Is_OK (Stat) and then Int_Val = 10 and then Pos = 1,
              "HPACK decode C.1.1");

      Pos := 0;
      Encode_Integer (1_337, 5, 16#00#, Buf, Pos, OK);
      Assert (OK and then Pos = 3 and then Buf (0) = 16#1F#
              and then Buf (1) = 16#9A# and then Buf (2) = 16#0A#,
              "HPACK integer C.1.2 (1337 in 5-bit prefix)");
      Pos := 0;
      Decode_Integer (Buf (0 .. 2), Pos, 5, Int_Val, Stat);
      Assert (Is_OK (Stat) and then Int_Val = 1_337 and then Pos = 3,
              "HPACK decode C.1.2");

      --  RFC 7541 Appendix C.4.1 Huffman example ("www.example.com")
      declare
         Www_Huff : constant Octet_Array (0 .. 11) :=
           [16#F1#, 16#E3#, 16#C2#, 16#E5#, 16#F2#, 16#3A#,
            16#6B#, 16#A0#, 16#AB#, 16#90#, 16#F4#, 16#FF#];
         Plain    : Octet_Array (0 .. 31) := [others => 0];
         Reenc    : Octet_Array (0 .. 31) := [others => 0];
         Bad_Pad  : constant Octet_Array (0 .. 0) := [16#00#];
         EOS_Pad  : constant Octet_Array (0 .. 3) :=
           [16#FF#, 16#FF#, 16#FF#, 16#FF#];
      begin
         Huffman_Decode (Www_Huff, Plain, Out_Len, Stat);
         Assert (Is_OK (Stat) and then Out_Len = 15,
                 "Huffman decoded www.example.com (15 octets)");
         Huffman_Encode (Plain (0 .. Out_Len - 1), Reenc, Out_Len, OK);
         Assert (OK and then Out_Len = 12
                 and then Reenc (0 .. 11) = Www_Huff,
                 "Huffman re-encoded matches RFC 7541 C.4.1");

         --  Non-1 padding and EOS symbol rejection (Section 5.2)
         Huffman_Decode (Bad_Pad, Plain, Out_Len, Stat);
         Assert (Stat = Make_Connection_Error (Err_Compression_Error),
                 "Huffman non-1 padding rejected");
         Huffman_Decode (EOS_Pad, Plain, Out_Len, Stat);
         Assert (Stat = Make_Connection_Error (Err_Compression_Error),
                 "Huffman EOS / >7-bit padding rejected");
      end;

      --  RFC 7541 Appendix C.4.1 full request decode
      declare
         C41 : constant Octet_Array (0 .. 16) :=
           [16#82#, 16#86#, 16#84#, 16#41#, 16#8C#, 16#F1#, 16#E3#,
            16#C2#, 16#E5#, 16#F2#, 16#3A#, 16#6B#, 16#A0#, 16#AB#,
            16#90#, 16#F4#, 16#FF#];
      begin
         Decode_Field_Block (Dec_Ctx, C41, Out_List, Stat);
         Assert (Is_OK (Stat) and then Out_List.Count = 4
                 and then Field_List_Valid (Out_List)
                 and then Field_Equals
                            (Get_Field_Line (Out_List, 1), ":method", "GET")
                 and then Field_Equals
                            (Get_Field_Line (Out_List, 4), ":authority",
                             "www.example.com")
                 and then Dec_Ctx.Count = 1
                 and then Dec_Ctx.Current_Size = 57,
                 "HPACK decoded C.4.1 + inserted dynamic entry (57 bytes)");
      end;

      --  Compact arena footprints & overflow guard
      Assert (Field_List'Size / 8 <= 20_480,
              "Compact Field_List fits in <= 20 KB (was ~278 KB)");
      Assert (HPACK_Context'Size / 8 <= 12_288,
              "Compact HPACK_Context fits in <= 12 KB (was ~558 KB)");
      Assert (Connection'Size / 8 <= 96_000,
              "Compact HTTP2.Connection fits in <= 96 KB (was ~1.17 MB)");

      --  HPACK dynamic table circular arena wrap-around & eviction test
      declare
         Wrap_Ctx : HPACK_Context := Init_Context;
         Hit_Item : Field_Line;
         Val_Str  : String (1 .. 500) := [others => 'z'];
      begin
         for K in 1 .. 30 loop
            Val_Str (1) := Character'Val (Character'Pos ('a') + (K mod 26));
            Insert_Dynamic
              (Wrap_Ctx, Make_Field_From_String ("x-wrap-hdr", Val_Str));
         end loop;
         --  30 * 510 = 15,300 raw bytes inserted (nearly 2x 8 KB ring wrap)
         Lookup_Indexed (Wrap_Ctx, UInt32 (Static_Table_Size + 1),
                         Hit_Item, Stat);
         Val_Str (1) := Character'Val (Character'Pos ('a') + (30 mod 26));
         Assert (Is_OK (Stat)
                 and then Field_Equals (Hit_Item, "x-wrap-hdr", Val_Str),
                 "HPACK dynamic ring buffer wrap-around preserves latest");
      end;
      declare
         Arena_FL  : Field_List := Empty_Field_List;
         Big_Val   : constant Octet_Array (1 .. Max_Field_Value_Len) :=
           [others => 16#61#];
         Name_Octs : constant Octet_Array (1 .. 6) :=
           [16#78#, 16#2D#, 16#62#, 16#69#, 16#67#, 16#31#];
         Add_OK    : Boolean;
      begin
         for K in 1 .. 3 loop
            Try_Append_Field (Arena_FL, Name_Octs, Big_Val, Add_OK);
            Assert (Add_OK, "Arena accepts 4KB field " & K'Image);
         end loop;
         --  3 * 4102 = 12306 used; 4102 left -> 4th fits (16408 > 16384 -> no)
         Try_Append_Field (Arena_FL, Name_Octs, Big_Val, Add_OK);
         Assert (not Add_OK and then Arena_FL.Count = 3
                 and then Field_List_Valid (Arena_FL),
                 "Arena rejects field exceeding 16 KB arena budget");
      end;

      --  Round-trip encode -> decode with dynamic table reuse
      Req_List := Empty_Field_List;
      Append_Field_String (Req_List, ":method", "GET");
      Append_Field_String (Req_List, ":scheme", "https");
      Append_Field_String (Req_List, ":path", "/hello");
      Append_Field_String (Req_List, ":authority", "spark.example.com");
      Append_Field_String (Req_List, "x-custom", "verified-value");

      Dec_Ctx := Init_Context;
      Encode_Field_Block (Enc_Ctx, Req_List, True, Buf, Out_Len, OK);
      Assert (OK and then Out_Len > 0, "HPACK encoded request");
      Decode_Field_Block (Dec_Ctx, Buf (0 .. Out_Len - 1), Out_List, Stat);
      Assert (Is_OK (Stat) and then Out_List.Count = 5
              and then Field_Equals
                         (Get_Field_Line (Out_List, 3), ":path", "/hello")
              and then Field_Equals
                         (Get_Field_Line (Out_List, 5), "x-custom",
                          "verified-value"),
              "HPACK encode->decode round-trip");

      --  RFC 9113 Section 4.3.1: mandatory Dynamic Table Size Update
      Notify_Settings_Table_Size_Change (Dec_Ctx, 256, 256, False);
      Decode_Field_Block (Dec_Ctx, [16#82#], Out_List, Stat);
      Assert (Stat = Make_Connection_Error (Err_Compression_Error),
              "Sec 4.3.1: missing table size update -> COMPRESSION_ERROR");

      Notify_Settings_Table_Size_Change (Enc_Ctx, 256, 256, True);
      Encode_Field_Block (Enc_Ctx, Req_List, True, Buf, Out_Len, OK);
      Assert (OK, "Encoder emitted Section 4.3.1 table size update");
      Decode_Field_Block (Dec_Ctx, Buf (0 .. Out_Len - 1), Out_List, Stat);
      Assert (Is_OK (Stat) and then Out_List.Count = 5
              and then Dec_Ctx.Max_Size = 256,
              "Decoder accepted Section 4.3.1 table size update");
   end Test_HPACK;

   procedure Test_Fields is
      FL       : Field_List := Empty_Field_List;
      Req_Info : Validated_Request_Info;
      Rsp_Info : Validated_Response_Info;
      Stat     : Protocol_Status;
      Cookies  : Octet_Array (0 .. 63) := [others => 0];
      Out_Len  : Natural;
      OK       : Boolean;
   begin
      --  Valid GET request (Section 8.8.1)
      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "host", "Example.ORG");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Is_OK (Stat) and then not Req_Info.Is_Connect,
              "Valid GET with case-insensitive matching Host");

      --  Host vs :authority mismatch rejected
      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "host", "other.org");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "Host differing from :authority rejected");

      --  Uppercase header name & connection-specific headers rejected
      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "X-Bad", "1");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "Uppercase field name rejected");

      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "connection", "keep-alive");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "Connection header rejected");

      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "te", "gzip");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "TE other than trailers rejected");

      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, ":authority", "example.org");
      Append_Field_String (FL, ":path", "/resource");
      Append_Field_String (FL, "te", "trailers");
      Validate_Request_Headers (FL, False, 1, Req_Info, Stat);
      Assert (Is_OK (Stat), "TE: trailers allowed");

      --  Pseudo-header after regular field rejected
      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "GET");
      Append_Field_String (FL, ":scheme", "https");
      Append_Field_String (FL, "accept", "*/*");
      Append_Field_String (FL, ":path", "/");
      Append_Field_String (FL, ":authority", "example.org");
      Validate_Request_Headers (FL, False, 3, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (3, Err_Protocol_Error),
              "Pseudo-header after regular header rejected");

      --  CONNECT method rules (Section 8.5)
      FL := Empty_Field_List;
      Append_Field_String (FL, ":method", "CONNECT");
      Append_Field_String (FL, ":authority", "proxy:443");
      Validate_Request_Headers (FL, False, 5, Req_Info, Stat);
      Assert (Is_OK (Stat) and then Req_Info.Is_Connect,
              "Valid CONNECT request accepted");
      Validate_Request_Headers (FL, True, 5, Req_Info, Stat);
      Assert (Stat = Make_Stream_Error (5, Err_Protocol_Error),
              "PUSH_PROMISE with CONNECT rejected");

      --  Response validation: 100, 101, 204, 200
      FL := Empty_Field_List;
      Append_Field_String (FL, ":status", "100");
      Validate_Response_Headers (FL, False, 1, Rsp_Info, Stat);
      Assert (Is_OK (Stat) and then Rsp_Info.Is_Informational,
              "100 Continue without END_STREAM accepted");
      Validate_Response_Headers (FL, True, 1, Rsp_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "100 Continue with END_STREAM rejected");

      FL := Empty_Field_List;
      Append_Field_String (FL, ":status", "101");
      Validate_Response_Headers (FL, False, 1, Rsp_Info, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "101 Switching Protocols rejected");

      FL := Empty_Field_List;
      Append_Field_String (FL, ":status", "204");
      Validate_Response_Headers (FL, True, 1, Rsp_Info, Stat);
      Assert (Is_OK (Stat) and then Rsp_Info.No_Content_Status,
              "204 sets No_Content_Status");

      --  Trailers validation (Section 8.1)
      FL := Empty_Field_List;
      Append_Field_String (FL, "foo", "bar");
      Validate_Trailers (FL, True, 1, Stat);
      Assert (Is_OK (Stat), "Valid trailer with END_STREAM accepted");
      Validate_Trailers (FL, False, 1, Stat);
      Assert (Stat = Make_Stream_Error (1, Err_Protocol_Error),
              "Trailer without END_STREAM rejected");

      --  Cookie recombination (Section 8.2.3)
      FL := Empty_Field_List;
      Append_Field_String (FL, "cookie", "a=b");
      Append_Field_String (FL, "cookie", "c=d");
      Append_Field_String (FL, "cookie", "e=f");
      Combine_Cookie_Headers (FL, Cookies, Out_Len, OK);
      Assert (OK and then Out_Len = 13
              and then Octets_Equal_String
                         (Cookies (0 .. Out_Len - 1), "a=b; c=d; e=f"),
              "Cookie fields recombined with '; '");
   end Test_Fields;

   procedure Test_TLS is
      Info : TLS_Handshake_Info;
   begin
      Assert (Is_OK (Validate_TLS_Handshake (Info)),
              "Valid TLS 1.3 + h2 handshake");

      Info :=
        (Version                   => TLS_1_2,
         ALPN                      => HTTP2.TLS.ALPN_H2,
         Cipher_Suite              => TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
         Compression_Enabled       => False,
         Renegotiation_After_Start => False,
         Post_Handshake_Cert_Req   => False,
         Role                      => Client,
         Key_Exchange              => KEX_ECDHE,
         Key_Exchange_Bits         => 256);
      Assert (Is_OK (Validate_TLS_Handshake (Info)),
              "Valid TLS 1.2 mandatory cipher 0xC02F accepted");

      Info.Cipher_Suite := 16#002F#;  --  TLS_RSA_WITH_AES_128_CBC_SHA
      Assert (Validate_TLS_Handshake (Info)
              = Make_Connection_Error (Err_Inadequate_Security),
              "Prohibited Appendix A TLS 1.2 CBC cipher rejected");

      Info.Cipher_Suite := TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256;
      Info.Compression_Enabled := True;
      Assert (Validate_TLS_Handshake (Info)
              = Make_Connection_Error (Err_Inadequate_Security),
              "TLS 1.2 compression rejected");

      Info.Compression_Enabled := False;
      Info.Renegotiation_After_Start := True;
      Assert (Validate_TLS_Handshake (Info)
              = Make_Connection_Error (Err_Protocol_Error),
              "TLS 1.2 renegotiation rejected with PROTOCOL_ERROR");

      Info.Version := TLS_1_3;
      Info.Post_Handshake_Cert_Req := True;
      Assert (Validate_TLS_Handshake (Info)
              = Make_Connection_Error (Err_Protocol_Error),
              "TLS 1.3 post-handshake CertificateRequest rejected");

      Info.Post_Handshake_Cert_Req := False;
      Info.ALPN := ALPN_H2C;
      Assert (Validate_TLS_Handshake (Info)
              = Make_Connection_Error (Err_Protocol_Error),
              "ALPN h2c over TLS rejected with PROTOCOL_ERROR");
   end Test_TLS;

   procedure Test_Connection_End_To_End is
      Cli       : Connection;
      Srv       : Connection;
      Wire      : Octet_Array (0 .. Max_Outbound_Buffer_Size - 1);
      Wire_Len  : Natural;
      Consumed  : Natural;
      Stat      : Protocol_Status;
      Evt       : Inbound_Event;
      Last_Evt  : Inbound_Event;
      Req       : Field_List := Empty_Field_List;
      Rsp       : Field_List := Empty_Field_List;
      Push_Req  : Field_List := Empty_Field_List;
      Body_Data : constant Octet_Array (0 .. 4) :=
        [16#48#, 16#65#, 16#6C#, 16#6C#, 16#6F#];

      procedure Pump_All
        (From_Conn : in out Connection;
         To_Conn   : in out Connection;
         Skip      : Natural := 0;
         Saw_Kind  : out Event_Kind);

      procedure Pump_All
        (From_Conn : in out Connection;
         To_Conn   : in out Connection;
         Skip      : Natural := 0;
         Saw_Kind  : out Event_Kind)
      is
         Pos : Natural := Skip;
         Hdr : Frame_Header;
         Len : Natural;
      begin
         Saw_Kind := Event_None;
         Drain_Outbound (From_Conn, Wire, Wire_Len);
         while Pos + Frame_Header_Size <= Wire_Len loop
            Hdr := Decode_Header (Wire (Pos .. Pos + Frame_Header_Size - 1));
            Pos := Pos + Frame_Header_Size;
            Len := Natural (Hdr.Length);
            Process_Frame
              (To_Conn, Hdr, Wire (Pos .. Pos + Len - 1), Last_Evt);
            Pos := Pos + Len;
            if Last_Evt.Kind /= Event_None then
               Saw_Kind := Last_Evt.Kind;
            end if;
         end loop;
         Assert (Pos = Wire_Len, "All outbound wire bytes framed cleanly");
      end Pump_All;

      Saw : Event_Kind;
   begin
      Initialize (Cli, Client);
      Initialize (Srv, Server);

      --  1. Handshake: Client sends 24-byte preface + SETTINGS
      Drain_Outbound (Cli, Wire, Wire_Len);
      Consume_Client_Preface (Srv, Wire (0 .. Wire_Len - 1), Consumed, Stat);
      Assert (Is_OK (Stat) and then Consumed = Client_Preface_Length,
              "Server consumed 24-octet client connection preface");

      declare
         Pos : Natural := Consumed;
         Hdr : Frame_Header;
         Len : Natural;
      begin
         while Pos + Frame_Header_Size <= Wire_Len loop
            Hdr := Decode_Header (Wire (Pos .. Pos + Frame_Header_Size - 1));
            Pos := Pos + Frame_Header_Size;
            Len := Natural (Hdr.Length);
            Process_Frame (Srv, Hdr, Wire (Pos .. Pos + Len - 1), Evt);
            Pos := Pos + Len;
         end loop;
         Assert (Srv.State = Open,
                 "Server reached Open after client SETTINGS");
      end;

      Pump_All (Srv, Cli, 0, Saw);
      Assert (Cli.State = Open, "Client reached Open after server SETTINGS");
      Pump_All (Cli, Srv, 0, Saw);
      Assert (Saw = Event_Settings_Ack, "Server received client SETTINGS ACK");

      --  2. GET request + 100 Continue + 200 OK with Content-Length + DATA
      Req := Empty_Field_List;
      Append_Field_String (Req, ":method", "GET");
      Append_Field_String (Req, ":scheme", "https");
      Append_Field_String (Req, ":authority", "example.org");
      Append_Field_String (Req, ":path", "/hello");
      Queue_Request_Headers (Cli, 1, Req, True, True, Stat);
      Assert (Is_OK (Stat), "Client queued GET on stream 1");
      Pump_All (Cli, Srv, 0, Saw);
      Assert (Saw = Event_Headers_Received and then Last_Evt.Stream = 1
              and then Last_Evt.End_Stream,
              "Server decoded GET on stream 1");

      --  Interim 100 Continue
      Rsp := Empty_Field_List;
      Append_Field_String (Rsp, ":status", "100");
      Queue_Response_Headers (Srv, 1, Rsp, False, True, Stat);
      Assert (Is_OK (Stat), "Server queued 100 Continue");
      Pump_All (Srv, Cli, 0, Saw);
      Assert (Saw = Event_Headers_Received and then not Last_Evt.End_Stream,
              "Client received 100 Continue");

      --  Final 200 OK + DATA (5 bytes)
      Rsp := Empty_Field_List;
      Append_Field_String (Rsp, ":status", "200");
      Append_Field_String (Rsp, "content-length", "5");
      Queue_Response_Headers (Srv, 1, Rsp, False, True, Stat);
      Assert (Is_OK (Stat), "Server queued 200 OK");
      Queue_Data (Srv, 1, Body_Data, True, Stat);
      Assert (Is_OK (Stat), "Server queued 5-byte DATA with END_STREAM");
      Pump_All (Srv, Cli, 0, Saw);
      Assert (Saw = Event_Data_Received and then Last_Evt.End_Stream
              and then Last_Evt.Data_Length = 5
              and then Lookup_State (Cli.Streams, 1) = Closed,
              "Client received 200 + 5-byte body and closed stream 1");

      --  3. PING -> automatic PING ACK
      Queue_Ping (Cli, [1, 2, 3, 4, 5, 6, 7, 8], False, Stat);
      Assert (Is_OK (Stat), "Client queued PING");
      Pump_All (Cli, Srv, 0, Saw);
      Assert (Saw = Event_Ping_Received, "Server received PING");
      Pump_All (Srv, Cli, 0, Saw);
      Assert (Saw = Event_Ping_Ack
              and then Last_Evt.Ping_Payload = [1, 2, 3, 4, 5, 6, 7, 8],
              "Client received matching PING ACK");

      --  4. Server Push (PUSH_PROMISE on stream 3 -> stream 2 -> response)
      Queue_Request_Headers (Cli, 3, Req, True, True, Stat);
      Assert (Is_OK (Stat), "Client opened stream 3");
      Pump_All (Cli, Srv, 0, Saw);
      Assert (Saw = Event_Headers_Received, "Server received stream 3");

      Push_Req := Empty_Field_List;
      Append_Field_String (Push_Req, ":method", "GET");
      Append_Field_String (Push_Req, ":scheme", "https");
      Append_Field_String (Push_Req, ":authority", "example.org");
      Append_Field_String (Push_Req, ":path", "/style.css");
      Queue_Push_Promise (Srv, 3, 2, Push_Req, True, Stat);
      Assert (Is_OK (Stat), "Server queued PUSH_PROMISE for stream 2");
      Pump_All (Srv, Cli, 0, Saw);
      Assert (Saw = Event_Push_Promise_Received
              and then Last_Evt.Promised_Stream = 2
              and then Lookup_State (Cli.Streams, 2) = Reserved_Remote,
              "Client reserved promised stream 2");

      --  5. Unknown extension frame cleanly ignored outside field block
      Process_Frame
        (Srv, (Length => 0, Frame_Type => 16#FE#, Flags => 0, Stream => 0),
         Body_Data (0 .. -1), Evt);
      Assert (Evt.Kind = Event_None and then Srv.State = Open,
              "Unknown extension frame ignored outside field block");

      --  6. Interleaving a frame mid-CONTINUATION triggers PROTOCOL_ERROR
      Process_Frame
        (Srv, (Length => 0, Frame_Type => Frame_Headers, Flags => 0,
               Stream => 5),
         Body_Data (0 .. -1), Evt);
      Assert (Evt.Kind = Event_None and then Srv.Expecting_Continuation,
              "Server awaiting CONTINUATION on stream 5");
      Process_Frame
        (Srv, (Length => 0, Frame_Type => 16#FE#, Flags => 0, Stream => 5),
         Body_Data (0 .. -1), Evt);
      Assert (Evt.Kind = Event_Connection_Error
              and then Evt.Error = Err_Protocol_Error
              and then Srv.State = Closed,
              "Unknown frame mid-CONTINUATION -> conn PROTOCOL_ERROR");
   end Test_Connection_End_To_End;

   procedure Test_Initialize_With_Settings is
      Custom_Srv : Connection;
      Custom_Cli : Connection;
      Wire       : Octet_Array (0 .. Max_Outbound_Buffer_Size - 1);
      Wire_Len   : Natural;
      Stat       : Protocol_Status;
      Evt        : Inbound_Event;
      Entries    : constant Setting_Entry_Array (1 .. 1) :=
        [(ID => Settings_Max_Concurrent_Streams, Value => 100)];
      Hdr        : Frame_Header;
   begin
      Initialize_With_Settings (Custom_Srv, Server, Entries, Stat);
      Assert (Is_OK (Stat) and then Custom_Srv.Out_Len = 15,
              "Initialize_With_Settings emits 9+6 byte SETTINGS frame");
      Drain_Outbound (Custom_Srv, Wire, Wire_Len);
      Hdr := Decode_Header (Wire (0 .. Frame_Header_Size - 1));
      Assert (Hdr.Frame_Type = Frame_Settings and then Hdr.Length = 6,
              "Initial frame is 6-byte SETTINGS");
      Initialize (Custom_Cli, Client);
      Process_Frame (Custom_Cli, Hdr, Wire (9 .. 14), Evt);
      Assert (Evt.Kind = Event_Settings_Received
              and then Custom_Cli.Peer_Settings.Has_Max_Concurrent_Streams
              and then Custom_Cli.Peer_Settings.Max_Concurrent_Streams = 100,
              "Client decoded server MAX_CONCURRENT_STREAMS=100");
   end Test_Initialize_With_Settings;

begin
   Test_Types;
   Test_Frames;
   Test_Settings;
   Test_Flow_Control;
   Test_Streams;
   Test_HPACK;
   Test_Fields;
   Test_TLS;
   Test_Connection_End_To_End;
   Test_Initialize_With_Settings;
   Ada.Text_IO.Put_Line ("PASS: All HTTP2 tests passed.");
end Test_HTTP2;
