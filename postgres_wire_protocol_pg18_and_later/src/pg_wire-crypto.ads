--  Pure Ada/SPARK cryptographic primitives for PostgreSQL Wire Protocol v3.2
--  authentication (zero C bindings): SHA-256 (FIPS 180-4), HMAC-SHA-256
--  (RFC 2104), PBKDF2-HMAC-SHA-256 (RFC 2898 / RFC 5802), MD5 (RFC 1321),
--  Base64 (RFC 4648), lowercase hex, and constant-time equality.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Wire.Crypto
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   subtype SHA256_Digest is Octet_Array (1 .. 32);
   subtype MD5_Digest is Octet_Array (1 .. 16);

   type SHA256_State_Words is array (0 .. 7) of UInt32;
   type MD5_State_Words is array (0 .. 3) of UInt32;
   type Hash_Block is array (0 .. 63) of Octet;
   subtype Hash_Block_Count is Natural range 0 .. 64;
   subtype Hash_Buffered_Count is Natural range 0 .. 63;

   --  Upper bound ensuring Total_Bytes * 8 fits in UInt64 without overflow.
   Max_Hash_Bytes : constant UInt64 := 2**55;

   --  Incremental SHA-256 context (FIPS 180-4).
   type SHA256_Context is record
      State       : SHA256_State_Words  := [others => 0];
      Buffer      : Hash_Block          := [others => 0];
      Buffered    : Hash_Buffered_Count := 0;
      Total_Bytes : UInt64              := 0;
   end record;

   procedure SHA256_Init (Ctx : out SHA256_Context)
     with Post => Ctx.Buffered = 0 and then Ctx.Total_Bytes = 0;

   procedure SHA256_Update
     (Ctx  : in out SHA256_Context;
      Data : Octet_Array)
     with Pre  => Ctx.Total_Bytes <= Max_Hash_Bytes
                  and then UInt64 (Data'Length) <=
                           Max_Hash_Bytes - Ctx.Total_Bytes,
          Post => Ctx.Total_Bytes =
                    Ctx.Total_Bytes'Old + UInt64 (Data'Length);

   procedure SHA256_Final
     (Ctx    : SHA256_Context;
      Digest : out SHA256_Digest)
     with Pre => Ctx.Total_Bytes <= Max_Hash_Bytes;

   function SHA256 (Data : Octet_Array) return SHA256_Digest;

   --  HMAC-SHA-256 (RFC 2104).
   function HMAC_SHA256
     (Key  : Octet_Array;
      Data : Octet_Array) return SHA256_Digest;

   --  Two-part and five-part HMAC-SHA-256 avoiding large stack buffers.
   function HMAC_SHA256_2
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array) return SHA256_Digest
     with Pre => UInt64 (Part1'Length) + UInt64 (Part2'Length) <=
                 Max_Hash_Bytes - 64;

   function HMAC_SHA256_5
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array;
      Part3 : Octet_Array;
      Part4 : Octet_Array;
      Part5 : Octet_Array) return SHA256_Digest
     with Pre => UInt64 (Part1'Length) + UInt64 (Part2'Length)
                 + UInt64 (Part3'Length) + UInt64 (Part4'Length)
                 + UInt64 (Part5'Length) <= Max_Hash_Bytes - 64;

   --  PBKDF2-HMAC-SHA-256 (RFC 2898 / RFC 5802 Hi) for 32-byte key output.
   Max_PBKDF2_Iterations : constant := 1_000_000;
   subtype PBKDF2_Iterations is Positive range 1 .. Max_PBKDF2_Iterations;

   function PBKDF2_HMAC_SHA256
     (Password   : Octet_Array;
      Salt       : Octet_Array;
      Iterations : PBKDF2_Iterations) return SHA256_Digest
     with Pre => Salt'Length <= Max_Buffer_Length - 4;

   --  Incremental MD5 context (RFC 1321, for legacy PostgreSQL MD5 auth).
   type MD5_Context is record
      State       : MD5_State_Words     := [others => 0];
      Buffer      : Hash_Block          := [others => 0];
      Buffered    : Hash_Buffered_Count := 0;
      Total_Bytes : UInt64              := 0;
   end record;

   procedure MD5_Init (Ctx : out MD5_Context)
     with Post => Ctx.Buffered = 0 and then Ctx.Total_Bytes = 0;

   procedure MD5_Update
     (Ctx  : in out MD5_Context;
      Data : Octet_Array)
     with Pre  => Ctx.Total_Bytes <= Max_Hash_Bytes
                  and then UInt64 (Data'Length) <=
                           Max_Hash_Bytes - Ctx.Total_Bytes,
          Post => Ctx.Total_Bytes =
                    Ctx.Total_Bytes'Old + UInt64 (Data'Length);

   procedure MD5_Final
     (Ctx    : MD5_Context;
      Digest : out MD5_Digest)
     with Pre => Ctx.Total_Bytes <= Max_Hash_Bytes;

   function MD5 (Data : Octet_Array) return MD5_Digest;

   --  Lowercase hexadecimal encoding.
   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length <= Max_Buffer_Length / 2
          and then Last = 2 * Data'Length
          and then Output'Length >= Last
        else
          Last = 0);

   --  RFC 4648 Base64 encoding and strict decoding.
   Max_Base64_Input_Length : constant Byte_Count :=
     (Max_Buffer_Length / 4) * 3;

   function Base64_Encoded_Length
     (Input_Len : Byte_Count) return Byte_Count
   is (((Input_Len + 2) / 3) * 4)
     with Pre => Input_Len <= Max_Base64_Input_Length;

   procedure Base64_Encode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Input'Length <= Max_Base64_Input_Length
          and then Last = Base64_Encoded_Length (Input'Length)
          and then Output'Length >= Last
        else
          Last = 0);

   procedure Base64_Decode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last <= Output'Length
          and then Last <= Input'Length
        else
          Last = 0);

   --  Constant-time comparison over equal-length byte sequences.
   function Constant_Time_Equal
     (A : Octet_Array;
      B : Octet_Array) return Boolean
     with Post =>
       Constant_Time_Equal'Result =
         (A'Length = B'Length
          and then
            (for all I in 0 .. A'Length - 1 =>
               A (A'First + I) = B (B'First + I)));

end PG_Wire.Crypto;
