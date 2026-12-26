--  Core statically bounded types, status codes, checked timestamp arithmetic,
--  and secret predicates for One_Time_Code.

with Interfaces;
with Crypto.Types;
with Crypto.Encoding;

package One_Time_Code.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_64;

   --  Static bounds guaranteeing zero heap allocation and overflow-free proof.
   OTP_Code_Length       : constant := 6;
   Magic_Token_Length    : constant := 43;
   Max_Secret_Length     : constant := 64;
   Max_Subject_Length    : constant := 128;
   Id_Entropy_Length     : constant := 16;
   Secret_Entropy_Length : constant := 32;
   Hash_Digest_Bytes     : constant := 32;
   Hash_Hex_Length       : constant := 64;
   Max_Allowed_Attempts  : constant := 20;

   subtype Attempt_Count_Type is Natural range 0 .. Max_Allowed_Attempts;
   subtype Max_Attempts_Type is Positive range 1 .. Max_Allowed_Attempts;

   --  Unix epoch seconds (non-negative, overflow-checked).
   subtype Timestamp_Seconds is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;
   subtype Duration_Seconds is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;
   subtype Positive_Duration_Seconds is
     Interfaces.Integer_64 range 1 .. Interfaces.Integer_64'Last;

   function Is_Visible_ASCII_No_Space
     (B : Crypto.Types.Octet) return Boolean
   is (B >= 16#21# and then B <= 16#7E#);

   --  Bounded subject/user identifier.
   subtype Subject_Length_Type is Natural range 0 .. Max_Subject_Length;
   subtype Subject_Index_Type is Positive range 1 .. Max_Subject_Length;
   subtype Subject_Buffer is Crypto.Types.Octet_Array (Subject_Index_Type);

   type Bounded_Subject is record
      Data   : Subject_Buffer      := [others => 0];
      Length : Subject_Length_Type := 0;
   end record;

   Empty_Subject : constant Bounded_Subject :=
     (Data => [others => 0], Length => 0);

   function Is_Valid_Subject (Subj : Bounded_Subject) return Boolean is
     (Subj.Length >= 1
      and then
        (for all I in 1 .. Subj.Length =>
           Is_Visible_ASCII_No_Space (Subj.Data (I))));

   function Make_Subject (S : String) return Bounded_Subject
     with Pre  => S'Length <= Max_Subject_Length,
          Post => Make_Subject'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Subject'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   subtype Challenge_Id is Crypto.Types.Octet_Array (1 .. Id_Entropy_Length);
   Zero_Challenge_Id : constant Challenge_Id := [others => 0];

   subtype Id_Entropy_Bytes is
     Crypto.Types.Octet_Array (1 .. Id_Entropy_Length);
   subtype Secret_Entropy_Bytes is
     Crypto.Types.Octet_Array (1 .. Secret_Entropy_Length);

   subtype Code_Hash is Crypto.Types.SHA256_Digest;
   Zero_Hash : constant Code_Hash := [others => 0];
   subtype Code_Hash_Hex is
     Crypto.Types.Octet_Array (1 .. Hash_Hex_Length);

   type Challenge_Kind is (Kind_Numeric_OTP, Kind_Magic_Token);

   --  Flat domain error/status taxonomy.
   type OTP_Status is
     (Status_OK,
      Status_Invalid_Argument,
      Status_Invalid_Policy,
      Status_Invalid_Subject,
      Status_Invalid_Code,
      Status_Insufficient_Entropy,
      Status_Timestamp_Overflow,
      Status_Clock_Skew,
      Status_Challenge_Consumed,
      Status_Challenge_Locked,
      Status_Challenge_Expired,
      Status_Code_Mismatch,
      Status_Challenge_Not_Found,
      Status_Store_Error);

   function Is_OK (S : OTP_Status) return Boolean is (S = Status_OK);

   --  Bounded raw OTP code or magic-link token buffer.
   subtype Secret_Length_Type is Natural range 0 .. Max_Secret_Length;
   subtype Secret_Index_Type is Positive range 1 .. Max_Secret_Length;
   subtype Secret_Buffer is Crypto.Types.Octet_Array (Secret_Index_Type);

   type Bounded_Secret is record
      Data   : Secret_Buffer      := [others => 0];
      Length : Secret_Length_Type := 0;
   end record;

   Empty_Secret : constant Bounded_Secret :=
     (Data => [others => 0], Length => 0);

   function Make_Secret (S : String) return Bounded_Secret
     with Pre  => S'Length <= Max_Secret_Length,
          Post => Make_Secret'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Secret'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   function Is_Non_Zero_Id (Id : Challenge_Id) return Boolean is
     (for some I in Id'Range => Id (I) /= 0);

   function Is_ASCII_Digit (B : Crypto.Types.Octet) return Boolean is
     (B >= Character'Pos ('0') and then B <= Character'Pos ('9'));

   function Is_Base64URL_Byte (B : Crypto.Types.Octet) return Boolean
     renames Crypto.Encoding.Is_Base64URL_Byte;

   function Is_Valid_Numeric_OTP (Secret : Bounded_Secret) return Boolean is
     (Secret.Length = OTP_Code_Length
      and then
        (for all I in 1 .. OTP_Code_Length =>
           Is_ASCII_Digit (Secret.Data (I))));

   function Is_Valid_Magic_Token (Secret : Bounded_Secret) return Boolean is
     (Secret.Length = Magic_Token_Length
      and then
        (for all I in 1 .. Magic_Token_Length =>
           Is_Base64URL_Byte (Secret.Data (I))));

   function Is_Valid_Secret
     (Kind   : Challenge_Kind;
      Secret : Bounded_Secret) return Boolean
   is (case Kind is
         when Kind_Numeric_OTP => Is_Valid_Numeric_OTP (Secret),
         when Kind_Magic_Token => Is_Valid_Magic_Token (Secret));

   function Kind_To_Int16 (Kind : Challenge_Kind) return Interfaces.Integer_16
   is (case Kind is
         when Kind_Numeric_OTP => 1,
         when Kind_Magic_Token => 2);

   procedure Int16_To_Kind
     (Raw   : Interfaces.Integer_16;
      Kind  : out Challenge_Kind;
      Valid : out Boolean)
     with Always_Terminates,
          Post =>
            Valid = (Raw = 1 or else Raw = 2)
            and then (if Valid then Kind_To_Int16 (Kind) = Raw);

   procedure Checked_Add_Seconds
     (Base      : Timestamp_Seconds;
      Delta_Sec : Duration_Seconds;
      Result    : out Timestamp_Seconds;
      Status    : out OTP_Status)
     with Contract_Cases =>
       (Delta_Sec <= Timestamp_Seconds'Last - Base =>
          Status = Status_OK and then Result = Base + Delta_Sec,
        Delta_Sec > Timestamp_Seconds'Last - Base =>
          Status = Status_Timestamp_Overflow and then Result = 0);

end One_Time_Code.Types;
