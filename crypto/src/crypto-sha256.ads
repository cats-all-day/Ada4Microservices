--  Pure Ada/SPARK SHA-256 (FIPS 180-4), HMAC-SHA-256 (RFC 2104), and
--  PBKDF2-HMAC-SHA-256 (RFC 2898 / RFC 5802).

with Interfaces;
with Crypto.Types; use Crypto.Types;

package Crypto.SHA256
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   type SHA256_State_Words is array (0 .. 7) of UInt32;

   --  Incremental SHA-256 context (FIPS 180-4).
   type SHA256_Context is record
      State       : SHA256_State_Words  := [others => 0];
      Buffer      : Hash_Block          := [others => 0];
      Buffered    : Hash_Buffered_Count := 0;
      Total_Bytes : UInt64              := 0;
   end record;

   procedure SHA256_Init (Ctx : out SHA256_Context)
     with Always_Terminates,
          Post => Ctx.Buffered = 0 and then Ctx.Total_Bytes = 0;

   procedure SHA256_Update
     (Ctx  : in out SHA256_Context;
      Data : Octet_Array)
     with Always_Terminates,
          Pre  => Ctx.Total_Bytes <= Max_Hash_Bytes
                  and then UInt64 (Data'Length) <=
                           Max_Hash_Bytes - Ctx.Total_Bytes,
          Post => Ctx.Total_Bytes =
                    Ctx.Total_Bytes'Old + UInt64 (Data'Length);

   procedure SHA256_Final
     (Ctx    : SHA256_Context;
      Digest : out SHA256_Digest)
     with Always_Terminates,
          Pre => Ctx.Total_Bytes <= Max_Hash_Bytes;

   function Digest (Data : Octet_Array) return SHA256_Digest;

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

end Crypto.SHA256;
