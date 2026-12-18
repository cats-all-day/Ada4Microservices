--  Network-byte-order integer codecs, C-string codecs, and PostgreSQL frame
--  header inspection helpers.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Wire.Codec
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;

   Max_Frame_Payload : constant Byte_Count := Max_Buffer_Length - 5;

   --  Two's-complement conversions between signed and unsigned integers
   --  without Unchecked_Conversion.
   function Int16_To_UInt16 (V : Int16) return UInt16 is
     (if V >= 0 then UInt16 (V) else UInt16 (Int32 (V) + 65_536))
     with Post =>
       (if V >= 0 then
          Int16_To_UInt16'Result <= 32_767
          and then Int16 (Int16_To_UInt16'Result) = V
        else
          Int16_To_UInt16'Result > 32_767
          and then Int16 (Int32 (Int16_To_UInt16'Result) - 65_536) = V);

   function UInt16_To_Int16 (U : UInt16) return Int16 is
     (if U <= 32_767 then Int16 (U) else Int16 (Int32 (U) - 65_536))
     with Post => Int16_To_UInt16 (UInt16_To_Int16'Result) = U;

   function Int32_To_UInt32 (V : Int32) return UInt32 is
     (if V >= 0 then UInt32 (V)
      else UInt32 (Int64 (V) + 4_294_967_296))
     with Post =>
       (if V >= 0 then
          Int32_To_UInt32'Result <= 2_147_483_647
          and then Int32 (Int32_To_UInt32'Result) = V
        else
          Int32_To_UInt32'Result > 2_147_483_647
          and then Int32 (Int64 (Int32_To_UInt32'Result) - 4_294_967_296) =
                     V);

   function UInt32_To_Int32 (U : UInt32) return Int32 is
     (if U <= 2_147_483_647 then Int32 (U)
      else Int32 (Int64 (U) - 4_294_967_296))
     with Post => Int32_To_UInt32 (UInt32_To_Int32'Result) = U;

   function Int64_To_UInt64 (V : Int64) return UInt64 is
     (if V >= 0 then UInt64 (V)
      else UInt64'Last - UInt64 (-(V + 1)))
     with Post =>
       (if V >= 0 then
          Int64_To_UInt64'Result = UInt64 (V)
          and then Int64_To_UInt64'Result <= 16#7FFF_FFFF_FFFF_FFFF#
          and then Int64 (Int64_To_UInt64'Result) = V
        elsif V = Int64'First then
          Int64_To_UInt64'Result = 16#8000_0000_0000_0000#
        else
          Int64_To_UInt64'Result = UInt64'Last - UInt64 (-(V + 1))
          and then Int64_To_UInt64'Result > 16#8000_0000_0000_0000#
          and then -Int64 (UInt64'Last - Int64_To_UInt64'Result) - 1 = V);

   function UInt64_To_Int64 (U : UInt64) return Int64
     with Post =>
       Int64_To_UInt64 (UInt64_To_Int64'Result) = U
       and then
         (if U <= 16#7FFF_FFFF_FFFF_FFFF# then
            UInt64_To_Int64'Result = Int64 (U)
          elsif U = 16#8000_0000_0000_0000# then
            UInt64_To_Int64'Result = Int64'First
          else
            UInt64_To_Int64'Result = -Int64 (UInt64'Last - U) - 1);

   --  Big-endian 16-bit codecs.
   function Decode_UInt16
     (Buf    : Octet_Array;
      Offset : Byte_Index) return UInt16
   is
     (Interfaces.Shift_Left (UInt16 (Buf (Offset)), 8)
      or UInt16 (Buf (Offset + 1)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 1;

   procedure Encode_UInt16
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt16)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 1,
          Post => Decode_UInt16 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 1 then
                          Buf (K) = Buf'Old (K)));

   function Decode_Int16
     (Buf    : Octet_Array;
      Offset : Byte_Index) return Int16
   is (UInt16_To_Int16 (Decode_UInt16 (Buf, Offset)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 1;

   procedure Encode_Int16
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int16)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 1,
          Post => Decode_Int16 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 1 then
                          Buf (K) = Buf'Old (K)));

   --  Big-endian 32-bit codecs.
   function Decode_UInt32
     (Buf    : Octet_Array;
      Offset : Byte_Index) return UInt32
   is
     (Interfaces.Shift_Left (UInt32 (Buf (Offset)), 24)
      or Interfaces.Shift_Left (UInt32 (Buf (Offset + 1)), 16)
      or Interfaces.Shift_Left (UInt32 (Buf (Offset + 2)), 8)
      or UInt32 (Buf (Offset + 3)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 3;

   procedure Encode_UInt32
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt32)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 3,
          Post => Decode_UInt32 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 3 then
                          Buf (K) = Buf'Old (K)));

   function Decode_Int32
     (Buf    : Octet_Array;
      Offset : Byte_Index) return Int32
   is (UInt32_To_Int32 (Decode_UInt32 (Buf, Offset)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 3;

   procedure Encode_Int32
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int32)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 3,
          Post => Decode_Int32 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 3 then
                          Buf (K) = Buf'Old (K)));

   --  Big-endian 64-bit codecs.
   function Decode_UInt64
     (Buf    : Octet_Array;
      Offset : Byte_Index) return UInt64
   is
     (Interfaces.Shift_Left (UInt64 (Buf (Offset)), 56)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 1)), 48)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 2)), 40)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 3)), 32)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 4)), 24)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 5)), 16)
      or Interfaces.Shift_Left (UInt64 (Buf (Offset + 6)), 8)
      or UInt64 (Buf (Offset + 7)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 7;

   procedure Encode_UInt64
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt64)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 7,
          Post => Decode_UInt64 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 7 then
                          Buf (K) = Buf'Old (K)));

   function Decode_Int64
     (Buf    : Octet_Array;
      Offset : Byte_Index) return Int64
   is (UInt64_To_Int64 (Decode_UInt64 (Buf, Offset)))
     with Pre => Offset >= Buf'First
                 and then Offset <= Buf'Last
                 and then Buf'Last - Offset >= 7;

   procedure Encode_Int64
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int64)
     with Pre  => Offset >= Buf'First
                  and then Offset <= Buf'Last
                  and then Buf'Last - Offset >= 7,
          Post => Decode_Int64 (Buf, Offset) = Value
                  and then
                    (for all K in Buf'Range =>
                       (if K < Offset or else K > Offset + 7 then
                          Buf (K) = Buf'Old (K)));

   --  Null-terminated string helpers.
   function Has_Embedded_Null (Data : Octet_Array) return Boolean
     with Post =>
       Has_Embedded_Null'Result =
         (for some I in Data'Range => Data (I) = 0);

   procedure Encode_CString
     (Value  : Octet_Array;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Offset >= Output'First
                  and then Offset <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               not Has_Embedded_Null (Value)
               and then Offset <= Output'Last
               and then Output'Last - Offset >= Value'Length
               and then Next = Offset + Value'Length + 1
               and then Next <= Output'Last + 1
               and then Output (Offset + Value'Length) = 0
               and then
                 (for all K in 0 .. Value'Length - 1 =>
                    Output (Offset + K) = Value (Value'First + K))
               and then
                 (for all K in Output'Range =>
                    (if K < Offset or else K > Offset + Value'Length then
                       Output (K) = Output'Old (K))));

   procedure Decode_CString
     (Payload : Octet_Array;
      Offset  : Cursor_Index;
      Span    : out Byte_Span;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Offset >= Payload'First
                     and then Offset <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Payload'Length > 0
               and then Offset <= Payload'Last
               and then Span_In_Bounds (Span, Payload)
               and then Span.First = Offset
               and then Span.Length <= Payload'Last - Offset
               and then Next = Offset + Span.Length + 1
               and then Next <= Payload'Last + 1
               and then Payload (Offset + Span.Length) = 0
               and then
                 (for all K in 0 .. Span.Length - 1 =>
                    Payload (Span.First + K) /= 0));

   --  Typed message header (1-byte Tag + 4-byte Int32 Length).
   type Message_Header is record
      Tag            : Octet      := 0;
      Wire_Length    : Int32      := 4;
      Payload_Length : Byte_Count := 0;
      Total_Size     : Byte_Count := 5;
   end record;

   procedure Inspect_Typed_Frame
     (Data   : Octet_Array;
      Header : out Message_Header;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Header.Wire_Length >= 4
          and then Header.Payload_Length <= Max_Frame_Payload
          and then Header.Total_Size = 5 + Header.Payload_Length
          and then Data'Length >= Header.Total_Size);

   --  Frameless startup/SSL/GSS/Cancel packet header (4-byte Int32 Length).
   type Startup_Frame_Info is record
      Wire_Length    : Int32      := 8;
      Payload_Length : Byte_Count := 4;
      Total_Size     : Byte_Count := 8;
   end record;

   procedure Inspect_Startup_Frame
     (Data   : Octet_Array;
      Info   : out Startup_Frame_Info;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Info.Wire_Length >= 8
          and then Info.Total_Size >= 8
          and then Info.Payload_Length = Info.Total_Size - 4
          and then Data'Length >= Info.Total_Size);

   procedure Write_Typed_Header
     (Output         : in out Octet_Array;
      Offset         : Byte_Index;
      Tag            : Octet;
      Payload_Length : Byte_Count)
     with Pre => Offset >= Output'First
                 and then Offset <= Output'Last
                 and then Output'Last - Offset >= 4
                 and then Payload_Length <= Max_Frame_Payload,
          Post => Output (Offset) = Tag
                  and then Decode_Int32 (Output, Offset + 1) =
                           Int32 (Payload_Length + 4)
                  and then
                    (for all K in Output'Range =>
                       (if K < Offset or else K > Offset + 4 then
                          Output (K) = Output'Old (K)));

end PG_Wire.Codec;
