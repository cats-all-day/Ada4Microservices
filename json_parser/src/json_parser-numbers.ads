--  RFC 8259 Section 6: JSON number scanning and Int64/UInt64/Float64 parsing.

with Interfaces;
with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Parser.Numbers
  with Pure, SPARK_Mode => On
is

   type Number_Token_Info is record
      Span  : Byte_Span := (First => 1, Length => 0);
      Flags : Number_Flags :=
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False);
   end record;

   --  Scan an RFC 8259 number starting at Data (Start_Pos).
   --  Grammar: [ minus ] int [ frac ] [ exp ]
   procedure Scan_Number
     (Data      : Octet_Array;
      Start_Pos : Byte_Index;
      Info      : out Number_Token_Info;
      Next_Pos  : out Cursor_Index;
      Status    : out Parse_Status)
     with Pre  => Start_Pos in Data'Range,
          Post => (if Is_OK (Status) then
                     Span_In_Bounds (Info.Span, Data)
                     and then Info.Span.First = Start_Pos
                     and then Info.Span.Length >= 1
                     and then Next_Pos > Start_Pos
                     and then Next_Pos <= Data'Last + 1
                     and then Next_Pos = Start_Pos + Info.Span.Length
                   else
                     Next_Pos = Start_Pos);

   --  Parse an exact signed 64-bit integer from a JSON number Span.
   --  Returns Error_Type_Mismatch for fractional or exponent numbers, and
   --  Error_Number_Out_Of_Range if outside Integer_64'Range.
   procedure Parse_Int64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.Integer_64;
      Status : out Parse_Status)
     with Pre => Span_In_Bounds (Span, Data);

   --  Parse an exact unsigned 64-bit integer from a JSON number Span.
   --  Returns Error_Type_Mismatch for fractional or exponent numbers, and
   --  Error_Number_Out_Of_Range for negative or > Unsigned_64'Last values.
   procedure Parse_UInt64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.Unsigned_64;
      Status : out Parse_Status)
     with Pre => Span_In_Bounds (Span, Data);

   --  Parse a finite IEEE 754 binary64 value from a JSON number Span.
   --  Returns Error_Number_Out_Of_Range on magnitude overflow
   --  (> binary64 max).
   procedure Parse_Float64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Parse_Status)
     with Pre => Span_In_Bounds (Span, Data);

end JSON_Parser.Numbers;
