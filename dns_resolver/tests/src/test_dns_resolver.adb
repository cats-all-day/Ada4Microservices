with Ada.Text_IO;
with Interfaces; use Interfaces;
with DNS_Resolver.Types;   use DNS_Resolver.Types;
with DNS_Resolver.Codec;   use DNS_Resolver.Codec;
with DNS_Resolver.Framing; use DNS_Resolver.Framing;
with DNS_Resolver.Client;  use DNS_Resolver.Client;

procedure Test_DNS_Resolver is

   Passed : Natural := 0;
   Failed : Natural := 0;

   procedure Check (Condition : Boolean; Name : String);
   procedure Append_U16
     (Buf : in out Octet_Array; Pos : in out Natural; Val : Unsigned_16);
   procedure Append_U32
     (Buf : in out Octet_Array; Pos : in out Natural; Val : Unsigned_32);
   procedure Build_Simple_Response
     (ID        : Unsigned_16;
      Flags_Hi  : Octet;
      Flags_Lo  : Octet;
      Add_A     : Boolean;
      Add_AAAA  : Boolean;
      Add_CNAME : Boolean;
      Out_Buf   : out Octet_Array;
      Out_Len   : out Natural);

   procedure Test_Hostname_Validation;
   procedure Test_Query_Encode;
   procedure Test_Response_A_AAAA_CNAME;
   procedure Test_Compression_And_Loops;
   procedure Test_Malformed_And_Truncation_Sweep;
   procedure Test_TCP_Framing;
   procedure Test_Client_UDP_And_TCP_Fallback;
   procedure Test_Client_RCODE_And_Multiplexing;
   procedure Test_Client_Timeouts_And_Retries;

   procedure Check (Condition : Boolean; Name : String) is
   begin
      if Condition then
         Passed := Passed + 1;
      else
         Failed := Failed + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Name);
      end if;
   end Check;

   procedure Append_U16
     (Buf : in out Octet_Array; Pos : in out Natural; Val : Unsigned_16)
   is
   begin
      Buf (Buf'First + Pos)     := Octet (Shift_Right (Val, 8));
      Buf (Buf'First + Pos + 1) := Octet (Val and 16#00FF#);
      Pos := Pos + 2;
   end Append_U16;

   procedure Append_U32
     (Buf : in out Octet_Array; Pos : in out Natural; Val : Unsigned_32)
   is
   begin
      Buf (Buf'First + Pos)     := Octet (Shift_Right (Val, 24) and 16#FF#);
      Buf (Buf'First + Pos + 1) := Octet (Shift_Right (Val, 16) and 16#FF#);
      Buf (Buf'First + Pos + 2) := Octet (Shift_Right (Val, 8) and 16#FF#);
      Buf (Buf'First + Pos + 3) := Octet (Val and 16#FF#);
      Pos := Pos + 4;
   end Append_U32;

   procedure Build_Simple_Response
     (ID        : Unsigned_16;
      Flags_Hi  : Octet;
      Flags_Lo  : Octet;
      Add_A     : Boolean;
      Add_AAAA  : Boolean;
      Add_CNAME : Boolean;
      Out_Buf   : out Octet_Array;
      Out_Len   : out Natural)
   is
      Pos      : Natural := 0;
      AN_Count : Unsigned_16 := 0;
   begin
      Out_Buf := [others => 0];
      if Add_CNAME then
         AN_Count := AN_Count + 1;
      end if;
      if Add_A then
         AN_Count := AN_Count + 1;
      end if;
      if Add_AAAA then
         AN_Count := AN_Count + 1;
      end if;

      --  Header (12 bytes)
      Append_U16 (Out_Buf, Pos, ID);
      Out_Buf (Out_Buf'First + Pos)     := Flags_Hi;
      Out_Buf (Out_Buf'First + Pos + 1) := Flags_Lo;
      Pos := Pos + 2;
      Append_U16 (Out_Buf, Pos, 1);        --  QDCOUNT = 1
      Append_U16 (Out_Buf, Pos, AN_Count); --  ANCOUNT
      Append_U16 (Out_Buf, Pos, 0);        --  NSCOUNT = 0
      Append_U16 (Out_Buf, Pos, 0);        --  ARCOUNT = 0

      --  Question: "a.com" at offset 12 (1,'a',3,'c','o','m',0)
      Out_Buf (Out_Buf'First + Pos) := 1;
      Out_Buf (Out_Buf'First + Pos + 1) := Character'Pos ('a');
      Out_Buf (Out_Buf'First + Pos + 2) := 3;
      Out_Buf (Out_Buf'First + Pos + 3) := Character'Pos ('c');
      Out_Buf (Out_Buf'First + Pos + 4) := Character'Pos ('o');
      Out_Buf (Out_Buf'First + Pos + 5) := Character'Pos ('m');
      Out_Buf (Out_Buf'First + Pos + 6) := 0;
      Pos := Pos + 7;
      Append_U16 (Out_Buf, Pos, Type_A);
      Append_U16 (Out_Buf, Pos, Class_IN);

      if Add_CNAME then
         --  Compressed NAME -> offset 12
         Out_Buf (Out_Buf'First + Pos)     := 16#C0#;
         Out_Buf (Out_Buf'First + Pos + 1) := 12;
         Pos := Pos + 2;
         Append_U16 (Out_Buf, Pos, Type_CNAME);
         Append_U16 (Out_Buf, Pos, Class_IN);
         Append_U32 (Out_Buf, Pos, 600);
         Append_U16 (Out_Buf, Pos, 4); --  RDLENGTH = 4: (1,'b',C0,0E)
         Out_Buf (Out_Buf'First + Pos)     := 1;
         Out_Buf (Out_Buf'First + Pos + 1) := Character'Pos ('b');
         Out_Buf (Out_Buf'First + Pos + 2) := 16#C0#;
         Out_Buf (Out_Buf'First + Pos + 3) := 14;
         Pos := Pos + 4;
      end if;

      if Add_A then
         Out_Buf (Out_Buf'First + Pos)     := 16#C0#;
         Out_Buf (Out_Buf'First + Pos + 1) := 12;
         Pos := Pos + 2;
         Append_U16 (Out_Buf, Pos, Type_A);
         Append_U16 (Out_Buf, Pos, Class_IN);
         Append_U32 (Out_Buf, Pos, 300);
         Append_U16 (Out_Buf, Pos, 4);
         Out_Buf (Out_Buf'First + Pos)     := 93;
         Out_Buf (Out_Buf'First + Pos + 1) := 184;
         Out_Buf (Out_Buf'First + Pos + 2) := 216;
         Out_Buf (Out_Buf'First + Pos + 3) := 34;
         Pos := Pos + 4;
      end if;

      if Add_AAAA then
         Out_Buf (Out_Buf'First + Pos)     := 16#C0#;
         Out_Buf (Out_Buf'First + Pos + 1) := 12;
         Pos := Pos + 2;
         Append_U16 (Out_Buf, Pos, Type_AAAA);
         Append_U16 (Out_Buf, Pos, Class_IN);
         Append_U32 (Out_Buf, Pos, 120);
         Append_U16 (Out_Buf, Pos, 16);
         --  2606:2800:0220:0001::0248:1893:25c8:1946
         Out_Buf (Out_Buf'First + Pos)      := 16#26#;
         Out_Buf (Out_Buf'First + Pos + 1)  := 16#06#;
         Out_Buf (Out_Buf'First + Pos + 2)  := 16#28#;
         Out_Buf (Out_Buf'First + Pos + 3)  := 16#00#;
         Out_Buf (Out_Buf'First + Pos + 14) := 16#19#;
         Out_Buf (Out_Buf'First + Pos + 15) := 16#46#;
         Pos := Pos + 16;
      end if;

      Out_Len := Pos;
   end Build_Simple_Response;

   procedure Test_Hostname_Validation is
      Lbl_63 : constant String (1 .. 63) := [others => 'a'];
      Lbl_64 : constant String (1 .. 64) := [others => 'a'];
      Max_Host : constant String :=
        Lbl_63 & "." & Lbl_63 & "." & Lbl_63 & "." & [1 .. 61 => 'b'];
      Too_Long : constant String := Max_Host & "x";
   begin
      Check (Is_Valid_Hostname ("example.com"), "valid simple hostname");
      Check (Is_Valid_Hostname ("example.com."), "valid trailing dot");
      Check (Is_Valid_Hostname ("a"), "valid single char hostname");
      Check (Is_Valid_Hostname (Lbl_63 & ".io"), "valid 63-char label");
      Check (Max_Host'Length = 253 and then Is_Valid_Hostname (Max_Host),
             "valid 253-char max hostname");
      Check (not Is_Valid_Hostname (""), "reject empty hostname");
      Check (not Is_Valid_Hostname ("."), "reject bare dot");
      Check (not Is_Valid_Hostname (".example.com"), "reject leading dot");
      Check (not Is_Valid_Hostname ("example..com"), "reject empty label");
      Check (not Is_Valid_Hostname ("example.com.."), "reject double dot");
      Check (not Is_Valid_Hostname (Lbl_64 & ".com"), "reject 64-char label");
      Check (not Is_Valid_Hostname (Too_Long), "reject 254-char no dot");
      Check (not Is_Valid_Hostname ("bad host.com"), "reject space in label");
   end Test_Hostname_Validation;

   procedure Test_Query_Encode is
      Buf     : Octet_Array (1 .. Max_UDP_Message_Size);
      Written : Natural;
      Stat    : Decode_Status;
      Hdr     : DNS_Header;
      H_Stat  : Decode_Status;
      Small   : Octet_Array (1 .. 10);
   begin
      Encode_Query
        (ID                => 16#ABCD#,
         Hostname          => "www.example.com",
         QType             => Query_A,
         Recursion_Desired => True,
         Buffer            => Buf,
         Written           => Written,
         Status            => Stat);
      Check (Stat = Status_OK, "encode A query OK");
      --  12 (header) + 17 (wire name) + 4 (QTYPE+QCLASS) = 33
      Check (Written = 33, "encode A query length = 33");
      Decode_Header (Buf (1 .. Written), Hdr, H_Stat);
      Check (H_Stat = Status_OK and then Hdr.ID = 16#ABCD#, "header ID");
      Check (not Hdr.Is_Response and then Hdr.Recursion_Desired, "QR=0 RD=1");
      Check (Hdr.QD_Count = 1 and then Hdr.AN_Count = 0, "QD=1 AN=0");
      Check (Buf (13) = 3 and then Buf (17) = 7 and then Buf (25) = 3
             and then Buf (29) = 0, "wire labels");
      Check (Read_U16 (Buf, 29) = Type_A and then Read_U16 (Buf, 31) = 1,
             "QTYPE=A QCLASS=IN");

      --  AAAA query with RD = False and trailing dot
      Encode_Query
        (ID                => 16#1234#,
         Hostname          => "ipv6.example.org.",
         QType             => Query_AAAA,
         Recursion_Desired => False,
         Buffer            => Buf,
         Written           => Written,
         Status            => Stat);
      Check (Stat = Status_OK, "encode AAAA query OK");
      Decode_Header (Buf (1 .. Written), Hdr, H_Stat);
      Check (H_Stat = Status_OK and then not Hdr.Recursion_Desired, "RD=0");
      Check (Read_U16 (Buf, Written - 4) = Type_AAAA, "QTYPE=AAAA");

      --  Buffer too small
      Encode_Query
        (ID                => 1,
         Hostname          => "example.com",
         QType             => Query_A,
         Recursion_Desired => True,
         Buffer            => Small,
         Written           => Written,
         Status            => Stat);
      Check (Stat = Status_Buffer_Too_Small and then Written = 0,
             "small buffer rejected");
   end Test_Query_Encode;

   procedure Test_Response_A_AAAA_CNAME is
      Pkt  : Octet_Array (1 .. Max_UDP_Message_Size);
      Len  : Natural;
      Resp : Decoded_Response;
      Stat : Decode_Status;
   begin
      Build_Simple_Response
        (ID        => 16#4242#,
         Flags_Hi  => 16#81#, --  QR=1, RD=1
         Flags_Lo  => 16#80#, --  RA=1, RCODE=0
         Add_A     => True,
         Add_AAAA  => True,
         Add_CNAME => True,
         Out_Buf   => Pkt,
         Out_Len   => Len);

      Decode_Response
        (Packet      => Pkt (1 .. Len),
         Expected_ID => 16#4242#,
         Check_ID    => True,
         Response    => Resp,
         Status      => Stat);
      Check (Stat = Status_OK, "decode mixed CNAME+A+AAAA OK");
      Check (Resp.Header.ID = 16#4242# and then Resp.Header.Is_Response,
             "response header fields");
      Check (not Resp.Header.Truncated and then Resp.Header.RCode = 0,
             "TC=0 RCODE=0");
      Check (Resp.Answer_Count = 2, "2 address answers extracted");
      Check (Resp.Answers (1).Kind = Addr_IPv4
             and then Resp.Answers (1).TTL = 300
             and then Resp.Answers (1).IPv4 = [93, 184, 216, 34],
             "IPv4 record exact match");
      Check (Resp.Answers (2).Kind = Addr_IPv6
             and then Resp.Answers (2).TTL = 120
             and then Resp.Answers (2).IPv6 (1) = 16#26#
             and then Resp.Answers (2).IPv6 (16) = 16#46#,
             "IPv6 record exact match");
      Check (Resp.Has_Min_TTL and then Resp.Min_TTL = 120,
             "Min_TTL = 120");
   end Test_Response_A_AAAA_CNAME;

   procedure Test_Compression_And_Loops is
      Pkt      : Octet_Array (1 .. 128) := [others => 0];
      Next_Off : Natural;
      Stat     : Decode_Status;
      Off      : Natural;
   begin
      --  Valid 3-hop chain: offset 30 -> 20 -> 10 -> (3,'c','o','m',0)
      Pkt (11) := 3;
      Pkt (12) := Character'Pos ('c');
      Pkt (13) := Character'Pos ('o');
      Pkt (14) := Character'Pos ('m');
      Pkt (15) := 0;

      Pkt (21) := 1;
      Pkt (22) := Character'Pos ('b');
      Pkt (23) := 16#C0#;
      Pkt (24) := 10;

      Pkt (31) := 1;
      Pkt (32) := Character'Pos ('a');
      Pkt (33) := 16#C0#;
      Pkt (34) := 20;

      Skip_Name (Pkt (1 .. 40), 30, Next_Off, Stat);
      Check (Stat = Status_OK and then Next_Off = 34,
             "3-hop compression chain OK");

      --  Direct self-loop at offset 10 -> 10
      Pkt := [others => 0];
      Pkt (11) := 16#C0#;
      Pkt (12) := 10;
      Skip_Name (Pkt (1 .. 20), 10, Next_Off, Stat);
      Check (Stat = Status_Compression_Loop, "self-loop rejected");

      --  Mutual 2-node loop: 10 -> 14, 14 -> 10
      Pkt := [others => 0];
      Pkt (11) := 16#C0#;
      Pkt (12) := 14;
      Pkt (15) := 16#C0#;
      Pkt (16) := 10;
      Skip_Name (Pkt (1 .. 20), 10, Next_Off, Stat);
      Check (Stat = Status_Compression_Loop, "mutual 2-node loop rejected");

      --  Excessive pointer chain (> Max_Compression_Hops = 16)
      Pkt := [others => 0];
      Pkt (1) := 0; --  root at offset 0
      for H in 1 .. Max_Compression_Hops + 2 loop
         Off := H * 2;
         Pkt (1 + Off)     := 16#C0#;
         Pkt (1 + Off + 1) := Octet ((H - 1) * 2);
      end loop;
      Skip_Name
        (Pkt (1 .. 80), (Max_Compression_Hops + 2) * 2, Next_Off, Stat);
      Check (Stat = Status_Compression_Loop, "excessive hop chain rejected");

      --  Out-of-bounds compression pointer
      Pkt := [others => 0];
      Pkt (11) := 16#C0#;
      Pkt (12) := 99;
      Skip_Name (Pkt (1 .. 20), 10, Next_Off, Stat);
      Check (Stat = Status_Compression_Loop, "OOB pointer rejected");

      --  Reserved label tag bits (01 and 10)
      Pkt := [others => 0];
      Pkt (11) := 16#40#;
      Skip_Name (Pkt (1 .. 20), 10, Next_Off, Stat);
      Check (Stat = Status_Invalid_Label, "tag 01 rejected");

      Pkt (11) := 16#80#;
      Skip_Name (Pkt (1 .. 20), 10, Next_Off, Stat);
      Check (Stat = Status_Invalid_Label, "tag 10 rejected");
   end Test_Compression_And_Loops;

   procedure Test_Malformed_And_Truncation_Sweep is
      Pkt      : Octet_Array (1 .. Max_UDP_Message_Size);
      Len      : Natural;
      Resp     : Decoded_Response;
      Stat     : Decode_Status;
      All_Fail : Boolean := True;
   begin
      Build_Simple_Response
        (ID        => 16#7777#,
         Flags_Hi  => 16#81#,
         Flags_Lo  => 16#80#,
         Add_A     => True,
         Add_AAAA  => True,
         Add_CNAME => False,
         Out_Buf   => Pkt,
         Out_Len   => Len);

      --  Every truncated prefix 1 .. Len - 1 must fail cleanly
      for Cut in 1 .. Len - 1 loop
         Decode_Response (Pkt (1 .. Cut), 16#7777#, True, Resp, Stat);
         if Stat = Status_OK then
            All_Fail := False;
         end if;
      end loop;
      Check (All_Fail, "truncation sweep 1..Len-1 all rejected");

      --  QR = 0 rejected as not a response
      Pkt (3) := 16#01#;
      Decode_Response (Pkt (1 .. Len), 16#7777#, True, Resp, Stat);
      Check (Stat = Status_Not_Response, "QR=0 rejected");
      Pkt (3) := 16#81#;

      --  ID mismatch rejected
      Decode_Response (Pkt (1 .. Len), 16#8888#, True, Resp, Stat);
      Check (Stat = Status_ID_Mismatch, "ID mismatch rejected");

      --  Invalid RDLENGTH for A record (3 instead of 4)
      Build_Simple_Response
        (ID        => 16#5555#,
         Flags_Hi  => 16#81#,
         Flags_Lo  => 16#80#,
         Add_A     => True,
         Add_AAAA  => False,
         Add_CNAME => False,
         Out_Buf   => Pkt,
         Out_Len   => Len);
      --  A RR RDLENGTH is at Len - 6 .. Len - 5
      Pkt (Len - 4) := 3;
      Decode_Response (Pkt (1 .. Len - 1), 16#5555#, True, Resp, Stat);
      Check (Stat = Status_Invalid_RData, "A record RDLENGTH=3 rejected");
   end Test_Malformed_And_Truncation_Sweep;

   procedure Test_TCP_Framing is
      Query_Buf : Octet_Array (1 .. Max_UDP_Message_Size);
      Query_Len : Natural;
      Frame_Buf : Octet_Array (1 .. Max_TCP_Frame_Size);
      Frame_Len : Natural;
      Stat      : Decode_Status;
      Dec       : TCP_Frame_Decoder;
      Consumed  : Natural;
      F_Stat    : Frame_Status;
      Out_Msg   : Octet_Array (1 .. Max_TCP_Message_Size);
      Out_Len   : Natural;
      Extra     : Octet_Array (1 .. Max_TCP_Frame_Size) := [others => 16#EE#];
      Bad_Hdr   : Octet_Array (1 .. 2);
   begin
      Encode_Query
        (16#2222#, "tcp.example.com", Query_A, True,
         Query_Buf, Query_Len, Stat);
      Check (Stat = Status_OK, "encode query for TCP framing");

      Encode_TCP_Frame
        (Query_Buf (1 .. Query_Len), Frame_Buf, Frame_Len, Stat);
      Check (Stat = Status_OK and then Frame_Len = Query_Len + 2,
             "TCP frame length = msg + 2");
      Check (Natural (Read_U16 (Frame_Buf, 0)) = Query_Len,
             "TCP 2-byte big-endian prefix matches");

      --  Byte-by-byte streaming decode
      Reset (Dec);
      for I in 1 .. Frame_Len loop
         Feed (Dec, Frame_Buf (I .. I), Consumed, F_Stat);
         Check (Consumed = 1, "byte-by-byte consumed 1");
         if I < Frame_Len then
            Check (F_Stat = Frame_Incomplete, "incomplete before last byte");
         else
            Check (F_Stat = Frame_Complete, "complete on last byte");
         end if;
      end loop;

      Extract_Message (Dec, Out_Msg, Out_Len);
      Check (Out_Len = Query_Len
             and then Out_Msg (1 .. Out_Len) = Query_Buf (1 .. Query_Len),
             "extracted TCP payload matches original");

      --  Extra trailing bytes are not over-consumed
      Reset (Dec);
      Extra (1 .. Frame_Len) := Frame_Buf (1 .. Frame_Len);
      Feed (Dec, Extra (1 .. Frame_Len + 10), Consumed, F_Stat);
      Check (F_Stat = Frame_Complete and then Consumed = Frame_Len,
             "exact boundary consumption");

      --  Empty frame (0x0000) rejected
      Reset (Dec);
      Bad_Hdr := [16#00#, 16#00#];
      Feed (Dec, Bad_Hdr, Consumed, F_Stat);
      Check (F_Stat = Frame_Empty, "zero-length TCP frame rejected");

      --  Oversized frame (4097 > 4096) rejected
      Reset (Dec);
      Bad_Hdr := [16#10#, 16#01#];
      Feed (Dec, Bad_Hdr, Consumed, F_Stat);
      Check (F_Stat = Frame_Too_Large, "oversized TCP frame rejected");
   end Test_TCP_Framing;

   procedure Test_Client_UDP_And_TCP_Fallback is
      State     : Resolver_State;
      Handle    : Slot_Index;
      UDP_Out   : Octet_Array (1 .. Max_UDP_Message_Size);
      UDP_Len   : Natural;
      S_Stat    : Start_Status;
      Resp_Buf  : Octet_Array (1 .. Max_UDP_Message_Size);
      Resp_Len  : Natural;
      TCP_Frame : Octet_Array (1 .. Max_TCP_Frame_Size);
      TCP_Len   : Natural;
      Matched   : Boolean;
      M_Handle  : Slot_Index;
      Act       : Resolver_Action;
      Result    : Decoded_Response;
      Consumed  : Natural;
      TCP_Resp  : Octet_Array (1 .. Max_TCP_Frame_Size);
      TCP_R_Len : Natural;
      F_Stat    : Decode_Status;
   begin
      Initialize (State, Default_Config);
      Check (Active_Count (State) = 0, "init active count = 0");

      --  1. Happy-path UDP lookup
      Start_Query
        (State, 16#1001#, "a.com", Query_A, 1000,
         Handle, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_OK and then Active_Count (State) = 1,
             "start UDP query");
      Check (Get_Slot_State (State, Handle) = Slot_Query_UDP,
             "state = Slot_Query_UDP");

      Build_Simple_Response
        (16#1001#, 16#81#, 16#80#, True, False, False, Resp_Buf, Resp_Len);
      On_UDP_Datagram
        (State, Resp_Buf (1 .. Resp_Len), 1050,
         Matched, M_Handle, Act, TCP_Frame, TCP_Len);
      Check (Matched and then M_Handle = Handle
             and then Act = Action_Query_Complete,
             "UDP reply completes query");
      Get_Result (State, Handle, Result);
      Check (Result.Answer_Count = 1
             and then Result.Answers (1).IPv4 = [93, 184, 216, 34],
             "UDP result IPv4 matches");
      Release_Slot (State, Handle);
      Check (Active_Count (State) = 0, "slot released");

      --  2. TC = 1 -> TCP fallback flow
      Start_Query
        (State, 16#2002#, "a.com", Query_AAAA, 2000,
         Handle, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_OK, "start query for TC fallback");

      --  Send truncated UDP response (TC bit = 16#02# -> Flags_Hi = 16#83#)
      Build_Simple_Response
        (16#2002#, 16#83#, 16#80#, False, False, False, Resp_Buf, Resp_Len);
      On_UDP_Datagram
        (State, Resp_Buf (1 .. Resp_Len), 2100,
         Matched, M_Handle, Act, TCP_Frame, TCP_Len);
      Check (Matched and then M_Handle = Handle
             and then Act = Action_Start_TCP,
             "TC=1 triggers Action_Start_TCP");
      Check (Get_Slot_State (State, Handle) = Slot_Query_TCP,
             "slot transitioned to Slot_Query_TCP");
      Check (TCP_Len = UDP_Len + 2
             and then Natural (Read_U16 (TCP_Frame, 0)) = UDP_Len,
             "TCP fallback query properly 2-byte framed");

      --  Build full TCP response and feed in two chunks
      Build_Simple_Response
        (16#2002#, 16#81#, 16#80#, False, True, False, Resp_Buf, Resp_Len);
      Encode_TCP_Frame
        (Resp_Buf (1 .. Resp_Len), TCP_Resp, TCP_R_Len, F_Stat);
      Check (F_Stat = Status_OK, "encode TCP response frame");

      On_TCP_Data (State, Handle, TCP_Resp (1 .. 10), Consumed, Act);
      Check (Consumed = 10 and then Act = Action_None,
             "partial TCP chunk keeps waiting");
      On_TCP_Data (State, Handle, TCP_Resp (11 .. TCP_R_Len), Consumed, Act);
      Check (Act = Action_Query_Complete, "second TCP chunk completes query");
      Get_Result (State, Handle, Result);
      Check (Result.Answer_Count = 1
             and then Result.Answers (1).Kind = Addr_IPv6,
             "TCP fallback AAAA answer extracted");
      Release_Slot (State, Handle);
   end Test_Client_UDP_And_TCP_Fallback;

   procedure Test_Client_RCODE_And_Multiplexing is
      State     : Resolver_State;
      Handles   : array (1 .. Max_Inflight_Queries) of Slot_Index;
      Extra_H   : Slot_Index;
      UDP_Out   : Octet_Array (1 .. Max_UDP_Message_Size);
      UDP_Len   : Natural;
      S_Stat    : Start_Status;
      Resp_Buf  : Octet_Array (1 .. Max_UDP_Message_Size);
      Resp_Len  : Natural;
      TCP_Frame : Octet_Array (1 .. Max_TCP_Frame_Size);
      TCP_Len   : Natural;
      Matched   : Boolean;
      M_Handle  : Slot_Index;
      Act       : Resolver_Action;
      Reason    : Failure_Reason;
      RCode     : RCode_Value;
   begin
      Initialize (State, Default_Config);

      --  Fill all 16 slots concurrently
      for I in 1 .. Max_Inflight_Queries loop
         Start_Query
           (State, Unsigned_16 (16#3000# + I), "a.com", Query_A, 100,
            Handles (I), UDP_Out, UDP_Len, S_Stat);
         Check (S_Stat = Start_OK, "fill concurrent slot");
      end loop;
      Check (Active_Count (State) = Max_Inflight_Queries, "all 16 active");

      --  Duplicate ID rejected
      Start_Query
        (State, 16#3001#, "a.com", Query_A, 100,
         Extra_H, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_Duplicate_ID, "duplicate active ID rejected");

      --  17th distinct ID rejected as table full
      Start_Query
        (State, 16#3999#, "a.com", Query_A, 100,
         Extra_H, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_Table_Full, "full table rejected");

      --  Unsolicited / unknown ID datagram is ignored
      Build_Simple_Response
        (16#9999#, 16#81#, 16#80#, True, False, False, Resp_Buf, Resp_Len);
      On_UDP_Datagram
        (State, Resp_Buf (1 .. Resp_Len), 200,
         Matched, M_Handle, Act, TCP_Frame, TCP_Len);
      Check (not Matched and then Act = Action_None,
             "unsolicited ID ignored");

      --  NXDOMAIN (RCODE = 3) for slot 5
      Build_Simple_Response
        (16#3005#, 16#81#, 16#83#, False, False, False, Resp_Buf, Resp_Len);
      On_UDP_Datagram
        (State, Resp_Buf (1 .. Resp_Len), 210,
         Matched, M_Handle, Act, TCP_Frame, TCP_Len);
      Check (Matched and then M_Handle = Handles (5)
             and then Act = Action_Query_Failed,
             "NXDOMAIN fails matched slot");
      Get_Failure (State, Handles (5), Reason, RCode);
      Check (Reason = Fail_RCode_Error
             and then To_Response_Code (RCode) = RCODE_Name_Error,
             "NXDOMAIN RCODE=3 preserved");

      --  SERVFAIL (RCODE = 2) for slot 12
      Build_Simple_Response
        (16#300C#, 16#81#, 16#82#, False, False, False, Resp_Buf, Resp_Len);
      On_UDP_Datagram
        (State, Resp_Buf (1 .. Resp_Len), 220,
         Matched, M_Handle, Act, TCP_Frame, TCP_Len);
      Get_Failure (State, Handles (12), Reason, RCode);
      Check (Reason = Fail_RCode_Error
             and then To_Response_Code (RCode) = RCODE_Server_Failure,
             "SERVFAIL RCODE=2 preserved");

      --  Release slot 5 -> table accepts a new query
      Release_Slot (State, Handles (5));
      Start_Query
        (State, 16#4000#, "new.example.com", Query_AAAA, 230,
         Extra_H, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_OK and then Extra_H = Handles (5),
             "reused released slot");
   end Test_Client_RCODE_And_Multiplexing;

   procedure Test_Client_Timeouts_And_Retries is
      Cfg      : constant Resolver_Config :=
        (UDP_Timeout_Ms    => 1000,
         TCP_Timeout_Ms    => 3000,
         Max_UDP_Retries   => 2,
         Recursion_Desired => True);
      State    : Resolver_State;
      Handle   : Slot_Index;
      Tick_H   : Slot_Index;
      UDP_Out  : Octet_Array (1 .. Max_UDP_Message_Size);
      UDP_Len  : Natural;
      S_Stat   : Start_Status;
      Act      : Resolver_Action;
      Has_DL   : Boolean;
      DL_Ms    : Timestamp_Ms;
      Reason   : Failure_Reason;
      RCode    : RCode_Value;
   begin
      Initialize (State, Cfg);
      Start_Query
        (State, 16#5001#, "timeout.example.com", Query_A, 10_000,
         Handle, UDP_Out, UDP_Len, S_Stat);
      Check (S_Stat = Start_OK, "start timeout test query");

      Next_Deadline (State, Has_DL, DL_Ms);
      Check (Has_DL and then DL_Ms = 11_000, "initial deadline = 11000");

      --  Before deadline: no action
      On_Tick (State, 10_999, Tick_H, Act, UDP_Out, UDP_Len);
      Check (Act = Action_None, "no action before deadline");

      --  Retry 1 at 11_000
      On_Tick (State, 11_000, Tick_H, Act, UDP_Out, UDP_Len);
      Check (Act = Action_Send_UDP and then Tick_H = Handle
             and then UDP_Len > Header_Size,
             "retry 1 emitted");
      Next_Deadline (State, Has_DL, DL_Ms);
      Check (Has_DL and then DL_Ms = 12_000, "retry 1 deadline = 12000");

      --  Retry 2 at 12_000
      On_Tick (State, 12_000, Tick_H, Act, UDP_Out, UDP_Len);
      Check (Act = Action_Send_UDP and then Tick_H = Handle,
             "retry 2 emitted");

      --  Retries exhausted at 13_000 -> Fail_Timeout
      On_Tick (State, 13_000, Tick_H, Act, UDP_Out, UDP_Len);
      Check (Act = Action_Query_Failed and then Tick_H = Handle,
             "timeout after max retries");
      Get_Failure (State, Handle, Reason, RCode);
      Check (Reason = Fail_Timeout, "failure reason = Fail_Timeout");
      Release_Slot (State, Handle);

      --  Verify On_TCP_Error path
      Start_Query
        (State, 16#5002#, "a.com", Query_A, 20_000,
         Handle, UDP_Out, UDP_Len, S_Stat);
      declare
         Resp_Buf  : Octet_Array (1 .. Max_UDP_Message_Size);
         Resp_Len  : Natural;
         TCP_Frame : Octet_Array (1 .. Max_TCP_Frame_Size);
         TCP_Len   : Natural;
         Matched   : Boolean;
         M_Handle  : Slot_Index;
      begin
         Build_Simple_Response
           (16#5002#, 16#83#, 16#80#, False, False, False, Resp_Buf, Resp_Len);
         On_UDP_Datagram
           (State, Resp_Buf (1 .. Resp_Len), 20_050,
            Matched, M_Handle, Act, TCP_Frame, TCP_Len);
         Check (Act = Action_Start_TCP, "entered TCP phase for error test");
         On_TCP_Error (State, Handle);
         Check (Get_Slot_State (State, Handle) = Slot_Failed,
                "On_TCP_Error transitions to Slot_Failed");
         Get_Failure (State, Handle, Reason, RCode);
         Check (Reason = Fail_TCP_Error, "Fail_TCP_Error recorded");
      end;
   end Test_Client_Timeouts_And_Retries;

begin
   Test_Hostname_Validation;
   Test_Query_Encode;
   Test_Response_A_AAAA_CNAME;
   Test_Compression_And_Loops;
   Test_Malformed_And_Truncation_Sweep;
   Test_TCP_Framing;
   Test_Client_UDP_And_TCP_Fallback;
   Test_Client_RCODE_And_Multiplexing;
   Test_Client_Timeouts_And_Retries;

   Ada.Text_IO.Put_Line
     ("DNS Resolver tests:" & Natural'Image (Passed) & " passed,"
      & Natural'Image (Failed) & " failed.");

   if Failed /= 0 then
      raise Program_Error with "One or more DNS resolver tests failed";
   end if;
end Test_DNS_Resolver;
