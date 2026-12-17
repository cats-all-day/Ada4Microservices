with Ada.Text_IO;
with Interfaces;
with JSON_Parser;
with JSON_Parser.Types;
with JSON_Parser.UTF8;
with JSON_Parser.Strings;

procedure Test_JSON_Parser is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use JSON_Parser.Types;
   use JSON_Parser.UTF8;
   use JSON_Parser.Strings;

   procedure Assert (Condition : Boolean; Label : String);
   procedure Test_Types;
   procedure Test_UTF8;
   procedure Test_Strings;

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

begin
   Test_Types;
   Test_UTF8;
   Test_Strings;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_JSON_Parser;
