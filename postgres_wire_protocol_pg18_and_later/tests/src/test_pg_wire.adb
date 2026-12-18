--  Unit tests for the PG_Wire SPARK Gold PostgreSQL Wire Protocol v3.2 crate.

with Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Wire.Frontend;
with PG_Wire.Backend;
with PG_Wire.Crypto;
with PG_Wire.Auth;
with PG_Wire.Replication;
with PG_Wire.Session;

procedure Test_PG_Wire is
   use PG_Wire.Types;
   use PG_Wire.Codec;
   use PG_Wire.Frontend;
   use PG_Wire.Backend;
   use PG_Wire.Crypto;
   use PG_Wire.Auth;
   use PG_Wire.Replication;
   use PG_Wire.Session;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;

   procedure Assert (Cond : Boolean; Msg : String);
   procedure Check_UInt32
     (Actual   : UInt32;
      Expected : UInt32;
      Msg      : String);
   procedure Check_Cancel_Key
     (Len      : Cancel_Key_Length;
      Version  : Protocol_Version;
      Expected : Boolean;
      Msg      : String);
   procedure Test_Types;
   procedure Test_Codec;
   procedure Test_Frontend;
   procedure Test_Backend;
   procedure Test_Crypto;
   procedure Test_Auth;
   procedure Test_Replication;
   procedure Test_Session;

   procedure Assert (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Assert;

   procedure Check_UInt32
     (Actual   : UInt32;
      Expected : UInt32;
      Msg      : String)
   is
   begin
      Assert (Actual = Expected, Msg);
   end Check_UInt32;

   procedure Check_Cancel_Key
     (Len      : Cancel_Key_Length;
      Version  : Protocol_Version;
      Expected : Boolean;
      Msg      : String)
   is
      K : Cancel_Key;
   begin
      K.Key_Length := Len;
      Assert (Is_Valid_Cancel_Key (K, Version) = Expected, Msg);
   end Check_Cancel_Key;

   procedure Test_Types is
      V32      : constant UInt32 := Encode_Version (Protocol_Version_3_2);
      V30      : constant UInt32 := Encode_Version (Protocol_Version_3_0);
      Accepted : Protocol_Version;
      Need_Neg : Boolean;
      Supp     : Boolean;
      Fmt      : Format_Code;
      Tx       : Transaction_Status;
      Auth     : Auth_Kind;
      Ok       : Boolean;
      Ext_Name : constant Octet_Array :=
        From_String ("_pq_.test_protocol_negotiation");
      Ext_Span : constant Byte_Span :=
        (First => 1, Length => Ext_Name'Length);
      Usr_Name : constant Octet_Array := From_String ("user");
      Usr_Span : constant Byte_Span :=
        (First => 1, Length => Usr_Name'Length);
   begin
      Assert (V32 = 16#0003_0002#, "v3.2 encoding");
      Assert (V32 = 196_610, "v3.2 decimal 196610");
      Assert (V30 = 16#0003_0000#, "v3.0 encoding");
      Assert (Decode_Version (V32) = Protocol_Version_3_2, "v3.2 decode");
      Assert (Is_Supported_Version (Protocol_Version_3_2), "3.2 supported");
      Assert (Is_Supported_Version (Protocol_Version_3_0), "3.0 supported");
      Assert (not Is_Supported_Version (Protocol_Version_Reserved_3_1),
              "3.1 reserved not supported");

      Negotiate_Version (Protocol_Version_3_2, Accepted, Need_Neg, Supp);
      Assert (Supp and then not Need_Neg
              and then Accepted = Protocol_Version_3_2,
              "negotiate 3.2 exact");

      Negotiate_Version (Protocol_Version_Grease, Accepted, Need_Neg, Supp);
      Assert (Supp and then Need_Neg
              and then Accepted = Protocol_Version_3_2,
              "negotiate 3.9999 grease downgrades to 3.2");

      Negotiate_Version
        ((Major => 4, Minor => 0), Accepted, Need_Neg, Supp);
      Assert (not Supp and then not Need_Neg, "major 4.0 rejected");

      Check_UInt32 (Cancel_Request_Code, 80_877_102, "CancelRequest code");
      Check_UInt32 (SSL_Request_Code, 80_877_103, "SSLRequest code");
      Check_UInt32 (GSSENC_Request_Code, 80_877_104, "GSSENCRequest code");

      Assert (Is_Extension_Parameter (Ext_Name, Ext_Span),
              "extension prefix detected");
      Assert (not Is_Extension_Parameter (Usr_Name, Usr_Span),
              "user is not extension");

      Check_Cancel_Key
        (32, Protocol_Version_3_2, True, "32-byte key valid in 3.2");
      Check_Cancel_Key
        (32, Protocol_Version_3_0, False, "32-byte key invalid in 3.0");
      Check_Cancel_Key
        (4, Protocol_Version_3_0, True, "4-byte key valid in 3.0");

      From_Wire (Int16 (0), Fmt, Ok);
      Assert (Ok and then Fmt = Format_Text, "format 0 text");
      From_Wire (Int16 (1), Fmt, Ok);
      Assert (Ok and then Fmt = Format_Binary, "format 1 binary");
      From_Wire (Int16 (2), Fmt, Ok);
      Assert (not Ok, "format 2 invalid");

      From_Wire (Character'Pos ('I'), Tx, Ok);
      Assert (Ok and then Tx = Tx_Idle, "tx I");
      From_Wire (Character'Pos ('T'), Tx, Ok);
      Assert (Ok and then Tx = Tx_In_Transaction, "tx T");
      From_Wire (Character'Pos ('E'), Tx, Ok);
      Assert (Ok and then Tx = Tx_Failed_Transaction, "tx E");
      From_Wire (Character'Pos ('X'), Tx, Ok);
      Assert (not Ok, "tx X invalid");

      From_Wire (Int32 (10), Auth, Ok);
      Assert (Ok and then Auth = Auth_SASL, "auth 10 SASL");
      From_Wire (Int32 (12), Auth, Ok);
      Assert (Ok and then Auth = Auth_SASL_Final, "auth 12 SASLFinal");
      From_Wire (Int32 (99), Auth, Ok);
      Assert (not Ok, "auth 99 invalid");
   end Test_Types;

   procedure Test_Codec is
      Buf    : Octet_Array (1 .. 64) := [others => 0];
      Next   : Cursor_Index;
      Span   : Byte_Span;
      Status : Wire_Status;
      Hdr    : Message_Header;
      SInfo  : Startup_Frame_Info;
      I16_Vals : constant array (1 .. 5) of Int16 :=
        [Int16'First, -1, 0, 1, Int16'Last];
      I32_Vals : constant array (1 .. 5) of Int32 :=
        [Int32'First, -1, 0, 1, Int32'Last];
      I64_Vals : constant array (1 .. 5) of Int64 :=
        [Int64'First, -1, 0, 1, Int64'Last];
      Bad_Str : constant Octet_Array (1 .. 4) := [65, 0, 66, 67];
      Good_Str : constant Octet_Array := From_String ("postgres");
      Frame   : constant Octet_Array (1 .. 7) :=
        [Backend_Tag_Ready_For_Query, 0, 0, 0, 5,
         Character'Pos ('I'), 99];
      Startup : constant Octet_Array (1 .. 8) :=
        [0, 0, 0, 8, 16#04#, 16#D2#, 16#16#, 16#2F#];
   begin
      Encode_UInt16 (Buf, 1, 16#CAFE#);
      Assert (Buf (1) = 16#CA# and then Buf (2) = 16#FE#,
              "UInt16 big-endian bytes");
      Assert (Decode_UInt16 (Buf, 1) = 16#CAFE#, "UInt16 round-trip");

      for V of I16_Vals loop
         Encode_Int16 (Buf, 1, V);
         Assert (Decode_Int16 (Buf, 1) = V, "Int16 round-trip");
      end loop;

      Encode_UInt32 (Buf, 1, 16#DEADBEEF#);
      Assert (Decode_UInt32 (Buf, 1) = 16#DEADBEEF#, "UInt32 round-trip");

      for V of I32_Vals loop
         Encode_Int32 (Buf, 1, V);
         Assert (Decode_Int32 (Buf, 1) = V, "Int32 round-trip");
      end loop;

      Encode_UInt64 (Buf, 1, 16#0123_4567_89AB_CDEF#);
      Assert (Decode_UInt64 (Buf, 1) = 16#0123_4567_89AB_CDEF#,
              "UInt64 round-trip");

      for V of I64_Vals loop
         Encode_Int64 (Buf, 1, V);
         Assert (Decode_Int64 (Buf, 1) = V, "Int64 round-trip");
      end loop;

      Encode_CString (Bad_Str, Buf, 1, Next, Status);
      Assert (Status.Error = Embedded_Null_Byte,
              "Encode_CString rejects embedded null");

      Encode_CString (Good_Str, Buf, 1, Next, Status);
      Assert (Is_OK (Status) and then Next = 10 and then Buf (9) = 0,
              "Encode_CString writes NUL");

      Decode_CString (Buf (1 .. 9), 1, Span, Next, Status);
      Assert (Is_OK (Status) and then Next = 10
              and then Span_Equals (Buf, Span, Good_Str),
              "Decode_CString round-trip");

      Decode_CString (Buf (1 .. 8), 1, Span, Next, Status);
      Assert (Status.Error = Missing_Null_Terminator,
              "Decode_CString detects missing NUL");

      Inspect_Typed_Frame (Frame (1 .. 4), Hdr, Status);
      Assert (Status.Error = Need_More_Data, "short header needs more data");

      Inspect_Typed_Frame (Frame (1 .. 5), Hdr, Status);
      Assert (Status.Error = Need_More_Data and then Hdr.Total_Size = 6,
              "incomplete typed frame needs more data");

      Inspect_Typed_Frame (Frame, Hdr, Status);
      Assert (Is_OK (Status)
              and then Hdr.Tag = Backend_Tag_Ready_For_Query
              and then Hdr.Payload_Length = 1
              and then Hdr.Total_Size = 6,
              "Inspect_Typed_Frame complete");

      Write_Typed_Header (Buf, 1, Frontend_Tag_Sync, 0);
      Assert (Buf (1) = Frontend_Tag_Sync
              and then Decode_Int32 (Buf, 2) = 4,
              "Write_Typed_Header Sync");

      Inspect_Startup_Frame (Startup, SInfo, Status);
      Assert (Is_OK (Status) and then SInfo.Total_Size = 8
              and then SInfo.Payload_Length = 4,
              "Inspect_Startup_Frame SSLRequest");
   end Test_Codec;

   procedure Test_Frontend is
      Buf       : Octet_Array (1 .. 512) := [others => 0];
      Small_Buf : Octet_Array (1 .. 4) := [others => 0];
      Last      : Byte_Count;
      Status    : Wire_Status;
      Kind      : Startup_Packet_Kind;
      Ver       : Protocol_Version;
      Key       : Cancel_Key;
      Dec_Key   : Cancel_Key;
      Bad_Key   : Cancel_Key;
      Param_Buf : constant Octet_Array :=
        From_String
          ("userpostgresdatabaseappdb_pq_.test_protocol_negotiation1");
      Params    : constant Startup_Param_Array (1 .. 3) :=
        [(Name  => (First => 1, Length => 4),
          Value => (First => 5, Length => 8)),
         (Name  => (First => 13, Length => 8),
          Value => (First => 21, Length => 5)),
         (Name  => (First => 26, Length => 29),
          Value => (First => 55, Length => 1))];
      No_User_Params : constant Startup_Param_Array (1 .. 1) :=
        [(Name  => (First => 13, Length => 8),
          Value => (First => 21, Length => 5))];
      Empty_Name_Params : constant Startup_Param_Array (1 .. 1) :=
        [(Name  => (First => 1, Length => 0),
          Value => (First => 5, Length => 8))];
      Bind_Data : constant Octet_Array := From_String ("hello");
      Bind_Vals : constant Nullable_Span_Array (1 .. 3) :=
        [(Is_Null => False, Span => (First => 1, Length => 5)),
         (Is_Null => True,  Span => (First => 1, Length => 0)),
         (Is_Null => False, Span => (First => 1, Length => 0))];
      Bind_Fmts : constant Format_Code_Array (1 .. 3) :=
        [Format_Text, Format_Text, Format_Binary];
      Res_Fmts  : constant Format_Code_Array (1 .. 1) := [Format_Binary];
      OIDs      : constant OID_Array (1 .. 2) := [OID_Int4, OID_Text];
   begin
      Encode_SSL_Request (Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 8, "Encode_SSL_Request");
      Classify_Startup_Packet (Buf (1 .. Last), Kind, Ver, Status);
      Assert (Is_OK (Status) and then Kind = Packet_SSL_Request,
              "Classify SSLRequest");

      Encode_GSSENC_Request (Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 8, "Encode_GSSENC_Request");
      Classify_Startup_Packet (Buf (1 .. Last), Kind, Ver, Status);
      Assert (Is_OK (Status) and then Kind = Packet_GSSENC_Request,
              "Classify GSSENCRequest");

      Key.Backend_PID := 42_123;
      Key.Key_Length  := 32;
      for I in 1 .. 32 loop
         Key.Key_Bytes (I) := Octet (I);
      end loop;
      Encode_Cancel_Request
        (Key, Protocol_Version_3_2, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 44,
              "Encode_Cancel_Request v3.2 32-byte");
      Classify_Startup_Packet (Buf (1 .. Last), Kind, Ver, Status);
      Assert (Is_OK (Status) and then Kind = Packet_Cancel_Request,
              "Classify CancelRequest");
      Decode_Cancel_Request (Buf (1 .. Last), Dec_Key, Status);
      Assert (Is_OK (Status)
              and then Dec_Key.Backend_PID = 42_123
              and then Dec_Key.Key_Length = 32
              and then Dec_Key.Key_Bytes (32) = 32,
              "Decode_Cancel_Request v3.2 round-trip");

      Key.Key_Length := 256;
      Key.Key_Bytes (256) := 16#AB#;
      Encode_Cancel_Request
        (Key, Protocol_Version_3_2, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 268,
              "Encode_Cancel_Request v3.2 256-byte max");
      Decode_Cancel_Request (Buf (1 .. Last), Dec_Key, Status);
      Assert (Is_OK (Status) and then Dec_Key.Key_Length = 256
              and then Dec_Key.Key_Bytes (256) = 16#AB#,
              "Decode_Cancel_Request 256-byte round-trip");

      Bad_Key.Key_Length := 32;
      Encode_Cancel_Request
        (Bad_Key, Protocol_Version_3_0, Buf, Last, Status);
      Assert (Status.Error = Invalid_Cancel_Key_Length,
              "v3.0 rejects 32-byte cancel key");

      Encode_Startup_Message
        (Protocol_Version_3_2, Params, Param_Buf, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last > 9,
              "Encode_Startup_Message with _pq_.* option");
      Classify_Startup_Packet (Buf (1 .. Last), Kind, Ver, Status);
      Assert (Is_OK (Status) and then Kind = Packet_Startup
              and then Ver = Protocol_Version_3_2,
              "Classify StartupMessage v3.2");

      Encode_Startup_Message
        (Protocol_Version_3_2, No_User_Params, Param_Buf,
         Buf, Last, Status);
      Assert (Status.Error = Missing_Required_Parameter,
              "Startup rejects missing user");

      Encode_Startup_Message
        (Protocol_Version_3_2, Empty_Name_Params, Param_Buf,
         Buf, Last, Status);
      Assert (Status.Error = Invalid_Parameter_Name,
              "Startup rejects empty parameter name");

      Encode_Simple_Startup
        (From_String ("alice"), From_String ("mydb"),
         From_String ("spark_pg"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (Last) = 0,
              "Encode_Simple_Startup");

      Encode_Terminate (Small_Buf, Last, Status);
      Assert (Status.Error = Buffer_Too_Small and then Last = 0,
              "Encode_Terminate Buffer_Too_Small");
      Encode_Terminate (Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 5
              and then Buf (1) = Frontend_Tag_Terminate,
              "Encode_Terminate");

      Encode_Password_Message (From_String ("secret"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 12
              and then Buf (1) = Frontend_Tag_Password_SASL,
              "Encode_Password_Message");

      Encode_SASL_Initial_Response
        (From_String ("SCRAM-SHA-256"), From_String (""), False,
         Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Decode_Int32 (Buf, Last - 3) = -1,
              "Encode_SASL_Initial_Response without initial data (-1)");

      Encode_SASL_Initial_Response
        (From_String ("SCRAM-SHA-256"), From_String ("n,,n=,r=abc"), True,
         Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Decode_Int32 (Buf, 1 + 4 + 14 + 1) = 11,
              "Encode_SASL_Initial_Response with initial data");

      Encode_SASL_Response (From_String ("c=biws"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 11, "Encode_SASL_Response");

      Encode_GSS_Response (From_String ("gss"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 8, "Encode_GSS_Response");

      Encode_Query (From_String ("SELECT 1;"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 15
              and then Buf (1) = Frontend_Tag_Query,
              "Encode_Query");

      Encode_Parse
        (From_String ("s1"), From_String ("SELECT $1, $2"), OIDs,
         Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Parse
              and then Decode_UInt32 (Buf, Last - 3) = OID_Text,
              "Encode_Parse");

      Encode_Bind
        (From_String ("p1"), From_String ("s1"), Bind_Fmts,
         Bind_Vals, Bind_Data, Res_Fmts, Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Bind
              and then Decode_Int16 (Buf, Last - 1) = 1,
              "Encode_Bind mixed NULL/empty/data");

      Encode_Bind
        (From_String ("p1"), From_String ("s1"),
         [Format_Text, Format_Binary], Bind_Vals, Bind_Data, Res_Fmts,
         Buf, Last, Status);
      Assert (Status.Error = Invalid_Format_Count,
              "Encode_Bind rejects mismatched format count");

      Encode_Describe (Target_Statement, From_String ("s1"),
                       Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (6) = Character'Pos ('S'),
              "Encode_Describe statement");

      Encode_Execute (From_String ("p1"), 50, Buf, Last, Status);
      Assert (Is_OK (Status) and then Decode_Int32 (Buf, Last - 3) = 50,
              "Encode_Execute");

      Encode_Close (Target_Portal, From_String ("p1"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (6) = Character'Pos ('P'),
              "Encode_Close portal");

      Encode_Flush (Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Flush,
              "Encode_Flush");

      Encode_Sync (Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Sync,
              "Encode_Sync");

      Encode_Copy_Data (From_String ("1234"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 9
              and then Buf (1) = Frontend_Tag_Copy_Data,
              "Encode_Copy_Data");

      Encode_Copy_Done (Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 5
              and then Buf (1) = Frontend_Tag_Copy_Done,
              "Encode_Copy_Done");

      Encode_Copy_Fail (From_String ("aborted"), Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Copy_Fail,
              "Encode_Copy_Fail");

      Encode_Function_Call
        (OID_Int4, [Format_Binary],
         [(Is_Null => False, Span => (First => 1, Length => 4))],
         [0, 0, 0, 7], Format_Binary, Buf, Last, Status);
      Assert (Is_OK (Status) and then Buf (1) = Frontend_Tag_Function_Call
              and then Decode_Int16 (Buf, Last - 1) = 1,
              "Encode_Function_Call");
   end Test_Frontend;

   procedure Test_Backend is
      Status     : Wire_Status;
      Accepted   : Boolean;
      Auth_M     : Auth_Message;
      Cur        : Cursor_Index;
      Rem_Count  : Natural;
      Has_More   : Boolean;
      Span_V     : Byte_Span;
      Key        : Cancel_Key;
      Neg_Info   : Negotiate_Version_Info;
      Param_Info : Parameter_Status_Info;
      Tx         : Transaction_Status;
      Cmd_Info   : Command_Tag_Info;
      Err_Fields : Error_Notice_Fields;
      Err_Entry  : Error_Field_Entry;
      Row_Info   : Row_Description_Info;
      Col_Desc   : Column_Description;
      DR_Info    : Data_Row_Info;
      N_Val      : Nullable_Span;
      PD_Info    : Parameter_Description_Info;
      P_OID      : OID;
      Copy_Info  : Copy_Response_Info;
      Col_Fmt    : Format_Code;
      Notif      : Notification_Info;

      SASL_Pay : constant Octet_Array :=
        [0, 0, 0, 10]
        & From_String ("SCRAM-SHA-256-PLUS") & [0]
        & From_String ("SCRAM-SHA-256") & [0]
        & From_String ("OAUTHBEARER") & [0, 0];
      BKD_32   : Octet_Array (1 .. 36) := [others => 16#5A#];
      Neg_Pay  : constant Octet_Array :=
        [0, 3, 0, 0, 0, 0, 0, 1]
        & From_String ("_pq_.test_protocol_negotiation") & [0];
      PS_Pay   : constant Octet_Array :=
        From_String ("search_path") & [0]
        & From_String ("public") & [0];
      Err_Pay  : constant Octet_Array :=
        [Character'Pos ('S')] & From_String ("ERROR") & [0]
        & [Character'Pos ('V')] & From_String ("ERROR") & [0]
        & [Character'Pos ('C')] & From_String ("22012") & [0]
        & [Character'Pos ('M')] & From_String ("division by zero") & [0]
        & [Character'Pos ('Z')] & From_String ("ignored_future") & [0]
        & [0];
      Row_Pay  : constant Octet_Array :=
        [0, 2]
        & From_String ("id") & [0]
        & [0, 0, 0, 1, 0, 1, 0, 0, 0, 23, 0, 4, 255, 255, 255, 255, 0, 1]
        & From_String ("name") & [0]
        & [0, 0, 0, 1, 0, 2, 0, 0, 0, 25, 255, 255, 255, 255, 255, 255, 0, 0];
      DR_Pay   : constant Octet_Array :=
        [0, 3,
         0, 0, 0, 4, 0, 0, 0, 42,
         255, 255, 255, 255,
         0, 0, 0, 3, 16#61#, 16#62#, 16#63#];
      PD_Pay   : constant Octet_Array :=
        [0, 2, 0, 0, 0, 23, 0, 0, 0, 25];
      Copy_Ok  : constant Octet_Array := [0, 0, 2, 0, 0, 0, 0];
      Copy_Bad : constant Octet_Array := [0, 0, 2, 0, 0, 0, 1];
      Notif_Pay : constant Octet_Array :=
        [0, 0, 1, 0]
        & From_String ("events") & [0]
        & From_String ("created") & [0];
      Empty_Pay : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      Decode_SSL_Response ([Character'Pos ('S')], Accepted, Status);
      Assert (Is_OK (Status) and then Accepted, "SSL 'S' accepted");
      Decode_SSL_Response ([Character'Pos ('N')], Accepted, Status);
      Assert (Is_OK (Status) and then not Accepted, "SSL 'N' rejected");
      Decode_SSL_Response
        ([Character'Pos ('S'), 16#52#], Accepted, Status);
      Assert (Status.Error = Buffer_Stuffing_Detected and then not Accepted,
              "CVE-2021-23222 SSL buffer stuffing detected");
      Decode_SSL_Response
        ([Character'Pos ('E'), 0, 0, 0, 4], Accepted, Status);
      Assert (Status.Error = Untrusted_Pre_Auth_Error and then not Accepted,
              "CVE-2024-10977 SSL pre-auth error flagged");

      Decode_GSSENC_Response ([Character'Pos ('G')], Accepted, Status);
      Assert (Is_OK (Status) and then Accepted, "GSS 'G' accepted");
      Decode_GSSENC_Response ([Character'Pos ('N')], Accepted, Status);
      Assert (Is_OK (Status) and then not Accepted, "GSS 'N' rejected");

      Assert (Classify_Backend_Tag (Backend_Tag_Authentication) =
              Msg_Authentication,
              "Classify 'R'");
      Assert (Classify_Backend_Tag (Backend_Tag_Ready_For_Query) =
              Msg_Ready_For_Query,
              "Classify 'Z'");

      Decode_Authentication ([0, 0, 0, 0], Auth_M, Status);
      Assert (Is_OK (Status) and then Auth_M.Kind = Auth_Ok, "AuthOk");

      Decode_Authentication
        ([0, 0, 0, 5, 16#AA#, 16#BB#, 16#CC#, 16#DD#], Auth_M, Status);
      Assert (Is_OK (Status) and then Auth_M.Kind = Auth_MD5_Password
              and then Auth_M.MD5_Salt (4) = 16#DD#,
              "AuthMD5Password");

      Decode_Authentication (SASL_Pay, Auth_M, Status);
      Assert (Is_OK (Status) and then Auth_M.Kind = Auth_SASL
              and then Auth_M.SASL_Mech_Count = 3,
              "AuthSASL 3 mechanisms");
      Cur := Auth_M.SASL_Mechs_Offset;
      Next_SASL_Mechanism (SASL_Pay, Cur, Span_V, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Span_Equals (SASL_Pay, Span_V,
                                    From_String ("SCRAM-SHA-256-PLUS")),
              "SASL mech 1");
      Next_SASL_Mechanism (SASL_Pay, Cur, Span_V, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Span_Equals (SASL_Pay, Span_V,
                                    From_String ("SCRAM-SHA-256")),
              "SASL mech 2");
      Next_SASL_Mechanism (SASL_Pay, Cur, Span_V, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Span_Equals (SASL_Pay, Span_V,
                                    From_String ("OAUTHBEARER")),
              "SASL mech 3");
      Next_SASL_Mechanism (SASL_Pay, Cur, Span_V, Has_More, Status);
      Assert (Is_OK (Status) and then not Has_More, "SASL end");

      Encode_Int32 (BKD_32, 1, 999);
      Decode_Backend_Key_Data
        (BKD_32, Protocol_Version_3_2, Key, Status);
      Assert (Is_OK (Status) and then Key.Backend_PID = 999
              and then Key.Key_Length = 32,
              "BackendKeyData v3.2 32-byte key");
      Decode_Backend_Key_Data
        (BKD_32, Protocol_Version_3_0, Key, Status);
      Assert (Status.Error = Invalid_Cancel_Key_Length,
              "BackendKeyData v3.0 rejects 32-byte key");
      Decode_Backend_Key_Data
        (BKD_32 (1 .. 8), Protocol_Version_3_0, Key, Status);
      Assert (Is_OK (Status) and then Key.Key_Length = 4,
              "BackendKeyData v3.0 4-byte key");

      Decode_Negotiate_Protocol_Version (Neg_Pay, Neg_Info, Status);
      Assert (Is_OK (Status)
              and then Neg_Info.Newest_Version = Protocol_Version_3_0
              and then Neg_Info.Unrecognized_Count = 1,
              "NegotiateProtocolVersion");
      Cur       := Neg_Info.Options_Offset;
      Rem_Count := Neg_Info.Unrecognized_Count;
      Next_Unrecognized_Option
        (Neg_Pay, Cur, Rem_Count, Span_V, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More and then Rem_Count = 0
              and then Span_Equals
                         (Neg_Pay, Span_V,
                          From_String ("_pq_.test_protocol_negotiation")),
              "NegotiateProtocolVersion option iterator");

      Decode_Parameter_Status (PS_Pay, Param_Info, Status);
      Assert (Is_OK (Status)
              and then Span_Equals (PS_Pay, Param_Info.Name,
                                    From_String ("search_path"))
              and then Span_Equals (PS_Pay, Param_Info.Value,
                                    From_String ("public")),
              "ParameterStatus search_path");

      Decode_Ready_For_Query ([Character'Pos ('T')], Tx, Status);
      Assert (Is_OK (Status) and then Tx = Tx_In_Transaction,
              "ReadyForQuery 'T'");

      Decode_Command_Complete
        (From_String ("INSERT 0 42") & [0], Cmd_Info, Status);
      Assert (Is_OK (Status) and then Cmd_Info.Kind = Cmd_Insert
              and then Cmd_Info.Has_Row_Count
              and then Cmd_Info.Insert_OID = 0
              and then Cmd_Info.Row_Count = 42,
              "CommandComplete INSERT 0 42");

      Decode_Command_Complete
        (From_String ("SELECT 15") & [0], Cmd_Info, Status);
      Assert (Is_OK (Status) and then Cmd_Info.Kind = Cmd_Select
              and then Cmd_Info.Row_Count = 15,
              "CommandComplete SELECT 15");

      Decode_Empty_Frame (Empty_Pay, Status);
      Assert (Is_OK (Status), "Decode_Empty_Frame");

      Decode_Error_Or_Notice (Err_Pay, Err_Fields, Status);
      Assert (Is_OK (Status) and then Err_Fields.Field_Count = 5
              and then Err_Fields.Has_Code
              and then Span_Equals (Err_Pay, Err_Fields.Code,
                                    From_String ("22012"))
              and then Err_Fields.Has_Message
              and then Span_Equals (Err_Pay, Err_Fields.Message,
                                    From_String ("division by zero")),
              "ErrorResponse with unknown field skipped");
      Cur := Err_Pay'First;
      Next_Error_Field (Err_Pay, Cur, Err_Entry, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Err_Entry.Code = Err_Field_Severity,
              "Next_Error_Field severity");

      Decode_Row_Description (Row_Pay, Row_Info, Status);
      Assert (Is_OK (Status) and then Row_Info.Column_Count = 2,
              "RowDescription 2 columns");
      Cur       := Row_Info.Fields_Offset;
      Rem_Count := Row_Info.Column_Count;
      Next_Row_Field (Row_Pay, Cur, Rem_Count, Col_Desc, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Col_Desc.Type_OID = OID_Int4
              and then Col_Desc.Format = Format_Binary,
              "RowDescription col 1");
      Next_Row_Field (Row_Pay, Cur, Rem_Count, Col_Desc, Has_More, Status);
      Assert (Is_OK (Status) and then Has_More
              and then Col_Desc.Type_OID = OID_Text
              and then Col_Desc.Format = Format_Text,
              "RowDescription col 2");

      Decode_Data_Row (DR_Pay, DR_Info, Status);
      Assert (Is_OK (Status) and then DR_Info.Column_Count = 3,
              "DataRow 3 columns");
      Cur       := DR_Info.Columns_Offset;
      Rem_Count := DR_Info.Column_Count;
      Next_Data_Column (DR_Pay, Cur, Rem_Count, N_Val, Has_More, Status);
      Assert (Is_OK (Status) and then not N_Val.Is_Null
              and then N_Val.Span.Length = 4,
              "DataRow col 1");
      Next_Data_Column (DR_Pay, Cur, Rem_Count, N_Val, Has_More, Status);
      Assert (Is_OK (Status) and then N_Val.Is_Null,
              "DataRow col 2 NULL");
      Next_Data_Column (DR_Pay, Cur, Rem_Count, N_Val, Has_More, Status);
      Assert (Is_OK (Status) and then not N_Val.Is_Null
              and then Span_Equals (DR_Pay, N_Val.Span,
                                    From_String ("abc")),
              "DataRow col 3");

      Decode_Parameter_Description (PD_Pay, PD_Info, Status);
      Assert (Is_OK (Status) and then PD_Info.Param_Count = 2,
              "ParameterDescription");
      Cur       := PD_Info.Params_Offset;
      Rem_Count := PD_Info.Param_Count;
      Next_Param_OID (PD_Pay, Cur, Rem_Count, P_OID, Has_More, Status);
      Assert (Is_OK (Status) and then P_OID = OID_Int4, "Param OID 1");

      Decode_Copy_Response (Copy_Ok, Copy_Info, Status);
      Assert (Is_OK (Status) and then Copy_Info.Column_Count = 2,
              "CopyResponse valid text");
      Cur       := Copy_Info.Formats_Offset;
      Rem_Count := Copy_Info.Column_Count;
      Next_Copy_Column_Format
        (Copy_Ok, Cur, Rem_Count, Col_Fmt, Has_More, Status);
      Assert (Is_OK (Status) and then Col_Fmt = Format_Text,
              "CopyResponse col format");
      Decode_Copy_Response (Copy_Bad, Copy_Info, Status);
      Assert (Status.Error = Invalid_Copy_Format,
              "CopyResponse rejects binary column in text mode");

      Decode_Copy_Data (From_String ("row1"), Span_V, Status);
      Assert (Is_OK (Status) and then Span_V.Length = 4, "CopyData");

      Decode_Notification_Response (Notif_Pay, Notif, Status);
      Assert (Is_OK (Status) and then Notif.Sender_PID = 256
              and then Span_Equals (Notif_Pay, Notif.Channel,
                                    From_String ("events"))
              and then Span_Equals (Notif_Pay, Notif.Payload,
                                    From_String ("created")),
              "NotificationResponse");

      Decode_Function_Call_Response ([255, 255, 255, 255], N_Val, Status);
      Assert (Is_OK (Status) and then N_Val.Is_Null,
              "FunctionCallResponse NULL");
      Decode_Function_Call_Response
        ([0, 0, 0, 2, 16#4F#, 16#4B#], N_Val, Status);
      Assert (Is_OK (Status) and then not N_Val.Is_Null
              and then N_Val.Span.Length = 2,
              "FunctionCallResponse value");
   end Test_Backend;

   procedure Test_Crypto is
      Hex_Out : Octet_Array (1 .. 64) := [others => 0];
      B64_Out : Octet_Array (1 .. 64) := [others => 0];
      Dec_Out : Octet_Array (1 .. 64) := [others => 0];
      Last    : Byte_Count;
      Status  : Wire_Status;

      D_Empty : constant SHA256_Digest := SHA256 (From_String (""));
      D_ABC   : constant SHA256_Digest := SHA256 (From_String ("abc"));
      D_2Blk  : constant SHA256_Digest :=
        SHA256
          (From_String
             ("abcdbcdecdefdefgefghfghighijhijk"
              & "ijkljklmklmnlmnomnopnopq"));

      H1_Key  : constant Octet_Array (1 .. 20) := [others => 16#0B#];
      H1      : constant SHA256_Digest :=
        HMAC_SHA256 (H1_Key, From_String ("Hi There"));
      H2      : constant SHA256_Digest :=
        HMAC_SHA256
          (From_String ("Jefe"),
           From_String ("what do ya want for nothing?"));
      H4_Key  : Octet_Array (1 .. 25) := [others => 0];
      H4_Data : constant Octet_Array (1 .. 50) := [others => 16#CD#];
      H4      : SHA256_Digest;
      H6_Key  : constant Octet_Array (1 .. 131) := [others => 16#AA#];
      H6      : constant SHA256_Digest :=
        HMAC_SHA256
          (H6_Key,
           From_String
             ("Test Using Larger Than Block-Size Key - Hash Key First"));

      M_Empty : constant MD5_Digest := MD5 (From_String (""));
      M_ABC   : constant MD5_Digest := MD5 (From_String ("abc"));
      M_Dig   : constant MD5_Digest := MD5 (From_String ("message digest"));
   begin
      To_Hex_Lower (D_Empty, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status) and then Last = 64
         and then Hex_Out (1 .. 64) =
           From_String
             ("e3b0c44298fc1c149afbf4c8996fb924"
              & "27ae41e4649b934ca495991b7852b855"),
         "SHA-256 empty");

      To_Hex_Lower (D_ABC, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("ba7816bf8f01cfea414140de5dae2223"
              & "b00361a396177a9cb410ff61f20015ad"),
         "SHA-256 abc");

      To_Hex_Lower (D_2Blk, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("248d6a61d20638b8e5c026930c3e6039"
              & "a33ce45964ff2167f6ecedd419db06c1"),
         "SHA-256 2-block");

      To_Hex_Lower (H1, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("b0344c61d8db38535ca8afceaf0bf12b"
              & "881dc200c9833da726e9376c2e32cff7"),
         "RFC 4231 HMAC-SHA-256 TC1");

      To_Hex_Lower (H2, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("5bdcc146bf60754e6a042426089575c7"
              & "5a003f089d2739839dec58b964ec3843"),
         "RFC 4231 HMAC-SHA-256 TC2");

      for I in 1 .. 25 loop
         H4_Key (I) := Octet (I);
      end loop;
      H4 := HMAC_SHA256 (H4_Key, H4_Data);
      To_Hex_Lower (H4, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("82558a389a443c0ea4cc819899f2083a"
              & "85f0faa3e578f8077a2e3ff46729665b"),
         "RFC 4231 HMAC-SHA-256 TC4");

      To_Hex_Lower (H6, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 64) =
           From_String
             ("60e431591ee0b67f0d8a26aacbf5b77f"
              & "8e0bc6213728c5140546040f0ee37f54"),
         "RFC 4231 HMAC-SHA-256 TC6 long key");

      To_Hex_Lower (M_Empty, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status) and then Last = 32
         and then Hex_Out (1 .. 32) =
           From_String ("d41d8cd98f00b204e9800998ecf8427e"),
         "RFC 1321 MD5 empty");

      To_Hex_Lower (M_ABC, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 32) =
           From_String ("900150983cd24fb0d6963f7d28e17f72"),
         "RFC 1321 MD5 abc");

      To_Hex_Lower (M_Dig, Hex_Out, Last, Status);
      Assert
        (Is_OK (Status)
         and then Hex_Out (1 .. 32) =
           From_String ("f96b697d7cb7938d525a2f31aaf161d0"),
         "RFC 1321 MD5 message digest");

      Base64_Encode (From_String ("foobar"), B64_Out, Last, Status);
      Assert (Is_OK (Status) and then Last = 8
              and then B64_Out (1 .. 8) = From_String ("Zm9vYmFy"),
              "RFC 4648 Base64 encode foobar");

      Base64_Encode (From_String ("f"), B64_Out, Last, Status);
      Assert (Is_OK (Status) and then Last = 4
              and then B64_Out (1 .. 4) = From_String ("Zg=="),
              "RFC 4648 Base64 encode f");

      Base64_Decode (From_String ("Zm9vYmFy"), Dec_Out, Last, Status);
      Assert (Is_OK (Status) and then Last = 6
              and then Dec_Out (1 .. 6) = From_String ("foobar"),
              "RFC 4648 Base64 decode foobar");

      Base64_Decode (From_String ("Zm9"), Dec_Out, Last, Status);
      Assert (Status.Error = Invalid_Base64, "Base64 bad length rejected");

      Base64_Decode (From_String ("ZB=="), Dec_Out, Last, Status);
      Assert (Status.Error = Invalid_Base64,
              "Base64 non-canonical pad bits rejected");

      Assert (Constant_Time_Equal (From_String ("abc"), From_String ("abc")),
              "Constant_Time_Equal match");
      Assert (not Constant_Time_Equal
                    (From_String ("abc"), From_String ("abd")),
              "Constant_Time_Equal mismatch");
   end Test_Crypto;

   procedure Test_Auth is
      State       : SCRAM_Client_State;
      Out_Buf     : Octet_Array (1 .. 512) := [others => 0];
      Last        : Byte_Count;
      Status      : Wire_Status;
      MD5_Out     : Octet_Array (1 .. 35) := [others => 0];
      SASL_Pay    : constant Octet_Array :=
        [0, 0, 0, 10]
        & From_String ("SCRAM-SHA-256-PLUS") & [0]
        & From_String ("SCRAM-SHA-256") & [0]
        & From_String ("OAUTHBEARER") & [0, 0];
      S1_Msg      : constant Octet_Array :=
        From_String
          ("r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,"
           & "s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096");
      Exp_Final   : constant Octet_Array :=
        From_String
          ("c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,"
           & "p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=");
      S2_Msg      : constant Octet_Array :=
        From_String ("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=");
      S2_Bad      : constant Octet_Array :=
        From_String ("v=0000000000000000000000000000000000000000000=");
      CB_Data     : constant Octet_Array (1 .. 32) := [others => 16#42#];
   begin
      Assert (Select_SASL_Mechanism (SASL_Pay, 5, True, True) =
              Mech_SCRAM_SHA_256_PLUS,
              "Select SASL PLUS when CB allowed");
      Assert (Select_SASL_Mechanism (SASL_Pay, 5, False, True) =
              Mech_SCRAM_SHA_256,
              "Select SASL SCRAM-SHA-256 when CB disallowed");

      --  Official RFC 7677 Section 3 SCRAM-SHA-256 test vector.
      SCRAM_Client_First_With_Encoded_Nonce
        (State, CB_None, From_String ("user"),
         From_String ("rOprNGfwEbeRWgbNEkqO"), Out_Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Out_Buf (1 .. Last) =
                From_String ("n,,n=user,r=rOprNGfwEbeRWgbNEkqO"),
              "RFC 7677 SCRAM client-first-message");

      SCRAM_Process_Server_First
        (State, S1_Msg, From_String ("pencil"), From_String (""),
         Out_Buf, Last, Status);
      Assert (Is_OK (Status) and then Out_Buf (1 .. Last) = Exp_Final,
              "RFC 7677 SCRAM client-final-message byte-for-byte");

      SCRAM_Verify_Server_Final (State, S2_Msg, Status);
      Assert (Is_OK (Status) and then State.Phase = SCRAM_Verified,
              "RFC 7677 SCRAM server-final-message verified");

      --  Tampered server verifier must fail.
      SCRAM_Client_First_With_Encoded_Nonce
        (State, CB_None, From_String ("user"),
         From_String ("rOprNGfwEbeRWgbNEkqO"), Out_Buf, Last, Status);
      SCRAM_Process_Server_First
        (State, S1_Msg, From_String ("pencil"), From_String (""),
         Out_Buf, Last, Status);
      SCRAM_Verify_Server_Final (State, S2_Bad, Status);
      Assert (Status.Error = SCRAM_Auth_Failed
              and then State.Phase = SCRAM_Failed,
              "Tampered SCRAM server signature rejected");

      --  Wrong client nonce prefix in server-first must fail.
      SCRAM_Client_First
        (State, CB_TLS_Server_End_Point, [1 .. 16 => 16#77#],
         Out_Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Out_Buf (1 .. 24) =
                From_String ("p=tls-server-end-point,,"),
              "SCRAM-SHA-256-PLUS GS2 header");
      SCRAM_Process_Server_First
        (State,
         From_String ("r=wrongprefix12345,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"),
         From_String ("pencil"), CB_Data, Out_Buf, Last, Status);
      Assert (Status.Error = SCRAM_Invalid_Nonce,
              "SCRAM mismatched nonce prefix rejected");

      --  OAUTHBEARER token and discovery encodings.
      Encode_OAUTHBEARER_Initial
        (From_String ("tok123"), True, Out_Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Out_Buf (1 .. Last) =
                From_String ("n,,") & [16#01#]
                & From_String ("auth=Bearer tok123") & [16#01#, 16#01#],
              "OAUTHBEARER token initial response");

      Encode_OAUTHBEARER_Initial
        (From_String (""), False, Out_Buf, Last, Status);
      Assert (Is_OK (Status)
              and then Out_Buf (1 .. Last) =
                From_String ("n,,") & [16#01#, 16#01#],
              "OAUTHBEARER discovery initial response");

      Encode_OAUTHBEARER_Initial
        ([Character'Pos ('a'), 10, Character'Pos ('b')], True,
         Out_Buf, Last, Status);
      Assert (Status.Error = Invalid_Token,
              "OAUTHBEARER rejects LF in bearer token");

      --  PostgreSQL MD5 password format.
      Compute_MD5_Password
        (From_String ("postgres"), From_String ("secret"),
         [1, 2, 3, 4], MD5_Out);
      Assert (MD5_Out (1 .. 3) = From_String ("md5"),
              "PG MD5 password prefix");
   end Test_Auth;

   procedure Test_Replication is
      Buf    : Octet_Array (1 .. 128) := [others => 0];
      Last   : Byte_Count;
      Status : Wire_Status;
      W_Pay  : Octet_Array (1 .. 30) := [others => 0];
      W_Msg  : WAL_Data_Message;
      K_Pay  : Octet_Array (1 .. 18) := [others => 0];
      K_Msg  : Primary_Keepalive_Message;
      S_Pay  : Octet_Array (1 .. 33) := [others => 0];
      S_Msg  : Primary_Status_Message;
   begin
      Encode_Standby_Status_Update
        ((Write_LSN       => 16#0100_0000#,
          Flush_LSN       => 16#00FF_0000#,
          Apply_LSN       => 16#00FE_0000#,
          Client_Time     => 123_456_789,
          Reply_Requested => True),
         Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 34
              and then Buf (1) = Repl_Tag_Standby_Status
              and then Buf (34) = 1,
              "Encode_Standby_Status_Update");

      Encode_Hot_Standby_Feedback
        ((Client_Time   => 987_654,
          Global_Xmin   => 100,
          Global_Epoch  => 1,
          Catalog_Xmin  => 90,
          Catalog_Epoch => 1),
         Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 25
              and then Buf (1) = Repl_Tag_Hot_Standby_Feedback,
              "Encode_Hot_Standby_Feedback");

      Encode_Request_Primary_Status (555_666, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 9
              and then Buf (1) = Repl_Tag_Request_Primary_Status,
              "Encode_Request_Primary_Status");

      W_Pay (1) := Repl_Tag_WAL_Data;
      Encode_UInt64 (W_Pay, 2, 16#1234_5678#);
      Encode_UInt64 (W_Pay, 10, 16#1234_9000#);
      Encode_Int64 (W_Pay, 18, 42_000);
      W_Pay (26 .. 30) := From_String ("HELLO");
      Decode_WAL_Data (W_Pay, W_Msg, Status);
      Assert (Is_OK (Status) and then W_Msg.Start_LSN = 16#1234_5678#
              and then W_Msg.Data.Length = 5,
              "Decode_WAL_Data");

      K_Pay (1) := Repl_Tag_Keepalive;
      Encode_UInt64 (K_Pay, 2, 16#ABCD#);
      Encode_Int64 (K_Pay, 10, 77_000);
      K_Pay (18) := 1;
      Decode_Primary_Keepalive (K_Pay, K_Msg, Status);
      Assert (Is_OK (Status) and then K_Msg.Reply_Requested
              and then K_Msg.Server_WAL_End = 16#ABCD#,
              "Decode_Primary_Keepalive");

      K_Pay (18) := 2;
      Decode_Primary_Keepalive (K_Pay, K_Msg, Status);
      Assert (Status.Error = Malformed_Payload,
              "Decode_Primary_Keepalive rejects reply=2");

      S_Pay (1) := Repl_Tag_Primary_Status;
      Encode_UInt64 (S_Pay, 2, 16#5555#);
      Encode_UInt64 (S_Pay, 10, 100);
      Encode_UInt64 (S_Pay, 18, 101);
      Encode_Int64 (S_Pay, 26, 88_000);
      Decode_Primary_Status_Update (S_Pay, S_Msg, Status);
      Assert (Is_OK (Status) and then S_Msg.Next_XID_Epoch = 101,
              "Decode_Primary_Status_Update");
   end Test_Replication;

   procedure Test_Session is
      S         : Session_State;
      Buf       : Octet_Array (1 .. 512) := [others => 0];
      Last      : Byte_Count;
      Status    : Wire_Status;
      Acc       : Boolean;
      BKD_32    : Octet_Array (1 .. 36) := [others => 16#7C#];
      BKD_4     : Octet_Array (1 .. 8) := [others => 16#3A#];
      Empty_Pay : constant Octet_Array (1 .. 0) := [others => 0];
      SASL_Pay  : constant Octet_Array :=
        [0, 0, 0, 10] & From_String ("SCRAM-SHA-256") & [0, 0];
      Neg_Pay   : constant Octet_Array :=
        [0, 3, 0, 0, 0, 0, 0, 1]
        & From_String ("_pq_.test_protocol_negotiation") & [0];
      Copy_Text : constant Octet_Array := [0, 0, 1, 0, 0];
      Err_Pay   : constant Octet_Array :=
        [Character'Pos ('S')] & From_String ("ERROR") & [0]
        & [Character'Pos ('C')] & From_String ("42000") & [0]
        & [Character'Pos ('M')] & From_String ("boom") & [0, 0];
   begin
      --  1. Full v3.2 TLS + SCRAM + Simple Query + CancelRequest + Terminate.
      Initialize (S);
      Begin_SSL_Request (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Awaiting_SSL,
              "Session Begin_SSL_Request");
      On_SSL_Response (S, [Character'Pos ('S')], Acc, Status);
      Assert (Is_OK (Status) and then Acc
              and then S.Phase = Phase_TLS_Handshake,
              "Session On_SSL_Response 'S'");
      Complete_Transport_Handshake (S, Status);
      Assert (Is_OK (Status) and then S.TLS_Active
              and then S.Phase = Phase_Initial,
              "Session Complete_Transport_Handshake");

      Send_Simple_Startup
        (S, From_String ("postgres"), From_String ("appdb"),
         From_String ("spark_pg"), Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Authenticating,
              "Session Send_Simple_Startup v3.2");

      On_Backend_Message (S, Msg_Authentication, SASL_Pay, Status);
      Assert (Is_OK (Status)
              and then S.Auth_State = Auth_State_Need_SASL_Initial,
              "Session AuthSASL");
      Send_SASL_Initial
        (S, From_String ("SCRAM-SHA-256"), From_String ("n,,n=,r=abc"),
         True, Buf, Last, Status);
      Assert (Is_OK (Status)
              and then S.Auth_State = Auth_State_Need_SASL_Continue,
              "Session Send_SASL_Initial");
      On_Backend_Message
        (S, Msg_Authentication,
         [0, 0, 0, 11] & From_String ("r=abcxyz,s=AAAA,i=4096"), Status);
      Assert (Is_OK (Status), "Session AuthSASLContinue");
      Send_SASL_Response (S, From_String ("c=biws,r=abcxyz,p=xyz"),
                          Buf, Last, Status);
      Assert (Is_OK (Status), "Session Send_SASL_Response");
      On_Backend_Message
        (S, Msg_Authentication,
         [0, 0, 0, 12] & From_String ("v=sig"), Status);
      Assert (Is_OK (Status)
              and then S.Auth_State = Auth_State_Expect_Ok_After_Final,
              "Session AuthSASLFinal");
      On_Backend_Message (S, Msg_Authentication, [0, 0, 0, 0], Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Backend_Starting,
              "Session AuthOk");

      On_Backend_Message
        (S, Msg_Parameter_Status,
         From_String ("server_version") & [0]
         & From_String ("18.1") & [0],
         Status);
      Assert (Is_OK (Status)
              and then Param_Equals (S.Params.Server_Version,
                                     From_String ("18.1")),
              "Session PG 18 server_version tracked");

      On_Backend_Message
        (S, Msg_Parameter_Status,
         From_String ("search_path") & [0]
         & From_String ("""$user"", public") & [0],
         Status);
      Assert (Is_OK (Status)
              and then Param_Equals (S.Params.Search_Path,
                                     From_String ("""$user"", public")),
              "Session PG 18 search_path tracked");

      Encode_Int32 (BKD_32, 1, 77_001);
      On_Backend_Message (S, Msg_Backend_Key_Data, BKD_32, Status);
      Assert (Is_OK (Status) and then S.Has_Backend_Key
              and then S.Backend_Key.Key_Length = 32,
              "Session v3.2 32-byte BackendKeyData");

      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Ready,
              "Session ReadyForQuery");

      Send_Simple_Query (S, From_String ("SELECT 1;"), Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Simple_Query,
              "Session Send_Simple_Query");
      Send_Cancel_Request (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 44,
              "Session out-of-band v3.2 CancelRequest");

      On_Backend_Message
        (S, Msg_Command_Complete, From_String ("SELECT 1") & [0], Status);
      Assert (Is_OK (Status), "Session CommandComplete");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Ready,
              "Session back to Ready");

      --  2. Extended Query Pipelining with 2 Syncs and mid-pipeline error.
      Send_Parse (S, From_String ("s1"), From_String ("SELECT 1/0"),
                  [1 .. 0 => 0], Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Extended_Query,
              "Pipeline Parse 1");
      Send_Sync (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Pending_Syncs = 1, "Pipeline Sync 1");
      Send_Parse (S, From_String ("s2"), From_String ("SELECT 2"),
                  [1 .. 0 => 0], Buf, Last, Status);
      Send_Sync (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Pending_Syncs = 2, "Pipeline Sync 2");

      On_Backend_Message (S, Msg_Error_Response, Err_Pay, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Extended_Query,
              "Pipeline ErrorResponse stays in Extended_Query");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);
      Assert (Is_OK (Status) and then S.Pending_Syncs = 1
              and then S.Phase = Phase_Extended_Query,
              "Pipeline 1st ReadyForQuery leaves Pending_Syncs=1");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);
      Assert (Is_OK (Status) and then S.Pending_Syncs = 0
              and then S.Phase = Phase_Ready,
              "Pipeline 2nd ReadyForQuery returns to Phase_Ready");

      --  3. COPY IN, COPY OUT with interspersed NoticeResponse, COPY BOTH.
      Send_Simple_Query
        (S, From_String ("COPY t FROM STDIN"), Buf, Last, Status);
      On_Backend_Message (S, Msg_Copy_In_Response, Copy_Text, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Copy_In, "Enter CopyIn");
      Send_Copy_Data (S, From_String ("row1"), Buf, Last, Status);
      Assert (Is_OK (Status), "Send_Copy_Data");
      Send_Copy_Done (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Simple_Query,
              "Exit CopyIn");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);

      --  COPY BOTH: client half-close first, then server half-close.
      Send_Simple_Query
        (S, From_String ("START_REPLICATION 0/0"), Buf, Last, Status);
      On_Backend_Message (S, Msg_Copy_Both_Response, Copy_Text, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Copy_Both,
              "Enter CopyBoth");
      On_Backend_Message (S, Msg_Notice_Response, Err_Pay, Status);
      Assert (Is_OK (Status), "Async NoticeResponse during CopyBoth");
      Send_Copy_Done (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Copy_Out,
              "CopyBoth client CopyDone -> CopyOut");
      On_Backend_Message (S, Msg_Copy_Done, Empty_Pay, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Simple_Query,
              "CopyBoth server CopyDone -> SimpleQuery");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);

      --  COPY BOTH: server half-close first, then client half-close.
      Send_Simple_Query
        (S, From_String ("START_REPLICATION 0/0"), Buf, Last, Status);
      On_Backend_Message (S, Msg_Copy_Both_Response, Copy_Text, Status);
      On_Backend_Message (S, Msg_Copy_Done, Empty_Pay, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Copy_In,
              "CopyBoth server CopyDone -> CopyIn");
      Send_Copy_Done (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Simple_Query,
              "CopyBoth client CopyDone -> SimpleQuery");
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);

      --  4. FunctionCall and Terminate.
      Send_Function_Call
        (S, OID_Int4, [1 .. 0 => Format_Text],
         [(Is_Null => True, Span => (First => 1, Length => 0))],
         Empty_Pay, Format_Text, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Function_Call,
              "Session FunctionCall");
      On_Backend_Message
        (S, Msg_Function_Call_Response, [255, 255, 255, 255], Status);
      On_Backend_Message
        (S, Msg_Ready_For_Query, [Character'Pos ('I')], Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Ready,
              "Session FunctionCall done");

      Send_Terminate (S, Buf, Last, Status);
      Assert (Is_OK (Status) and then S.Phase = Phase_Terminated,
              "Session Terminate");
      Send_Simple_Query (S, From_String ("SELECT 1;"), Buf, Last, Status);
      Assert (Status.Error = Protocol_State_Violation,
              "Query after Terminate rejected");

      --  5. SSL 'N' -> GSS 'N' -> Startup -> NegotiateProtocolVersion -> 3.0.
      Initialize (S);
      Begin_SSL_Request (S, Buf, Last, Status);
      On_SSL_Response (S, [Character'Pos ('N')], Acc, Status);
      Assert (Is_OK (Status) and then not Acc and then S.SSL_Rejected,
              "SSL 'N'");
      Begin_GSSENC_Request (S, Buf, Last, Status);
      On_GSSENC_Response (S, [Character'Pos ('N')], Acc, Status);
      Assert (Is_OK (Status) and then not Acc and then S.GSS_Rejected,
              "GSS 'N'");
      Send_Simple_Startup
        (S, From_String ("u"), From_String (""), From_String (""),
         Buf, Last, Status);
      On_Backend_Message
        (S, Msg_Negotiate_Protocol_Version, Neg_Pay, Status);
      Assert (Is_OK (Status) and then S.Protocol_Downgraded
              and then S.Negotiated_Version = Protocol_Version_3_0
              and then S.Rejected_Option_Count = 1,
              "Session NegotiateProtocolVersion downgrade to 3.0");
      On_Backend_Message (S, Msg_Authentication, [0, 0, 0, 0], Status);
      On_Backend_Message (S, Msg_Backend_Key_Data, BKD_32, Status);
      Assert (Status.Error = Invalid_Cancel_Key_Length,
              "Downgraded v3.0 rejects 32-byte BackendKeyData");
      Encode_Int32 (BKD_4, 1, 55);
      On_Backend_Message (S, Msg_Backend_Key_Data, BKD_4, Status);
      Assert (Is_OK (Status) and then S.Backend_Key.Key_Length = 4,
              "Downgraded v3.0 accepts 4-byte BackendKeyData");

      --  6. CVE-2021-23222 buffer stuffing sets Phase_Failed.
      Initialize (S);
      Begin_SSL_Request (S, Buf, Last, Status);
      On_SSL_Response (S, [Character'Pos ('S'), 0], Acc, Status);
      Assert (Status.Error = Buffer_Stuffing_Detected
              and then S.Phase = Phase_Failed,
              "Session CVE-2021-23222 enters Phase_Failed");
   end Test_Session;

begin
   Test_Types;
   Test_Codec;
   Test_Frontend;
   Test_Backend;
   Test_Crypto;
   Test_Auth;
   Test_Replication;
   Test_Session;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_PG_Wire;
