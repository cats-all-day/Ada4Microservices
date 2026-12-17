with Ada.Text_IO;
with Interfaces;
with JSON_Parser;
with JSON_Parser.Types;
with JSON_Parser.UTF8;

procedure Test_JSON_Parser is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use JSON_Parser.Types;
   use JSON_Parser.UTF8;

   procedure Assert (Condition : Boolean; Label : String);
   procedure Test_Types;
   procedure Test_UTF8;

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

begin
   Test_Types;
   Test_UTF8;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_JSON_Parser;
