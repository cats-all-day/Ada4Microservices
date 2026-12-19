--  Implementation of One_Time_Code.Codes.

with App_Session_Management.Types;
with App_Session_Management.Tokens;

package body One_Time_Code.Codes
  with SPARK_Mode => On
is
   use type App_Session_Management.Types.Session_Status;

   function Read_U32_BE
     (Entropy    : Secret_Entropy_Bytes;
      Word_Index : Natural) return Interfaces.Unsigned_32
   is
      Base : constant Positive := 1 + Word_Index * 4;
      B0   : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Entropy (Base));
      B1   : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Entropy (Base + 1));
      B2   : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Entropy (Base + 2));
      B3   : constant Interfaces.Unsigned_32 :=
        Interfaces.Unsigned_32 (Entropy (Base + 3));
   begin
      return Interfaces.Shift_Left (B0, 24)
        or Interfaces.Shift_Left (B1, 16)
        or Interfaces.Shift_Left (B2, 8)
        or B3;
   end Read_U32_BE;

   procedure Derive_Challenge_Id
     (Entropy : Id_Entropy_Bytes;
      Id      : out Challenge_Id;
      Status  : out OTP_Status)
   is
      Tmp : Challenge_Id;
   begin
      if Is_All_Zero_Id_Entropy (Entropy) then
         Id     := Zero_Challenge_Id;
         Status := Status_Invalid_Argument;
         return;
      end if;

      Tmp := Entropy;
      --  RFC 9562 UUIDv4 version (0100) and RFC 4122 variant (10xx).
      Tmp (7) := (Tmp (7) and 16#0F#) or 16#40#;
      Tmp (9) := (Tmp (9) and 16#3F#) or 16#80#;

      pragma Assert (Tmp (7) /= 0);
      Id     := Tmp;
      Status := Status_OK;
   end Derive_Challenge_Id;

   procedure Derive_Numeric_OTP
     (Entropy : Secret_Entropy_Bytes;
      Code    : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
   is
      Word     : Interfaces.Unsigned_32;
      Val      : Interfaces.Unsigned_32 := 0;
      Found    : Boolean := False;
      Digit    : Interfaces.Unsigned_32;
      Tmp_Code : Bounded_Secret := Empty_Secret;
   begin
      Code := Empty_Secret;
      Hash := Zero_Hash;

      if Is_All_Zero_Secret_Entropy (Entropy) then
         Status := Status_Invalid_Argument;
         return;
      end if;

      for W in 0 .. 7 loop
         pragma Loop_Invariant
           (for all K in 0 .. W - 1 =>
              Read_U32_BE (Entropy, K) >= Rejection_Limit);
         pragma Loop_Invariant (not Found);

         Word := Read_U32_BE (Entropy, W);
         if Word < Rejection_Limit then
            Val   := Word mod Numeric_Modulus;
            Found := True;
            exit;
         end if;
      end loop;

      if not Found then
         Status := Status_Insufficient_Entropy;
         return;
      end if;

      Tmp_Code.Length := OTP_Code_Length;
      for Pos in reverse 1 .. OTP_Code_Length loop
         pragma Loop_Invariant
           (for all K in Pos + 1 .. OTP_Code_Length =>
              Is_ASCII_Digit (Tmp_Code.Data (K)));

         Digit := Val mod 10;
         Tmp_Code.Data (Pos) :=
           PG_Wire.Types.Octet (Character'Pos ('0') + Natural (Digit));
         Val := Val / 10;
      end loop;

      Code   := Tmp_Code;
      Hash   := PG_Wire.Crypto.SHA256 (Code.Data (1 .. Code.Length));
      Status := Status_OK;
   end Derive_Numeric_OTP;

   procedure Derive_Magic_Token
     (Entropy : Secret_Entropy_Bytes;
      Token   : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
   is
      Tmp_Tok  : App_Session_Management.Types.Bounded_Token;
      Tmp_Hash : App_Session_Management.Types.Token_Hash;
      S_Stat   : App_Session_Management.Types.Session_Status;
      Tmp_Out  : Bounded_Secret := Empty_Secret;
   begin
      Token := Empty_Secret;
      Hash  := Zero_Hash;

      App_Session_Management.Tokens.Derive_Token
        (Entropy => Entropy,
         Token   => Tmp_Tok,
         Hash    => Tmp_Hash,
         Status  => S_Stat);

      if S_Stat /= App_Session_Management.Types.Status_OK then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Tmp_Out.Length := Magic_Token_Length;
      for I in 1 .. Magic_Token_Length loop
         Tmp_Out.Data (I) := Tmp_Tok.Data (I);
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Tmp_Out.Data (K) = Tmp_Tok.Data (K)
              and then Is_Base64URL_Byte (Tmp_Out.Data (K)));
      end loop;

      pragma Assert
        (Tmp_Out.Data (1 .. Magic_Token_Length) =
           Tmp_Tok.Data (1 .. Magic_Token_Length));

      Token  := Tmp_Out;
      Hash   := Tmp_Hash;
      Status := Status_OK;
   end Derive_Magic_Token;

   procedure Derive_Secret
     (Kind    : Challenge_Kind;
      Entropy : Secret_Entropy_Bytes;
      Secret  : out Bounded_Secret;
      Hash    : out Code_Hash;
      Status  : out OTP_Status)
   is
   begin
      case Kind is
         when Kind_Numeric_OTP =>
            Derive_Numeric_OTP (Entropy, Secret, Hash, Status);
         when Kind_Magic_Token =>
            Derive_Magic_Token (Entropy, Secret, Hash, Status);
      end case;
   end Derive_Secret;

   procedure Hash_Secret
     (Kind       : Challenge_Kind;
      Raw_Secret : Bounded_Secret;
      Hash       : out Code_Hash;
      Status     : out OTP_Status)
   is
   begin
      if not Is_Valid_Secret (Kind, Raw_Secret) then
         Hash   := Zero_Hash;
         Status := Status_Invalid_Code;
         return;
      end if;

      Hash   :=
        PG_Wire.Crypto.SHA256 (Raw_Secret.Data (1 .. Raw_Secret.Length));
      Status := Status_OK;
   end Hash_Secret;

   function Verify_Secret_Hash
     (Kind          : Challenge_Kind;
      Raw_Secret    : Bounded_Secret;
      Expected_Hash : Code_Hash) return Boolean
   is
      Candidate : Code_Hash;
   begin
      if not Is_Valid_Secret (Kind, Raw_Secret) then
         return False;
      end if;

      Candidate :=
        PG_Wire.Crypto.SHA256 (Raw_Secret.Data (1 .. Raw_Secret.Length));
      return PG_Wire.Crypto.Constant_Time_Equal (Candidate, Expected_Hash);
   end Verify_Secret_Hash;

   procedure Hash_To_Hex
     (Hash : Code_Hash;
      Hex  : out Code_Hash_Hex)
   is
      Last   : PG_Wire.Types.Byte_Count;
      W_Stat : PG_Wire.Types.Wire_Status;
   begin
      Hex := [others => 0];
      PG_Wire.Crypto.To_Hex_Lower (Hash, Hex, Last, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat)
        or else Last /= Hash_Hex_Length
      then
         Hex := [others => 0];
      end if;
   end Hash_To_Hex;

   procedure Zeroize_Secret (Secret : in out Bounded_Secret) is
   begin
      Secret.Length := 0;
      for I in Secret.Data'Range loop
         Secret.Data (I) := 0;
         pragma Loop_Invariant
           (for all K in Secret.Data'First .. I => Secret.Data (K) = 0);
      end loop;
   end Zeroize_Secret;

   procedure Zeroize_Id_Entropy (Entropy : in out Id_Entropy_Bytes) is
   begin
      for I in Entropy'Range loop
         Entropy (I) := 0;
         pragma Loop_Invariant
           (for all K in Entropy'First .. I => Entropy (K) = 0);
      end loop;
   end Zeroize_Id_Entropy;

   procedure Zeroize_Secret_Entropy (Entropy : in out Secret_Entropy_Bytes) is
   begin
      for I in Entropy'Range loop
         Entropy (I) := 0;
         pragma Loop_Invariant
           (for all K in Entropy'First .. I => Entropy (K) = 0);
      end loop;
   end Zeroize_Secret_Entropy;

end One_Time_Code.Codes;
