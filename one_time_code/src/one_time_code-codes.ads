--  Challenge ID generation (RFC 9562 UUIDv4), unbiased 6-digit numeric OTP
--  derivation via rejection sampling, magic-link token derivation via
--  Crypto.Encoding Base64URL, SHA-256 hashing, constant-time equality,
--  lowercase hex formatting, and explicit zeroization.

with Interfaces;
with Crypto.Types;
with Crypto.SHA256;
with Crypto.Constant_Time;
with One_Time_Code.Types; use One_Time_Code.Types;

package One_Time_Code.Codes
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Crypto.Types.Octet_Array;

   --  Rejection sampling parameters for zero modulo bias over 0 .. 999_999.
   --  4_294 * 1_000_000 = 4_294_000_000 <= 2**32 - 1.
   Numeric_Modulus : constant Interfaces.Unsigned_32 := 1_000_000;
   Rejection_Limit : constant Interfaces.Unsigned_32 := 4_294_000_000;

   function Is_All_Zero_Id_Entropy (E : Id_Entropy_Bytes) return Boolean is
     (for all I in E'Range => E (I) = 0);

   function Is_All_Zero_Secret_Entropy
     (E : Secret_Entropy_Bytes) return Boolean
   is (for all I in E'Range => E (I) = 0);

   function Read_U32_BE
     (Entropy    : Secret_Entropy_Bytes;
      Word_Index : Natural) return Interfaces.Unsigned_32
     with Pre => Word_Index <= 7;

   function Has_Accepted_Numeric_Sample
     (Entropy : Secret_Entropy_Bytes) return Boolean
   is (for some W in 0 .. 7 => Read_U32_BE (Entropy, W) < Rejection_Limit);

   --  Derives an RFC 9562 UUIDv4 challenge ID from 16 caller-supplied CSPRNG
   --  bytes. Rejects all-zero entropy.
   procedure Derive_Challenge_Id
     (Entropy : Id_Entropy_Bytes;
      Id      : out Challenge_Id;
      Status  : out OTP_Status)
     with Post =>
       (Status = Status_OK) = (not Is_All_Zero_Id_Entropy (Entropy))
       and then
         (if Status = Status_OK then
            Is_Non_Zero_Id (Id)
          else
            Id = Zero_Challenge_Id);

   --  Derives a 6-digit numeric OTP using rejection sampling across up to
   --  eight 32-bit big-endian words from Entropy and computes its SHA-256
   --  digest. Rejects all-zero entropy and returns Status_Insufficient_Entropy
   --  if all eight words fall in the rejection tail [4_294_000_000 .. 2^32-1].
   procedure Derive_Numeric_OTP
     (Entropy : Secret_Entropy_Bytes;
      Code    : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
     with Post =>
       (if Is_All_Zero_Secret_Entropy (Entropy) then
          Status = Status_Invalid_Argument
          and then Code = Empty_Secret
          and then Hash = Zero_Hash
        elsif not Has_Accepted_Numeric_Sample (Entropy) then
          Status = Status_Insufficient_Entropy
          and then Code = Empty_Secret
          and then Hash = Zero_Hash
        else
          Status = Status_OK
          and then Is_Valid_Numeric_OTP (Code)
          and then
            Hash = Crypto.SHA256.Digest (Code.Data (1 .. Code.Length)));

   --  Derives a 43-character URL-safe opaque magic-link token via unpadded
   --  Base64URL (Crypto.Encoding) and computes its SHA-256 digest. Rejects
   --  all-zero entropy.
   procedure Derive_Magic_Token
     (Entropy : Secret_Entropy_Bytes;
      Token   : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
     with Post =>
       (Status = Status_OK) = (not Is_All_Zero_Secret_Entropy (Entropy))
       and then
         (if Status = Status_OK then
            Is_Valid_Magic_Token (Token)
            and then
              Hash = Crypto.SHA256.Digest (Token.Data (1 .. Token.Length))
          else
            Status = Status_Invalid_Argument
            and then Token = Empty_Secret
            and then Hash = Zero_Hash);

   --  Dispatches secret generation based on Kind.
   procedure Derive_Secret
     (Kind    : Challenge_Kind;
      Entropy : Secret_Entropy_Bytes;
      Secret  : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
     with Post =>
       (if Is_All_Zero_Secret_Entropy (Entropy) then
          Status = Status_Invalid_Argument
          and then Secret = Empty_Secret
          and then Hash = Zero_Hash
        elsif Kind = Kind_Numeric_OTP
          and then not Has_Accepted_Numeric_Sample (Entropy)
        then
          Status = Status_Insufficient_Entropy
          and then Secret = Empty_Secret
          and then Hash = Zero_Hash
        else
          Status = Status_OK
          and then Is_Valid_Secret (Kind, Secret)
          and then
            Hash = Crypto.SHA256.Digest (Secret.Data (1 .. Secret.Length)));

   --  Validates secret syntax for Kind and computes its SHA-256 digest.
   procedure Hash_Secret
     (Kind       : Challenge_Kind;
      Raw_Secret : Bounded_Secret;
      Hash       : out Code_Hash;
      Status     : out OTP_Status)
     with Post =>
       (Status = Status_OK) = Is_Valid_Secret (Kind, Raw_Secret)
       and then
         (if Status = Status_OK then
            Hash =
              Crypto.SHA256.Digest (Raw_Secret.Data (1 .. Raw_Secret.Length))
          else
            Hash = Zero_Hash);

   --  Constant-time digest comparison delegating to Crypto.Constant_Time.
   function Hashes_Equal
     (Left  : Code_Hash;
      Right : Code_Hash) return Boolean
   is (Crypto.Constant_Time.Constant_Time_Equal (Left, Right))
     with Post => Hashes_Equal'Result = (Left = Right);

   --  Validates Raw_Secret syntax and checks SHA256(Raw_Secret) matches
   --  Expected_Hash using constant-time comparison.
   function Verify_Secret_Hash
     (Kind          : Challenge_Kind;
      Raw_Secret    : Bounded_Secret;
      Expected_Hash : Code_Hash) return Boolean
     with Post =>
       Verify_Secret_Hash'Result =
         (Is_Valid_Secret (Kind, Raw_Secret)
          and then
            Crypto.SHA256.Digest
              (Raw_Secret.Data (1 .. Raw_Secret.Length)) = Expected_Hash);

   --  Formats a 32-byte SHA-256 hash as 64 lowercase hex ASCII bytes.
   procedure Hash_To_Hex
     (Hash : Code_Hash;
      Hex  : out Code_Hash_Hex);

   --  Explicitly clears sensitive secret and entropy buffers.
   procedure Zeroize_Secret (Secret : in out Bounded_Secret)
     with Post => Secret = Empty_Secret;

   procedure Zeroize_Id_Entropy (Entropy : in out Id_Entropy_Bytes)
     with Post => (for all I in Entropy'Range => Entropy (I) = 0);

   procedure Zeroize_Secret_Entropy (Entropy : in out Secret_Entropy_Bytes)
     with Post => (for all I in Entropy'Range => Entropy (I) = 0);

end One_Time_Code.Codes;
