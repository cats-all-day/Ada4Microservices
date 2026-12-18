with Ada.Text_IO;
with Interfaces;
with JSON_Parser;
with JSON_Parser.Types;
with JSON_Parser.UTF8;
with JSON_Parser.Strings;
with JSON_Parser.Numbers;
with JSON_Parser.Reader;
with JSON_Parser.Document;
with JSONTestSuite_Runner;

procedure Test_JSON_Parser is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use JSON_Parser.Types;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Interfaces.IEEE_Float_64;
   use JSON_Parser.UTF8;
   use JSON_Parser.Strings;
   use JSON_Parser.Numbers;
   use JSON_Parser.Reader;
   use JSON_Parser.Document;

   procedure Assert (Condition : Boolean; Label : String);
   procedure Test_Types;
   procedure Test_UTF8;
   procedure Test_Strings;
   procedure Test_Numbers;
   procedure Test_Reader;
   procedure Test_Document;

   procedure Assert (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
         raise Program_Error with "Assertion failed: " & Label;
      end if;
   end Assert;

   procedure Test_Types is
      Data   : constant Octet_Array := From_String ("abc" & ASCII.LF & "de");
      Empty  : constant Octet_Array (1 .. 0) := [others => 0];
      Span1  : constant Byte_Span := (First => 2, Length => 3);
      Span2  : constant Byte_Span := (First => 5, Length => 3);
      Span0  : constant Byte_Span := (First => 1, Length => 0);
      Line   : Positive;
      Column : Positive;
   begin
      Assert (Data'Length = 6, "From_String length");
      Assert (To_String (Data) = "abc" & ASCII.LF & "de", "To_String match");
      Assert (From_String ("")'Length = 0, "Empty From_String");
      Assert (To_String (Empty) = "", "Empty To_String");

      Assert (Span_In_Bounds (Span1, Data), "Span1 in bounds");
      Assert (not Span_In_Bounds (Span2, Data), "Span2 out of bounds");
      Assert (Span_In_Bounds (Span0, Empty), "Zero-length span in bounds");

      Assert (Is_Whitespace (16#20#), "Space is whitespace");
      Assert (Is_Whitespace (16#09#), "Tab is whitespace");
      Assert (Is_Whitespace (16#0A#), "LF is whitespace");
      Assert (Is_Whitespace (16#0D#), "CR is whitespace");
      Assert (not Is_Whitespace (16#0B#), "VT is not JSON whitespace");
      Assert (not Is_Whitespace (16#0C#), "FF is not JSON whitespace");
      Assert (not Is_Whitespace (16#00#), "NUL is not JSON whitespace");

      Assert (Is_OK (Status_OK), "Status_OK is OK");
      Assert (not Is_OK (Make_Error (Error_Invalid_Number, 4)),
              "Make_Error not OK");
      Assert (Is_Pure_Integer ((Has_Minus => True, others => False)),
              "Pure integer flags");
      Assert (not Is_Pure_Integer ((Has_Fraction => True, others => False)),
              "Fractional not pure integer");

      Compute_Line_Column (Data, 0, Line, Column);
      Assert (Line = 1 and then Column = 1, "Offset 0 line/col");
      Compute_Line_Column (Data, 3, Line, Column);
      Assert (Line = 1 and then Column = 4, "Before LF line/col");
      Compute_Line_Column (Data, 4, Line, Column);
      Assert (Line = 2 and then Column = 1, "After LF line/col");
      Compute_Line_Column (Data, 6, Line, Column);
      Assert (Line = 2 and then Column = 3, "End of input line/col");
   end Test_Types;

   procedure Test_UTF8 is
      procedure Check_Round_Trip (CP : Code_Point; Expected_Len : Positive;
                                  Label : String);

      procedure Check_Round_Trip (CP : Code_Point; Expected_Len : Positive;
                                  Label : String)
      is
         Buf     : Octet_Array (1 .. 4) := [others => 0];
         Written : UTF8_Byte_Len;
         Decoded : Code_Point;
         Seq_Len : UTF8_Byte_Len;
         Valid   : Boolean;
      begin
         Encode_Code_Point (CP, Buf, 1, Written);
         Assert (Written = Expected_Len, Label & " encode len");
         Decode_Code_Point (Buf (1 .. Written), 1, Decoded, Seq_Len, Valid);
         Assert (Valid, Label & " decode valid");
         Assert (Seq_Len = Expected_Len, Label & " decode len");
         Assert (Decoded = CP, Label & " code point round-trip");
      end Check_Round_Trip;

      CP      : Code_Point;
      Seq_Len : UTF8_Byte_Len;
      Valid   : Boolean;
   begin
      --  Valid boundary code points
      Check_Round_Trip (16#0000#, 1, "U+0000");
      Check_Round_Trip (16#007F#, 1, "U+007F");
      Check_Round_Trip (16#0080#, 2, "U+0080");
      Check_Round_Trip (16#07FF#, 2, "U+07FF");
      Check_Round_Trip (16#0800#, 3, "U+0800");
      Check_Round_Trip (16#D7FF#, 3, "U+D7FF");
      Check_Round_Trip (16#E000#, 3, "U+E000");
      Check_Round_Trip (16#FFFF#, 3, "U+FFFF");
      Check_Round_Trip (16#10000#, 4, "U+10000");
      Check_Round_Trip (16#1D11E#, 4, "U+1D11E");
      Check_Round_Trip (16#10FFFF#, 4, "U+10FFFF");

      Assert (Combine_Surrogates (16#D834#, 16#DD1E#) = 16#1D11E#,
              "Combine G-clef surrogates");

      --  Valid multi-byte sequence
      Assert (Is_Valid_UTF8 ([16#41#, 16#C3#, 16#A9#, 16#E4#, 16#B8#, 16#AD#,
                              16#F0#, 16#9D#, 16#84#, 16#9E#]),
              "Valid mixed UTF-8");
      Assert (Is_Valid_UTF8 (From_String ("")), "Empty string valid UTF-8");

      --  Rejected sequences: overlongs, surrogates, > U+10FFFF, truncated
      Assert (not Is_Valid_UTF8 ([16#C0#, 16#80#]), "Overlong C0 80");
      Assert (not Is_Valid_UTF8 ([16#C1#, 16#BF#]), "Overlong C1 BF");
      Assert (not Is_Valid_UTF8 ([16#E0#, 16#80#, 16#AF#]), "Overlong E0 80");
      Assert (not Is_Valid_UTF8 ([16#ED#, 16#A0#, 16#80#]), "High surrogate");
      Assert (not Is_Valid_UTF8 ([16#ED#, 16#BF#, 16#BF#]), "Low surrogate");
      Assert (not Is_Valid_UTF8 ([16#F0#, 16#80#, 16#80#, 16#80#]),
              "Overlong F0");
      Assert (not Is_Valid_UTF8 ([16#F4#, 16#90#, 16#80#, 16#80#]),
              "Above U+10FFFF");
      Assert (not Is_Valid_UTF8 ([16#F5#, 16#80#, 16#80#, 16#80#]),
              "F5 invalid lead");
      Assert (not Is_Valid_UTF8 ([16#80#]), "Bare continuation byte");
      Assert (not Is_Valid_UTF8 ([16#C2#]), "Truncated 2-byte");
      Assert (not Is_Valid_UTF8 ([16#E2#, 16#82#]), "Truncated 3-byte");
      Assert (not Is_Valid_UTF8 ([16#F0#, 16#9D#, 16#84#]),
              "Truncated 4-byte");

      Decode_Code_Point ([16#ED#, 16#A0#, 16#80#], 1, CP, Seq_Len, Valid);
      Assert (not Valid and then Seq_Len = 1, "Invalid decode post");
   end Test_UTF8;

   procedure Test_Strings is
      procedure Expect_Valid_String
        (Raw           : Octet_Array;
         Expected_UTF8 : Octet_Array;
         Has_Esc       : Boolean;
         Label         : String);
      procedure Expect_Invalid_String
        (Raw          : Octet_Array;
         Expected_Err : Error_Kind;
         Label        : String);

      procedure Expect_Valid_String
        (Raw           : Octet_Array;
         Expected_UTF8 : Octet_Array;
         Has_Esc       : Boolean;
         Label         : String)
      is
         Info     : String_Token_Info;
         Next_Pos : Cursor_Index;
         Status   : Parse_Status;
         Out_Buf  : Octet_Array (1 .. Raw'Length + 4) := [others => 0];
         Written  : Byte_Count;
      begin
         Scan_String (Raw, Raw'First, Info, Next_Pos, Status);
         Assert (Is_OK (Status), Label & " scan OK");
         Assert (Info.Has_Escapes = Has_Esc, Label & " Has_Escapes");
         Assert (Info.Decoded_Length = Expected_UTF8'Length,
                 Label & " Decoded_Length");
         Assert (Next_Pos = Raw'Last + 1, Label & " Next_Pos");
         Assert (String_Equals_UTF8 (Raw, Info.Inner_Span, Expected_UTF8),
                 Label & " String_Equals_UTF8");

         Unescape_String (Raw, Info.Inner_Span, Out_Buf, Written, Status);
         Assert (Is_OK (Status), Label & " unescape OK");
         Assert (Written = Expected_UTF8'Length, Label & " written len");
         if Written > 0 then
            Assert (Out_Buf (1 .. Written) = Expected_UTF8,
                    Label & " unescaped bytes");
         end if;
      end Expect_Valid_String;

      procedure Expect_Invalid_String
        (Raw          : Octet_Array;
         Expected_Err : Error_Kind;
         Label        : String)
      is
         Info     : String_Token_Info;
         Next_Pos : Cursor_Index;
         Status   : Parse_Status;
      begin
         Scan_String (Raw, Raw'First, Info, Next_Pos, Status);
         Assert (Status.Error = Expected_Err, Label & " error kind");
         Assert (Next_Pos = Raw'First, Label & " Next_Pos unchanged");
      end Expect_Invalid_String;

      Info_A, Info_B : String_Token_Info;
      Next_A, Next_B : Cursor_Index;
      Stat_A, Stat_B : Parse_Status;
      Raw_A          : constant Octet_Array := From_String ("""a\\b""");
      Raw_B          : constant Octet_Array := From_String ("""a\u005Cb""");
      Raw_C          : constant Octet_Array :=
        From_String ("""\uD834\uDD1E""");
      Raw_D          : constant Octet_Array :=
        [16#22#, 16#F0#, 16#9D#, 16#84#, 16#9E#, 16#22#];
      Small_Buf      : Octet_Array (1 .. 2) := [others => 0];
      Written        : Byte_Count;
   begin
      --  Empty and plain ASCII strings
      Expect_Valid_String (From_String (""""""), From_String (""),
                           False, "Empty string");
      Expect_Valid_String (From_String ("""hello"""), From_String ("hello"),
                           False, "Plain ASCII");
      Expect_Valid_String ([16#22#, 16#7F#, 16#22#], [16#7F#],
                           False, "DEL 0x7F allowed unescaped");

      --  All 8 short escapes
      Expect_Valid_String
        (From_String ("""\""\\\/\b\f\n\r\t"""),
         [16#22#, 16#5C#, 16#2F#, 16#08#, 16#0C#, 16#0A#, 16#0D#, 16#09#],
         True, "All 8 short escapes");

      --  Unicode BMP escapes (upper & lower hex) and surrogate pairs
      Expect_Valid_String
        (From_String ("""\u00e9\u4E2D"""),
         [16#C3#, 16#A9#, 16#E4#, 16#B8#, 16#AD#],
         True, "BMP unicode escapes");
      Expect_Valid_String
        (From_String ("""\uD834\uDD1E"""),
         [16#F0#, 16#9D#, 16#84#, 16#9E#],
         True, "RFC 8259 G-clef surrogate pair");
      Expect_Valid_String
        (From_String ("""\ud83d\ude00"""),
         [16#F0#, 16#9F#, 16#98#, 16#80#],
         True, "Lowercase hex surrogate pair");

      --  Raw multi-byte UTF-8 inside string
      Expect_Valid_String
        (Raw_D, [16#F0#, 16#9D#, 16#84#, 16#9E#],
         False, "Raw UTF-8 4-byte char");

      --  RFC 8259 Section 8.3 string equality across escapes
      Scan_String (Raw_A, Raw_A'First, Info_A, Next_A, Stat_A);
      Scan_String (Raw_B, Raw_B'First, Info_B, Next_B, Stat_B);
      Assert (Is_OK (Stat_A) and then Is_OK (Stat_B), "Scan A and B");
      Assert (Strings_Equal (Raw_A, Info_A.Inner_Span,
                             Raw_B, Info_B.Inner_Span),
              "RFC 8259 8.3: a\\b equals a\u005Cb");
      Assert (String_Equals (Raw_B, Info_B.Inner_Span, "a\b"),
              "String_Equals convenience");

      Scan_String (Raw_C, Raw_C'First, Info_A, Next_A, Stat_A);
      Scan_String (Raw_D, Raw_D'First, Info_B, Next_B, Stat_B);
      Assert (Is_OK (Stat_A) and then Is_OK (Stat_B), "Scan C and D");
      Assert (Strings_Equal (Raw_C, Info_A.Inner_Span,
                             Raw_D, Info_B.Inner_Span),
              "Escaped surrogate pair equals raw UTF-8");

      --  Buffer too small on Unescape_String
      Unescape_String (Raw_D, Info_B.Inner_Span, Small_Buf, Written, Stat_B);
      Assert (Stat_B.Error = Error_Buffer_Too_Small and then Written = 0,
              "Unescape buffer too small");

      --  Unescaped control characters 0x00 .. 0x1F rejected
      for Ctrl in Octet range 16#00# .. 16#1F# loop
         Expect_Invalid_String ([16#22#, Ctrl, 16#22#],
                                Error_Unescaped_Control_Char,
                                "Unescaped control char");
      end loop;

      --  Invalid escapes & malformed unicode / surrogates
      Expect_Invalid_String (From_String ("""\a"""), Error_Invalid_Escape,
                             "Invalid escape \a");
      Expect_Invalid_String (From_String ("""\'"""), Error_Invalid_Escape,
                             "Invalid escape \'");
      Expect_Invalid_String (From_String ("""\x20"""), Error_Invalid_Escape,
                             "Invalid escape \x");
      Expect_Invalid_String (From_String ("""\0"""), Error_Invalid_Escape,
                             "Invalid escape \0");
      Expect_Invalid_String (From_String ("""\u12"""),
                             Error_Invalid_Unicode_Escape,
                             "Short \u12");
      Expect_Invalid_String (From_String ("""\u123G"""),
                             Error_Invalid_Unicode_Escape,
                             "Non-hex \u123G");
      Expect_Invalid_String (From_String ("""\uD800"""),
                             Error_Invalid_Surrogate,
                             "Lone high surrogate");
      Expect_Invalid_String (From_String ("""\uD800a"""),
                             Error_Invalid_Surrogate,
                             "High surrogate followed by char");
      Expect_Invalid_String (From_String ("""\uD800\u0041"""),
                             Error_Invalid_Surrogate,
                             "High surrogate followed by non-low");
      Expect_Invalid_String (From_String ("""\uDC00"""),
                             Error_Invalid_Surrogate,
                             "Lone low surrogate");
      Expect_Invalid_String (From_String ("""\uDD1E\uD834"""),
                             Error_Invalid_Surrogate,
                             "Reversed surrogate pair");
      Expect_Invalid_String (From_String ("""\uD800\u123G"""),
                             Error_Invalid_Unicode_Escape,
                             "High surrogate followed by bad hex");

      --  Invalid UTF-8 & unterminated strings
      Expect_Invalid_String ([16#22#, 16#FF#, 16#22#],
                             Error_Invalid_UTF8, "Invalid UTF-8 0xFF");
      Expect_Invalid_String ([16#22#, 16#ED#, 16#A0#, 16#80#, 16#22#],
                             Error_Invalid_UTF8, "Raw UTF-8 surrogate");
      Expect_Invalid_String (From_String ("""abc"), Error_Unexpected_EOF,
                             "Unterminated string");
      Expect_Invalid_String (From_String ("""abc\"), Error_Unexpected_EOF,
                             "Trailing backslash EOF");
      Expect_Invalid_String (From_String ("""\uD800"), Error_Unexpected_EOF,
                             "EOF after high surrogate");
   end Test_Strings;

   procedure Test_Numbers is
      procedure Expect_Scan_Valid
        (Text    : String;
         Minus   : Boolean;
         Frac    : Boolean;
         Exp     : Boolean;
         Label   : String);
      procedure Expect_Scan_Invalid (Text : String; Label : String);
      procedure Expect_Int64
        (Text     : String;
         Expected : Interfaces.Integer_64;
         Label    : String);
      procedure Expect_Int64_Err
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String);
      procedure Expect_UInt64
        (Text     : String;
         Expected : Interfaces.Unsigned_64;
         Label    : String);
      procedure Expect_UInt64_Err
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String);
      procedure Expect_Float64
        (Text     : String;
         Expected : Interfaces.IEEE_Float_64;
         Rel_Tol  : Interfaces.IEEE_Float_64;
         Label    : String);

      procedure Expect_Scan_Valid
        (Text    : String;
         Minus   : Boolean;
         Frac    : Boolean;
         Exp     : Boolean;
         Label   : String)
      is
         Data     : constant Octet_Array := From_String (Text);
         Info     : Number_Token_Info;
         Next_Pos : Cursor_Index;
         Status   : Parse_Status;
      begin
         Scan_Number (Data, Data'First, Info, Next_Pos, Status);
         Assert (Is_OK (Status), Label & " scan OK");
         Assert (Next_Pos = Data'Last + 1, Label & " full span");
         Assert (Info.Flags.Has_Minus = Minus, Label & " Has_Minus");
         Assert (Info.Flags.Has_Fraction = Frac, Label & " Has_Fraction");
         Assert (Info.Flags.Has_Exponent = Exp, Label & " Has_Exponent");
      end Expect_Scan_Valid;

      procedure Expect_Scan_Invalid (Text : String; Label : String) is
         Data     : constant Octet_Array := From_String (Text);
         Info     : Number_Token_Info;
         Next_Pos : Cursor_Index;
         Status   : Parse_Status;
      begin
         Scan_Number (Data, Data'First, Info, Next_Pos, Status);
         Assert (Status.Error = Error_Invalid_Number, Label & " invalid");
         Assert (Next_Pos = Data'First, Label & " Next_Pos unchanged");
      end Expect_Scan_Invalid;

      procedure Expect_Int64
        (Text     : String;
         Expected : Interfaces.Integer_64;
         Label    : String)
      is
         Data   : constant Octet_Array := From_String (Text);
         Val    : Interfaces.Integer_64;
         Status : Parse_Status;
      begin
         Parse_Int64
           (Data, (First => 1, Length => Data'Length), Val, Status);
         Assert (Is_OK (Status) and then Val = Expected, Label);
      end Expect_Int64;

      procedure Expect_Int64_Err
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String)
      is
         Data   : constant Octet_Array := From_String (Text);
         Val    : Interfaces.Integer_64;
         Status : Parse_Status;
      begin
         Parse_Int64
           (Data, (First => 1, Length => Data'Length), Val, Status);
         Assert (Status.Error = Expected_Err and then Val = 0, Label);
      end Expect_Int64_Err;

      procedure Expect_UInt64
        (Text     : String;
         Expected : Interfaces.Unsigned_64;
         Label    : String)
      is
         Data   : constant Octet_Array := From_String (Text);
         Val    : Interfaces.Unsigned_64;
         Status : Parse_Status;
      begin
         Parse_UInt64
           (Data, (First => 1, Length => Data'Length), Val, Status);
         Assert (Is_OK (Status) and then Val = Expected, Label);
      end Expect_UInt64;

      procedure Expect_UInt64_Err
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String)
      is
         Data   : constant Octet_Array := From_String (Text);
         Val    : Interfaces.Unsigned_64;
         Status : Parse_Status;
      begin
         Parse_UInt64
           (Data, (First => 1, Length => Data'Length), Val, Status);
         Assert (Status.Error = Expected_Err and then Val = 0, Label);
      end Expect_UInt64_Err;

      procedure Expect_Float64
        (Text     : String;
         Expected : Interfaces.IEEE_Float_64;
         Rel_Tol  : Interfaces.IEEE_Float_64;
         Label    : String)
      is
         Data   : constant Octet_Array := From_String (Text);
         Val    : Interfaces.IEEE_Float_64;
         Status : Parse_Status;
         Diff   : Interfaces.IEEE_Float_64;
      begin
         Parse_Float64
           (Data, (First => 1, Length => Data'Length), Val, Status);
         Assert (Is_OK (Status), Label & " float OK");
         if Expected = 0.0 then
            Assert (Val = 0.0, Label & " zero");
         else
            Diff := abs (Val - Expected);
            Assert (Diff <= abs Expected * Rel_Tol, Label & " float tol");
         end if;
      end Expect_Float64;

      F_Val  : Interfaces.IEEE_Float_64;
      F_Stat : Parse_Status;
      Ovf1   : constant Octet_Array := From_String ("1e309");
      Ovf2   : constant Octet_Array := From_String ("1e400");
      Ovf3   : constant Octet_Array := From_String ("1e9999999999999");
      Ovf4   : constant Octet_Array := From_String ("1.8e308");
   begin
      --  Valid RFC 8259 number grammar
      Expect_Scan_Valid ("0", False, False, False, "0");
      Expect_Scan_Valid ("-0", True, False, False, "-0");
      Expect_Scan_Valid ("1", False, False, False, "1");
      Expect_Scan_Valid ("1234567890", False, False, False, "1234567890");
      Expect_Scan_Valid ("-42", True, False, False, "-42");
      Expect_Scan_Valid ("0.0", False, True, False, "0.0");
      Expect_Scan_Valid ("0.123", False, True, False, "0.123");
      Expect_Scan_Valid ("3.14159", False, True, False, "3.14159");
      Expect_Scan_Valid ("1e0", False, False, True, "1e0");
      Expect_Scan_Valid ("1e00", False, False, True, "1e00");
      Expect_Scan_Valid ("1E+05", False, False, True, "1E+05");
      Expect_Scan_Valid ("1e-10", False, False, True, "1e-10");
      Expect_Scan_Valid ("-0.0e+0", True, True, True, "-0.0e+0");

      --  Invalid RFC 8259 number grammar
      Expect_Scan_Invalid ("00", "Leading zero 00");
      Expect_Scan_Invalid ("01", "Leading zero 01");
      Expect_Scan_Invalid ("-01", "Leading zero -01");
      Expect_Scan_Invalid ("+1", "Leading plus +1");
      Expect_Scan_Invalid ("-", "Bare minus");
      Expect_Scan_Invalid (".5", "Leading dot");
      Expect_Scan_Invalid ("-.5", "Minus dot");
      Expect_Scan_Invalid ("1.", "Trailing dot");
      Expect_Scan_Invalid ("1.e5", "Dot followed by e");
      Expect_Scan_Invalid ("1e", "Bare e");
      Expect_Scan_Invalid ("1e+", "Bare e+");
      Expect_Scan_Invalid ("1e-", "Bare e-");
      Expect_Scan_Invalid ("abc", "Non-digit");

      --  Int64 exact bounds and errors
      Expect_Int64 ("0", 0, "Int64 0");
      Expect_Int64 ("-0", 0, "Int64 -0");
      Expect_Int64 ("42", 42, "Int64 42");
      Expect_Int64 ("-42", -42, "Int64 -42");
      Expect_Int64 ("9223372036854775807", Interfaces.Integer_64'Last,
                    "Int64 max");
      Expect_Int64 ("-9223372036854775808", Interfaces.Integer_64'First,
                    "Int64 min");
      Expect_Int64_Err ("9223372036854775808", Error_Number_Out_Of_Range,
                        "Int64 max + 1");
      Expect_Int64_Err ("-9223372036854775809", Error_Number_Out_Of_Range,
                        "Int64 min - 1");
      Expect_Int64_Err ("1.0", Error_Type_Mismatch, "Int64 fraction");
      Expect_Int64_Err ("1e2", Error_Type_Mismatch, "Int64 exponent");

      --  UInt64 exact bounds and errors
      Expect_UInt64 ("0", 0, "UInt64 0");
      Expect_UInt64 ("18446744073709551615", Interfaces.Unsigned_64'Last,
                     "UInt64 max");
      Expect_UInt64_Err ("18446744073709551616", Error_Number_Out_Of_Range,
                         "UInt64 max + 1");
      Expect_UInt64_Err ("-1", Error_Number_Out_Of_Range, "UInt64 -1");
      Expect_UInt64_Err ("-0", Error_Number_Out_Of_Range, "UInt64 -0");
      Expect_UInt64_Err ("1.5", Error_Type_Mismatch, "UInt64 1.5");

      --  Float64 normal, negative zero, extreme finite, subnormal, underflow
      Expect_Float64 ("0.0", 0.0, 0.0, "Float64 0.0");
      Expect_Float64 ("-0.0", 0.0, 0.0, "Float64 -0.0");
      Expect_Float64 ("37.7668", 37.7668, 1.0E-14, "Float64 37.7668");
      Expect_Float64 ("-122.3959", -122.3959, 1.0E-14, "Float64 -122.3959");
      Expect_Float64 ("1e20", 1.0E20, 1.0E-14, "Float64 1e20");
      Expect_Float64 ("1e-20", 1.0E-20, 1.0E-14, "Float64 1e-20");
      Expect_Float64 ("1.797693134862315e308", 1.797693134862315E308,
                      1.0E-14, "Float64 near max");
      Parse_Float64
        (From_String ("5e-324"), (First => 1, Length => 6), F_Val, F_Stat);
      Assert (Is_OK (F_Stat) and then F_Val > 0.0 and then F_Val < 1.0E-307,
              "Float64 subnormal 5e-324");
      Expect_Float64 ("1e-400", 0.0, 0.0, "Float64 underflow to 0.0");

      --  Float64 sign check on -0.0
      Parse_Float64
        (From_String ("-0.0"), (First => 1, Length => 4), F_Val, F_Stat);
      Assert (Is_OK (F_Stat)
              and then Interfaces.IEEE_Float_64'Copy_Sign (1.0, F_Val) < 0.0,
              "Float64 -0.0 preserves negative sign");

      --  Float64 overflow errors
      Parse_Float64
        (Ovf1, (First => 1, Length => Ovf1'Length), F_Val, F_Stat);
      Assert (F_Stat.Error = Error_Number_Out_Of_Range, "Float64 1e309");
      Parse_Float64
        (Ovf2, (First => 1, Length => Ovf2'Length), F_Val, F_Stat);
      Assert (F_Stat.Error = Error_Number_Out_Of_Range, "Float64 1e400");
      Parse_Float64
        (Ovf3, (First => 1, Length => Ovf3'Length), F_Val, F_Stat);
      Assert (F_Stat.Error = Error_Number_Out_Of_Range,
              "Float64 huge exp");
      Parse_Float64
        (Ovf4, (First => 1, Length => Ovf4'Length), F_Val, F_Stat);
      Assert (F_Stat.Error = Error_Number_Out_Of_Range, "Float64 1.8e308");
   end Test_Numbers;

   RFC_Image_JSON : constant String :=
     "{" & ASCII.LF &
     "  ""Image"": {" & ASCII.LF &
     "      ""Width"":  800," & ASCII.LF &
     "      ""Height"": 600," & ASCII.LF &
     "      ""Title"":  ""View from 15th Floor""," & ASCII.LF &
     "      ""Thumbnail"": {" & ASCII.LF &
     "          ""Url"":    ""http://www.example.com/image/481989943""," &
     ASCII.LF &
     "          ""Height"": 125," & ASCII.LF &
     "          ""Width"":  100" & ASCII.LF &
     "      }," & ASCII.LF &
     "      ""Animated"" : false," & ASCII.LF &
     "      ""IDs"": [116, 943, 234, 38793]" & ASCII.LF &
     "    }" & ASCII.LF &
     "}";

   RFC_Geo_JSON : constant String :=
     "[" & ASCII.LF &
     "  {" & ASCII.LF &
     "     ""precision"": ""zip""," & ASCII.LF &
     "     ""Latitude"":  37.7668," & ASCII.LF &
     "     ""Longitude"": -122.3959," & ASCII.LF &
     "     ""Address"":   """"," & ASCII.LF &
     "     ""City"":      ""SAN FRANCISCO""," & ASCII.LF &
     "     ""State"":     ""CA""," & ASCII.LF &
     "     ""Zip"":       ""94107""," & ASCII.LF &
     "     ""Country"":   ""US""" & ASCII.LF &
     "  }," & ASCII.LF &
     "  {" & ASCII.LF &
     "     ""precision"": ""zip""," & ASCII.LF &
     "     ""Latitude"":  37.371991," & ASCII.LF &
     "     ""Longitude"": -122.026020," & ASCII.LF &
     "     ""Address"":   """"," & ASCII.LF &
     "     ""City"":      ""SUNNYVALE""," & ASCII.LF &
     "     ""State"":     ""CA""," & ASCII.LF &
     "     ""Zip"":       ""94085""," & ASCII.LF &
     "     ""Country"":   ""US""" & ASCII.LF &
     "  }" & ASCII.LF &
     "]";

   procedure Test_Reader is
      procedure Expect_Valid
        (Text    : String;
         Label   : String;
         Options : Parse_Options := Default_Options);
      procedure Expect_Invalid
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String;
         Options      : Parse_Options := Default_Options);

      procedure Expect_Valid
        (Text    : String;
         Label   : String;
         Options : Parse_Options := Default_Options)
      is
         Data   : constant Octet_Array := From_String (Text);
         Status : Parse_Status;
      begin
         Validate_JSON (Data, Status, Options);
         Assert (Is_OK (Status), Label);
      end Expect_Valid;

      procedure Expect_Invalid
        (Text         : String;
         Expected_Err : Error_Kind;
         Label        : String;
         Options      : Parse_Options := Default_Options)
      is
         Data   : constant Octet_Array := From_String (Text);
         Status : Parse_Status;
      begin
         Validate_JSON (Data, Status, Options);
         Assert (Status.Error = Expected_Err, Label);
      end Expect_Invalid;

      BOM_Data   : constant Octet_Array :=
        [16#EF#, 16#BB#, 16#BF#] & From_String ("{""ok"":true}");
      NBSP_Data  : constant Octet_Array :=
        [16#C2#, 16#A0#, 16#31#];
      WS_Data    : constant Octet_Array :=
        [16#20#, 16#09#, 16#0A#, 16#0D#, 16#34#, 16#32#, 16#0D#, 16#0A#];
      Stat       : Parse_Status;
      State      : Reader_State;
      Ev         : Token_Event;
      Deser_JSON : constant Octet_Array := From_String
        ("{""ignore"":{""nested"":[1,2,{""x"":true}]},""id"":99," &
         """skip_arr"":[true,null,""s""],""active"":true}");
      Got_ID     : Interfaces.Integer_64 := 0;
      Got_Active : Boolean := False;
      Depth_Opt  : constant Parse_Options :=
        (Max_Depth => 4, Allow_Leading_BOM => False);
   begin
      --  RFC 8259 Section 13 examples and top-level primitives
      Expect_Valid (RFC_Image_JSON, "RFC 8259 Image example");
      Expect_Valid (RFC_Geo_JSON, "RFC 8259 Geo array example");
      Expect_Valid ("""Hello world!""", "Top-level string");
      Expect_Valid ("42", "Top-level number");
      Expect_Valid ("true", "Top-level true");
      Expect_Valid ("false", "Top-level false");
      Expect_Valid ("null", "Top-level null");
      Expect_Valid ("[]", "Empty array");
      Expect_Valid ("{}", "Empty object");

      --  Whitespace strictness
      Validate_JSON (WS_Data, Stat);
      Assert (Is_OK (Stat), "Valid RFC 8259 whitespace");
      Expect_Invalid (ASCII.VT & "1", Error_Unexpected_Token,
                      "Reject vertical tab");
      Expect_Invalid (ASCII.FF & "1", Error_Unexpected_Token,
                      "Reject form feed");
      Validate_JSON (NBSP_Data, Stat);
      Assert (Stat.Error = Error_Unexpected_Token, "Reject UTF-8 NBSP");

      --  BOM handling
      Validate_JSON (BOM_Data, Stat, Default_Options);
      Assert (Stat.Error = Error_Unexpected_Token,
              "BOM rejected by default");
      Validate_JSON
        (BOM_Data, Stat, (Max_Depth => 64, Allow_Leading_BOM => True));
      Assert (Is_OK (Stat), "BOM accepted when Allow_Leading_BOM");

      --  Structural & literal rejections
      Expect_Invalid ("", Error_Empty_Input, "Empty input");
      Expect_Invalid ("   " & ASCII.LF & ASCII.HT, Error_Empty_Input,
                      "Whitespace only");
      Expect_Invalid ("true false", Error_Trailing_Data, "true false");
      Expect_Invalid ("1 2", Error_Trailing_Data, "1 2");
      Expect_Invalid ("{}[]", Error_Trailing_Data, "{}[]");
      Expect_Invalid ("truefalse", Error_Trailing_Data, "truefalse");
      Expect_Invalid ("123true", Error_Trailing_Data, "123true");
      Expect_Invalid ("[1 2]", Error_Expected_Comma_Or_End, "[1 2]");
      Expect_Invalid ("[1,]", Error_Unexpected_Token, "Array trailing comma");
      Expect_Invalid ("{""a"":1,}", Error_Expected_Object_Key,
                      "Object trailing comma");
      Expect_Invalid ("[,1]", Error_Unexpected_Token, "Array leading comma");
      Expect_Invalid ("{,""a"":1}", Error_Expected_Object_Key,
                      "Object leading comma");
      Expect_Invalid ("[1,,2]", Error_Unexpected_Token, "Double comma");
      Expect_Invalid ("{""a"" 1}", Error_Expected_Colon, "Missing colon");
      Expect_Invalid ("{""a"":}", Error_Unexpected_Token, "Missing value");
      Expect_Invalid ("{1:2}", Error_Expected_Object_Key, "Non-string key");
      Expect_Invalid ("[}", Error_Unexpected_Token, "Mismatched [}");
      Expect_Invalid ("{]", Error_Expected_Object_Key, "Mismatched {]");
      Expect_Invalid ("[[1]", Error_Unexpected_EOF, "Unclosed array");
      Expect_Invalid ("{""a"":1", Error_Unexpected_EOF, "Unclosed object");
      Expect_Invalid ("True", Error_Unexpected_Token, "Uppercase True");
      Expect_Invalid ("FALSE", Error_Unexpected_Token, "Uppercase FALSE");
      Expect_Invalid ("NULL", Error_Unexpected_Token, "Uppercase NULL");
      Expect_Invalid ("NaN", Error_Unexpected_Token, "NaN literal");
      Expect_Invalid ("Infinity", Error_Unexpected_Token, "Infinity literal");

      --  Depth limits
      Expect_Valid ("[[[[]]]]", "Exact Max_Depth 4", Depth_Opt);
      Expect_Invalid ("[[[[[]]]]]", Error_Max_Depth_Exceeded,
                      "Exceeds Max_Depth 4", Depth_Opt);

      --  Streaming struct deserialization with Skip_Value on unknown keys
      Initialize (State, Deser_JSON);
      Next_Event (Deser_JSON, State, Ev, Stat);
      Assert (Is_OK (Stat) and then Ev.Kind = Event_Start_Object,
              "Deser start object");
      loop
         Next_Event (Deser_JSON, State, Ev, Stat);
         Assert (Is_OK (Stat), "Deser key or end");
         exit when Ev.Kind = Event_End_Object;
         Assert (Ev.Kind = Event_Object_Key, "Deser expects key");
         if String_Equals (Deser_JSON, Ev.Span, "id") then
            Next_Event (Deser_JSON, State, Ev, Stat);
            Assert (Is_OK (Stat) and then Ev.Kind = Event_Number,
                    "Deser id number");
            Parse_Int64 (Deser_JSON, Ev.Span, Got_ID, Stat);
            Assert (Is_OK (Stat), "Deser parse id");
         elsif String_Equals (Deser_JSON, Ev.Span, "active") then
            Next_Event (Deser_JSON, State, Ev, Stat);
            Assert (Is_OK (Stat) and then Ev.Kind = Event_Bool,
                    "Deser active bool");
            Got_Active := Ev.Bool_Value;
         else
            Skip_Value (Deser_JSON, State, Stat);
            Assert (Is_OK (Stat), "Deser skip unknown field");
         end if;
      end loop;
      Next_Event (Deser_JSON, State, Ev, Stat);
      Assert (Is_OK (Stat) and then Ev.Kind = Event_End_Of_Document,
              "Deser EOF");
      Assert (Got_ID = 99 and then Got_Active,
              "Deser extracted expected values");
   end Test_Reader;

   procedure Test_Document is
      type Config_Record is record
         Port    : Interfaces.Integer_64   := 0;
         Ratio   : Interfaces.IEEE_Float_64 := 0.0;
         Enabled : Boolean                 := False;
         Host    : Octet_Array (1 .. 32)   := [others => 0];
         Host_Len : Byte_Count             := 0;
      end record;

      procedure Deserialize_Config
        (Doc    : Document;
         Cfg    : out Config_Record;
         OK     : out Boolean);

      procedure Deserialize_Config
        (Doc    : Document;
         Cfg    : out Config_Record;
         OK     : out Boolean)
      is
         R, N : Node_Index;
         Stat : Parse_Status;
      begin
         Cfg :=
           (Port     => 0,
            Ratio    => 0.0,
            Enabled  => False,
            Host     => [others => 0],
            Host_Len => 0);
         OK := False;
         if not Doc.Parsed or else Kind (Doc, Root (Doc)) /= Kind_Object then
            return;
         end if;
         R := Root (Doc);

         N := Find_Member (Doc, R, "port");
         if N = No_Node or else Kind (Doc, N) /= Kind_Number then
            return;
         end if;
         Get_Int64 (Doc, N, Cfg.Port, Stat);
         if not Is_OK (Stat) then
            return;
         end if;

         N := Find_Member (Doc, R, "ratio");
         if N = No_Node or else Kind (Doc, N) /= Kind_Number then
            return;
         end if;
         Get_Float64 (Doc, N, Cfg.Ratio, Stat);
         if not Is_OK (Stat) then
            return;
         end if;

         N := Find_Member (Doc, R, "enabled");
         if N = No_Node or else Kind (Doc, N) /= Kind_Bool then
            return;
         end if;
         Cfg.Enabled := Get_Bool (Doc, N);

         N := Find_Member (Doc, R, "host");
         if N = No_Node or else Kind (Doc, N) /= Kind_String then
            return;
         end if;
         Copy_String (Doc, N, Cfg.Host, Cfg.Host_Len, Stat);
         if not Is_OK (Stat) then
            return;
         end if;

         OK := True;
      end Deserialize_Config;

      Img_Data   : Octet_Array := From_String (RFC_Image_JSON);
      Img_Doc    : Document (Max_Nodes => 64, Max_Pool_Bytes => 512);
      Geo_Data   : constant Octet_Array := From_String (RFC_Geo_JSON);
      Geo_Doc    : Document (Max_Nodes => 64, Max_Pool_Bytes => 512);
      Esc_Data   : constant Octet_Array :=
        From_String ("{""a\\b"":10,""a\u005Cb"":20,""c"":30}");
      Esc_Doc    : Document (Max_Nodes => 16, Max_Pool_Bytes => 128);
      Tiny_N_Doc : Document (Max_Nodes => 2, Max_Pool_Bytes => 128);
      Tiny_P_Doc : Document (Max_Nodes => 16, Max_Pool_Bytes => 4);
      Cfg_Data   : constant Octet_Array := From_String
        ("{""enabled"":true,""host"":""api.local""," &
         """ratio"":0.75,""port"":8443}");
      Cfg_Doc    : Document (Max_Nodes => 16, Max_Pool_Bytes => 128);
      Cfg        : Config_Record;
      Cfg_OK     : Boolean;
      Stat       : Parse_Status;
      R, Img, Th : Node_Index;
      IDs, Elem  : Node_Index;
      I_Val      : Interfaces.Integer_64;
      F_Val      : Interfaces.IEEE_Float_64;
      Str_Buf    : Octet_Array (1 .. 64) := [others => 0];
      Written    : Byte_Count;
      Expected_IDs : constant array (0 .. 3) of Interfaces.Integer_64 :=
        [116, 943, 234, 38793];
   begin
      --  Parse RFC 8259 Image example, then zero Input (self-containment)
      Parse (Img_Data, Img_Doc, Stat);
      Assert (Is_OK (Stat) and then Img_Doc.Parsed, "Image DOM parse");
      Img_Data := [others => 0];

      R := Root (Img_Doc);
      Assert (Kind (Img_Doc, R) = Kind_Object, "Image root object");
      Assert (not Has_Duplicate_Keys (Img_Doc, R), "Image root unique keys");
      Img := Find_Member (Img_Doc, R, "Image");
      Assert (Img /= No_Node and then Kind (Img_Doc, Img) = Kind_Object,
              "Image member");
      Assert (Key_Equals (Img_Doc, Img, "Image"), "Key_Equals Image");

      Get_Int64 (Img_Doc, Find_Member (Img_Doc, Img, "Width"), I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 800, "Image Width = 800");
      Get_Int64 (Img_Doc, Find_Member (Img_Doc, Img, "Height"), I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 600, "Image Height = 600");
      Assert (String_Equals (Img_Doc, Find_Member (Img_Doc, Img, "Title"),
                             "View from 15th Floor"),
              "Image Title");
      Assert (not Get_Bool (Img_Doc, Find_Member (Img_Doc, Img, "Animated")),
              "Image Animated = false");

      Th := Find_Member (Img_Doc, Img, "Thumbnail");
      Assert (Th /= No_Node and then Kind (Img_Doc, Th) = Kind_Object,
              "Thumbnail object");
      Copy_String (Img_Doc, Find_Member (Img_Doc, Th, "Url"),
                   Str_Buf, Written, Stat);
      Assert (Is_OK (Stat)
              and then To_String (Str_Buf (1 .. Written)) =
                       "http://www.example.com/image/481989943",
              "Thumbnail Url");
      Get_Int64 (Img_Doc, Find_Member (Img_Doc, Th, "Height"), I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 125, "Thumbnail Height = 125");
      Get_Int64 (Img_Doc, Find_Member (Img_Doc, Th, "Width"), I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 100, "Thumbnail Width = 100");

      IDs := Find_Member (Img_Doc, Img, "IDs");
      Assert (IDs /= No_Node and then Child_Count (Img_Doc, IDs) = 4,
              "IDs array length 4");
      for K in 0 .. 3 loop
         Elem := Array_Element (Img_Doc, IDs, K);
         Assert (Elem /= No_Node, "IDs element exists");
         Get_Int64 (Img_Doc, Elem, I_Val, Stat);
         Assert (Is_OK (Stat) and then I_Val = Expected_IDs (K),
                 "IDs element value");
      end loop;
      Assert (Array_Element (Img_Doc, IDs, 4) = No_Node,
              "IDs out of bounds returns No_Node");

      --  Parse RFC 8259 Geo array example
      Parse (Geo_Data, Geo_Doc, Stat);
      Assert (Is_OK (Stat) and then Geo_Doc.Parsed, "Geo DOM parse");
      R := Root (Geo_Doc);
      Assert (Kind (Geo_Doc, R) = Kind_Array
              and then Child_Count (Geo_Doc, R) = 2,
              "Geo array len 2");
      Elem := Array_Element (Geo_Doc, R, 0);
      Assert (String_Equals (Geo_Doc, Find_Member (Geo_Doc, Elem, "City"),
                             "SAN FRANCISCO"),
              "Geo[0] City");
      Get_Float64 (Geo_Doc, Find_Member (Geo_Doc, Elem, "Latitude"),
                   F_Val, Stat);
      Assert (Is_OK (Stat) and then abs (F_Val - 37.7668) < 1.0E-12,
              "Geo[0] Latitude");
      Elem := Array_Element (Geo_Doc, R, 1);
      Assert (String_Equals (Geo_Doc, Find_Member (Geo_Doc, Elem, "Zip"),
                             "94085"),
              "Geo[1] Zip");
      Get_Float64 (Geo_Doc, Find_Member (Geo_Doc, Elem, "Longitude"),
                   F_Val, Stat);
      Assert (Is_OK (Stat) and then abs (F_Val - (-122.026020)) < 1.0E-12,
              "Geo[1] Longitude");

      --  Escaped key lookup & duplicate key semantics
      Parse (Esc_Data, Esc_Doc, Stat);
      Assert (Is_OK (Stat), "Escaped/duplicate DOM parse");
      R := Root (Esc_Doc);
      Assert (Has_Duplicate_Keys (Esc_Doc, R), "Duplicate keys detected");
      Get_Int64 (Esc_Doc, Find_Member (Esc_Doc, R, "a\b"), I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 20,
              "Find_Member returns last duplicate key");
      Get_Int64 (Esc_Doc, Find_First_Member (Esc_Doc, R, "a\b"),
                 I_Val, Stat);
      Assert (Is_OK (Stat) and then I_Val = 10,
              "Find_First_Member returns first duplicate key");

      --  Capacity exceeded errors
      Parse (From_String ("[1,2,3]"), Tiny_N_Doc, Stat);
      Assert (Stat.Error = Error_Node_Capacity_Exceeded
              and then not Tiny_N_Doc.Parsed,
              "Node capacity exceeded");
      Parse (From_String ("""hello"""), Tiny_P_Doc, Stat);
      Assert (Stat.Error = Error_String_Capacity_Exceeded
              and then not Tiny_P_Doc.Parsed,
              "Pool capacity exceeded");

      --  End-to-end Ada record deserialization (out-of-order fields)
      Parse (Cfg_Data, Cfg_Doc, Stat);
      Assert (Is_OK (Stat), "Config DOM parse");
      Deserialize_Config (Cfg_Doc, Cfg, Cfg_OK);
      Assert (Cfg_OK, "Deserialize_Config OK");
      Assert (Cfg.Port = 8443
              and then Cfg.Enabled
              and then abs (Cfg.Ratio - 0.75) < 1.0E-12
              and then To_String (Cfg.Host (1 .. Cfg.Host_Len)) = "api.local",
              "Deserialized config record values");
   end Test_Document;

begin
   Test_Types;
   Test_UTF8;
   Test_Strings;
   Test_Numbers;
   Test_Reader;
   Test_Document;
   JSONTestSuite_Runner.Run_All;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_JSON_Parser;
