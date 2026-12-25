--  Opaque URL-safe session token derivation (RFC 4648 Section 5 Base64URL,
--  unpadded), SHA-256 hashing, constant-time verification, lowercase hex
--  formatting, and explicit zeroization.

with Interfaces;
with Crypto.Types;
with Crypto.SHA256;
with Crypto.Constant_Time;
with App_Session_Management.Types; use App_Session_Management.Types;

package App_Session_Management.Tokens
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Crypto.Types.Octet_Array;

   subtype Entropy_Bytes is
     Crypto.Types.Octet_Array (1 .. Token_Entropy_Bytes);

   function Is_Base64URL_Byte (B : Crypto.Types.Octet) return Boolean is
     ((B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else (B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9'))
      or else B = Character'Pos ('-')
      or else B = Character'Pos ('_'));

   function Is_Valid_Token (Token : Bounded_Token) return Boolean is
     (Token.Length = Token_Text_Length
      and then
        (for all I in 1 .. Token_Text_Length =>
           Is_Base64URL_Byte (Token.Data (I))));

   function Is_All_Zero_Entropy (E : Entropy_Bytes) return Boolean is
     (for all I in E'Range => E (I) = 0);

   --  Derives a 43-character unpadded Base64URL opaque token from 32 caller-
   --  supplied CSPRNG bytes and computes its SHA-256 digest. Rejects all-zero
   --  entropy to catch uninitialized caller buffers.
   procedure Derive_Token
     (Entropy : Entropy_Bytes;
      Token   : out Bounded_Token;
      Hash    : out Token_Hash;
      Status  : out Session_Status)
     with Post =>
       (Status = Status_OK) = (not Is_All_Zero_Entropy (Entropy))
       and then
         (if Status = Status_OK then
            Is_Valid_Token (Token)
            and then
              Crypto.Constant_Time.Constant_Time_Equal
                (Hash,
                 Crypto.SHA256.Digest (Token.Data (1 .. Token.Length)))
          else
            Token.Length = 0
            and then Hash = Zero_Hash);

   --  Validates token syntax and computes its SHA-256 digest.
   procedure Hash_Token
     (Raw_Token : Bounded_Token;
      Hash      : out Token_Hash;
      Status    : out Session_Status)
     with Post =>
       (Status = Status_OK) = Is_Valid_Token (Raw_Token)
       and then
         (if Status = Status_OK then
            Crypto.Constant_Time.Constant_Time_Equal
              (Hash,
               Crypto.SHA256.Digest
                 (Raw_Token.Data (1 .. Raw_Token.Length)))
          else
            Hash = Zero_Hash);

   --  Constant-time digest comparison delegating to Crypto.Constant_Time.
   function Hashes_Equal
     (Left  : Token_Hash;
      Right : Token_Hash) return Boolean
   is (Crypto.Constant_Time.Constant_Time_Equal (Left, Right))
     with Post => Hashes_Equal'Result = (Left = Right);

   --  Validates Raw_Token syntax and verifies SHA256(Raw_Token) matches
   --  Expected_Hash using constant-time comparison.
   function Verify_Token_Hash
     (Raw_Token     : Bounded_Token;
      Expected_Hash : Token_Hash) return Boolean
     with Post =>
       Verify_Token_Hash'Result =
         (Is_Valid_Token (Raw_Token)
          and then
            Crypto.SHA256.Digest
              (Raw_Token.Data (1 .. Raw_Token.Length)) = Expected_Hash);

   --  Formats a 32-byte SHA-256 token hash as 64 lowercase hex ASCII bytes.
   procedure Hash_To_Hex
     (Hash : Token_Hash;
      Hex  : out Token_Hash_Hex);

   --  Explicitly clears sensitive token and entropy buffers.
   procedure Zeroize_Token (Token : in out Bounded_Token)
     with Post => Token.Length = 0
                  and then (for all I in Token.Data'Range =>
                              Token.Data (I) = 0);

   procedure Zeroize_Entropy (Entropy : in out Entropy_Bytes)
     with Post => (for all I in Entropy'Range => Entropy (I) = 0);

end App_Session_Management.Tokens;
