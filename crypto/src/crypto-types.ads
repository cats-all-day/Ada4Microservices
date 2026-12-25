--  Core byte, integer, digest, and status types for Crypto.

with Interfaces;

package Crypto.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_64;

   subtype Octet is Interfaces.Unsigned_8;
   subtype UInt16 is Interfaces.Unsigned_16;
   subtype UInt32 is Interfaces.Unsigned_32;
   subtype UInt64 is Interfaces.Unsigned_64;

   --  Bounded index space covering buffers up to 16 MiB while ensuring
   --  overflow-free index arithmetic in SPARK proofs.
   Max_Buffer_Length : constant := 2**24;

   subtype Byte_Count is Natural range 0 .. Max_Buffer_Length;
   subtype Byte_Index is Positive range 1 .. Max_Buffer_Length;
   subtype Cursor_Index is Positive range 1 .. Max_Buffer_Length + 1;

   type Octet_Array is array (Byte_Index range <>) of Octet;

   subtype SHA256_Digest is Octet_Array (1 .. 32);
   subtype MD5_Digest is Octet_Array (1 .. 16);

   type Hash_Block is array (0 .. 63) of Octet;
   subtype Hash_Block_Count is Natural range 0 .. 64;
   subtype Hash_Buffered_Count is Natural range 0 .. 63;

   --  Upper bound ensuring Total_Bytes * 8 fits in UInt64 without overflow.
   Max_Hash_Bytes : constant UInt64 := 2**55;

   type Crypto_Status is
     (Status_OK,
      Status_Buffer_Too_Small,
      Status_Input_Too_Large,
      Status_Invalid_Base64);

   function Is_OK (S : Crypto_Status) return Boolean is
     (S = Status_OK);

end Crypto.Types;
