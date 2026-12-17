--  RFC 8259 Sections 7 & 8: JSON string scanning, unescaping, and equality.

with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Parser.Strings
  with Pure, SPARK_Mode => On
is

   type String_Token_Info is record
      Inner_Span     : Byte_Span  := (First => 1, Length => 0);
      Has_Escapes    : Boolean    := False;
      Decoded_Length : Byte_Count := 0;
   end record;

   --  Scan a JSON string starting at Data (Start_Pos) = '"'.
   --  Validates UTF-8, rejects unescaped control characters (< 0x20),
   --  validates all RFC 8259 escape sequences and UTF-16 surrogate pairs.
   procedure Scan_String
     (Data      : Octet_Array;
      Start_Pos : Byte_Index;
      Info      : out String_Token_Info;
      Next_Pos  : out Cursor_Index;
      Status    : out Parse_Status)
     with Pre  => Start_Pos in Data'Range,
          Post => (if Is_OK (Status) then
                     Span_In_Bounds (Info.Inner_Span, Data)
                     and then Info.Decoded_Length <= Info.Inner_Span.Length
                     and then (if not Info.Has_Escapes then
                                 Info.Decoded_Length = Info.Inner_Span.Length)
                     and then Next_Pos > Start_Pos
                     and then Next_Pos <= Data'Last + 1
                   else
                     Next_Pos = Start_Pos);

   --  Decode Inner_Span (contents inside quotes) to UTF-8 bytes in Output.
   procedure Unescape_String
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Output     : out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Parse_Status)
     with Pre  => Span_In_Bounds (Inner_Span, Data)
                  and then Output'Length <= Max_Input_Length,
          Post => (if Is_OK (Status) then
                     Written <= Output'Length
                     and then Written <= Inner_Span.Length
                   else
                     Written = 0);

   --  RFC 8259 Section 8.3: Zero-allocation code-unit comparison of an
   --  unescaped UTF-8 byte sequence against a raw JSON Inner_Span.
   function String_Equals_UTF8
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Expected   : Octet_Array) return Boolean
     with Pre => Span_In_Bounds (Inner_Span, Data);

   function String_Equals
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Expected   : String) return Boolean
     with Pre => Span_In_Bounds (Inner_Span, Data)
                 and then Expected'Length <= Max_Input_Length;

   --  Zero-allocation comparison of two raw JSON Inner_Spans after unescaping.
   function Strings_Equal
     (Data_A : Octet_Array;
      Span_A : Byte_Span;
      Data_B : Octet_Array;
      Span_B : Byte_Span) return Boolean
     with Pre => Span_In_Bounds (Span_A, Data_A)
                 and then Span_In_Bounds (Span_B, Data_B);

end JSON_Parser.Strings;
