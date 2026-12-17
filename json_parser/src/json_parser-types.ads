--  Core RFC 8259 JSON parser scalar types, spans, errors, and options.

with Interfaces;

package JSON_Parser.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   subtype Octet is Interfaces.Unsigned_8;

   --  Bounded index space covering JSON texts up to 16 MiB while ensuring
   --  overflow-free index arithmetic in SPARK proofs.
   Max_Input_Length : constant := 2**24;

   subtype Byte_Count is Natural range 0 .. Max_Input_Length;
   subtype Byte_Index is Positive range 1 .. Max_Input_Length;
   subtype Cursor_Index is Positive range 1 .. Max_Input_Length + 1;

   type Octet_Array is array (Byte_Index range <>) of Octet;

   type Byte_Span is record
      First  : Byte_Index := 1;
      Length : Byte_Count := 0;
   end record;

   function Span_In_Bounds
     (Span : Byte_Span;
      Data : Octet_Array) return Boolean
   is (Span.Length = 0
       or else
         (Span.First >= Data'First
          and then Span.First <= Data'Last
          and then Span.Length - 1 <= Data'Last - Span.First));

   --  RFC 8259 Section 1 & Section 3: Six JSON value kinds.
   type Value_Kind is
     (Kind_Null,
      Kind_Bool,
      Kind_Number,
      Kind_String,
      Kind_Array,
      Kind_Object);

   --  Structural metadata recorded when scanning RFC 8259 numbers.
   type Number_Flags is record
      Has_Minus    : Boolean := False;
      Has_Fraction : Boolean := False;
      Has_Exponent : Boolean := False;
   end record;

   function Is_Pure_Integer (Flags : Number_Flags) return Boolean is
     (not Flags.Has_Fraction and then not Flags.Has_Exponent);

   type Error_Kind is
     (No_Error,
      Error_Empty_Input,
      Error_Unexpected_Token,
      Error_Unexpected_EOF,
      Error_Trailing_Data,
      Error_Max_Depth_Exceeded,
      Error_Invalid_UTF8,
      Error_Unescaped_Control_Char,
      Error_Invalid_Escape,
      Error_Invalid_Unicode_Escape,
      Error_Invalid_Surrogate,
      Error_Invalid_Number,
      Error_Number_Out_Of_Range,
      Error_Invalid_Literal,
      Error_Expected_Colon,
      Error_Expected_Comma_Or_End,
      Error_Expected_Object_Key,
      Error_Node_Capacity_Exceeded,
      Error_String_Capacity_Exceeded,
      Error_Buffer_Too_Small,
      Error_Type_Mismatch);

   --  Flat non-discriminated status record to keep out-parameter proofs clean.
   type Parse_Status is record
      Error  : Error_Kind := No_Error;
      Offset : Byte_Count := 0;
   end record;

   function Status_OK return Parse_Status is
     ((Error => No_Error, Offset => 0));

   function Make_Error
     (Err    : Error_Kind;
      Offset : Byte_Count := 0) return Parse_Status
   is ((Error => Err, Offset => Offset))
     with Pre => Err /= No_Error;

   function Is_OK (Status : Parse_Status) return Boolean is
     (Status.Error = No_Error);

   Max_Allowed_Depth : constant := 128;
   subtype Depth_Limit is Positive range 1 .. Max_Allowed_Depth;
   subtype Nesting_Depth is Natural range 0 .. Max_Allowed_Depth;

   --  RFC 8259 Section 8.1 & 9: Configurable limits and optional BOM handling.
   type Parse_Options is record
      Max_Depth         : Depth_Limit := 64;
      Allow_Leading_BOM : Boolean     := False;
   end record;

   Default_Options : constant Parse_Options :=
     (Max_Depth         => 64,
      Allow_Leading_BOM => False);

   --  RFC 8259 Section 2: Only SP (0x20), HT (0x09), LF (0x0A), CR (0x0D).
   function Is_Whitespace (B : Octet) return Boolean is
     (B = 16#20#
      or else B = 16#09#
      or else B = 16#0A#
      or else B = 16#0D#);

   function From_String (S : String) return Octet_Array
     with Pre  => S'Length <= Max_Input_Length,
          Post => From_String'Result'First = 1
                  and then From_String'Result'Length = S'Length;

   function To_String (Data : Octet_Array) return String
     with Post => To_String'Result'First = 1
                  and then To_String'Result'Length = Data'Length;

   --  Compute 1-based line and column for a 0-based byte offset into Data.
   procedure Compute_Line_Column
     (Data   : Octet_Array;
      Offset : Byte_Count;
      Line   : out Positive;
      Column : out Positive)
     with Pre => Offset <= Data'Length;

end JSON_Parser.Types;
