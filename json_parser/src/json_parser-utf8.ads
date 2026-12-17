--  Strict RFC 3629 UTF-8 decoder, encoder, and validator for RFC 8259 JSON.

with Interfaces;
with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Parser.UTF8
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   subtype Code_Point is Interfaces.Unsigned_32 range 0 .. 16#10FFFF#;
   subtype UTF8_Byte_Len is Positive range 1 .. 4;

   function Is_High_Surrogate (CP : Code_Point) return Boolean is
     (CP in 16#D800# .. 16#DBFF#);

   function Is_Low_Surrogate (CP : Code_Point) return Boolean is
     (CP in 16#DC00# .. 16#DFFF#);

   function Is_Surrogate (CP : Code_Point) return Boolean is
     (CP in 16#D800# .. 16#DFFF#);

   function Is_Scalar_Value (CP : Code_Point) return Boolean is
     (not Is_Surrogate (CP));

   function UTF8_Encoded_Length (CP : Code_Point) return UTF8_Byte_Len
   is (if CP <= 16#7F# then 1
       elsif CP <= 16#7FF# then 2
       elsif CP <= 16#FFFF# then 3
       else 4)
     with Pre => Is_Scalar_Value (CP);

   function Combine_Surrogates
     (High : Code_Point;
      Low  : Code_Point) return Code_Point
   is (16#10000# + (High - 16#D800#) * 16#400# + (Low - 16#DC00#))
     with Pre  => Is_High_Surrogate (High) and then Is_Low_Surrogate (Low),
          Post => Combine_Surrogates'Result in 16#10000# .. 16#10FFFF#
                  and then Is_Scalar_Value (Combine_Surrogates'Result);

   --  Decode one RFC 3629 UTF-8 scalar value starting at Data (Pos).
   procedure Decode_Code_Point
     (Data    : Octet_Array;
      Pos     : Byte_Index;
      CP      : out Code_Point;
      Seq_Len : out UTF8_Byte_Len;
      Valid   : out Boolean)
     with Pre  => Pos in Data'Range,
          Post => (if Valid then
                     Is_Scalar_Value (CP)
                     and then Seq_Len - 1 <= Data'Last - Pos
                     and then Seq_Len = UTF8_Encoded_Length (CP)
                   else
                     Seq_Len = 1);

   --  Encode a Unicode scalar value into UTF-8 at Output (Pos .. Pos + Written
   --  - 1) with frame preservation for all other indices.
   procedure Encode_Code_Point
     (CP      : Code_Point;
      Output  : in out Octet_Array;
      Pos     : Byte_Index;
      Written : out UTF8_Byte_Len)
     with Pre  => Is_Scalar_Value (CP)
                  and then Pos in Output'Range
                  and then UTF8_Encoded_Length (CP) - 1 <= Output'Last - Pos,
          Post => Written = UTF8_Encoded_Length (CP)
                  and then Written - 1 <= Output'Last - Pos
                  and then (for all K in Output'Range =>
                              (if K < Pos or else K > Pos + (Written - 1) then
                                 Output (K) = Output'Old (K)));

   function Is_Valid_UTF8 (Data : Octet_Array) return Boolean;

end JSON_Parser.UTF8;
