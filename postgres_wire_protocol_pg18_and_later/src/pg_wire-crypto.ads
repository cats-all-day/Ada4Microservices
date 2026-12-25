--  Thin delegation layer re-exporting pure Ada/SPARK cryptographic primitives
--  from the standalone Crypto crate for PostgreSQL Wire Protocol v3.2 callers.

with Crypto.Types;
with Crypto.SHA256;
with Crypto.MD5;
with Crypto.Encoding;
with Crypto.Constant_Time;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Wire.Crypto
  with Pure, SPARK_Mode => On
is
   subtype SHA256_Digest is Standard.Crypto.Types.SHA256_Digest;
   subtype MD5_Digest is Standard.Crypto.Types.MD5_Digest;

   subtype SHA256_State_Words is Standard.Crypto.SHA256.SHA256_State_Words;
   subtype MD5_State_Words is Standard.Crypto.MD5.MD5_State_Words;
   subtype Hash_Block is Standard.Crypto.Types.Hash_Block;
   subtype Hash_Block_Count is Standard.Crypto.Types.Hash_Block_Count;
   subtype Hash_Buffered_Count is Standard.Crypto.Types.Hash_Buffered_Count;

   Max_Hash_Bytes : constant UInt64 := Standard.Crypto.Types.Max_Hash_Bytes;

   subtype SHA256_Context is Standard.Crypto.SHA256.SHA256_Context;

   procedure SHA256_Init (Ctx : out SHA256_Context)
     renames Standard.Crypto.SHA256.SHA256_Init;

   procedure SHA256_Update
     (Ctx  : in out SHA256_Context;
      Data : Octet_Array)
     renames Standard.Crypto.SHA256.SHA256_Update;

   procedure SHA256_Final
     (Ctx    : SHA256_Context;
      Digest : out SHA256_Digest)
     renames Standard.Crypto.SHA256.SHA256_Final;

   function SHA256 (Data : Octet_Array) return SHA256_Digest
     renames Standard.Crypto.SHA256.Digest;

   function HMAC_SHA256
     (Key  : Octet_Array;
      Data : Octet_Array) return SHA256_Digest
     renames Standard.Crypto.SHA256.HMAC_SHA256;

   function HMAC_SHA256_2
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array) return SHA256_Digest
     renames Standard.Crypto.SHA256.HMAC_SHA256_2;

   function HMAC_SHA256_5
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array;
      Part3 : Octet_Array;
      Part4 : Octet_Array;
      Part5 : Octet_Array) return SHA256_Digest
     renames Standard.Crypto.SHA256.HMAC_SHA256_5;

   Max_PBKDF2_Iterations : constant :=
     Standard.Crypto.SHA256.Max_PBKDF2_Iterations;
   subtype PBKDF2_Iterations is Standard.Crypto.SHA256.PBKDF2_Iterations;

   function PBKDF2_HMAC_SHA256
     (Password   : Octet_Array;
      Salt       : Octet_Array;
      Iterations : PBKDF2_Iterations) return SHA256_Digest
     renames Standard.Crypto.SHA256.PBKDF2_HMAC_SHA256;

   subtype MD5_Context is Standard.Crypto.MD5.MD5_Context;

   procedure MD5_Init (Ctx : out MD5_Context)
     renames Standard.Crypto.MD5.MD5_Init;

   procedure MD5_Update
     (Ctx  : in out MD5_Context;
      Data : Octet_Array)
     renames Standard.Crypto.MD5.MD5_Update;

   procedure MD5_Final
     (Ctx    : MD5_Context;
      Digest : out MD5_Digest)
     renames Standard.Crypto.MD5.MD5_Final;

   function MD5 (Data : Octet_Array) return MD5_Digest
     renames Standard.Crypto.MD5.Digest;

   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Data'Length <= Max_Buffer_Length / 2
          and then Last = 2 * Data'Length
          and then Output'Length >= Last
        else
          Last = 0);

   Max_Base64_Input_Length : constant Byte_Count :=
     Standard.Crypto.Encoding.Max_Base64_Input_Length;

   function Base64_Encoded_Length
     (Input_Len : Byte_Count) return Byte_Count
     renames Standard.Crypto.Encoding.Base64_Encoded_Length;

   procedure Base64_Encode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Always_Terminates,
          Post =>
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
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Last <= Output'Length
          and then Last <= Input'Length
        else
          Last = 0);

   function Constant_Time_Equal
     (A : Octet_Array;
      B : Octet_Array) return Boolean
     renames Standard.Crypto.Constant_Time.Constant_Time_Equal;

end PG_Wire.Crypto;
