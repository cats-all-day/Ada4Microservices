--  Unit tests for the PG_Wire SPARK Gold PostgreSQL Wire Protocol v3.2 crate.

with Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;

procedure Test_PG_Wire is
   use PG_Wire.Types;
   use PG_Wire.Codec;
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

begin
   Test_Types;
   Test_Codec;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_PG_Wire;
