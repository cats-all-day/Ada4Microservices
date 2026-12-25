--  Implementation of App_Session_Management.Tokens.

with Crypto.Encoding;

package body App_Session_Management.Tokens
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;

   subtype B64URL_Index is Interfaces.Unsigned_8 range 0 .. 63;

   B64URL_Alphabet : constant array (B64URL_Index) of Crypto.Types.Octet :=
     [16#41#, 16#42#, 16#43#, 16#44#, 16#45#, 16#46#, 16#47#, 16#48#,
      16#49#, 16#4A#, 16#4B#, 16#4C#, 16#4D#, 16#4E#, 16#4F#, 16#50#,
      16#51#, 16#52#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#,
      16#59#, 16#5A#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#,
      16#67#, 16#68#, 16#69#, 16#6A#, 16#6B#, 16#6C#, 16#6D#, 16#6E#,
      16#6F#, 16#70#, 16#71#, 16#72#, 16#73#, 16#74#, 16#75#, 16#76#,
      16#77#, 16#78#, 16#79#, 16#7A#, 16#30#, 16#31#, 16#32#, 16#33#,
      16#34#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#2D#, 16#5F#];

   function Encode_Sextet (V : B64URL_Index) return Crypto.Types.Octet
     with Post => Is_Base64URL_Byte (Encode_Sextet'Result);

   function Encode_Sextet (V : B64URL_Index) return Crypto.Types.Octet is
   begin
      return B64URL_Alphabet (V);
   end Encode_Sextet;

   procedure Derive_Token
     (Entropy : Entropy_Bytes;
      Token   : out Bounded_Token;
      Hash    : out Token_Hash;
      Status  : out Session_Status)
   is
      Out_Pos : Positive := 1;
      In_Pos  : Positive := 1;
      Acc     : Interfaces.Unsigned_32;
      B0, B1, B2 : Interfaces.Unsigned_32;
      S0, S1, S2, S3 : B64URL_Index;
   begin
      Token := Empty_Token;
      Hash  := Zero_Hash;

      if Is_All_Zero_Entropy (Entropy) then
         Status := Status_Invalid_Argument;
         return;
      end if;

      --  Encode 10 full 3-byte quanta -> 40 Base64URL characters.
      for Q in 1 .. 10 loop
         pragma Loop_Invariant (In_Pos = 1 + (Q - 1) * 3);
         pragma Loop_Invariant (Out_Pos = 1 + (Q - 1) * 4);
         pragma Loop_Invariant
           (for all K in 1 .. Out_Pos - 1 =>
              Is_Base64URL_Byte (Token.Data (K)));

         B0 := Interfaces.Unsigned_32 (Entropy (In_Pos));
         B1 := Interfaces.Unsigned_32 (Entropy (In_Pos + 1));
         B2 := Interfaces.Unsigned_32 (Entropy (In_Pos + 2));

         Acc := Interfaces.Shift_Left (B0, 16)
                or Interfaces.Shift_Left (B1, 8)
                or B2;

         S0 := B64URL_Index (Interfaces.Shift_Right (Acc, 18) and 16#3F#);
         S1 := B64URL_Index (Interfaces.Shift_Right (Acc, 12) and 16#3F#);
         S2 := B64URL_Index (Interfaces.Shift_Right (Acc, 6) and 16#3F#);
         S3 := B64URL_Index (Acc and 16#3F#);

         Token.Data (Out_Pos)     := Encode_Sextet (S0);
         Token.Data (Out_Pos + 1) := Encode_Sextet (S1);
         Token.Data (Out_Pos + 2) := Encode_Sextet (S2);
         Token.Data (Out_Pos + 3) := Encode_Sextet (S3);

         In_Pos  := In_Pos + 3;
         Out_Pos := Out_Pos + 4;
      end loop;

      --  Encode final 2-byte quantum (bytes 31..32) -> 3 chars, no '=' pad.
      B0 := Interfaces.Unsigned_32 (Entropy (31));
      B1 := Interfaces.Unsigned_32 (Entropy (32));
      Acc := Interfaces.Shift_Left (B0, 16) or Interfaces.Shift_Left (B1, 8);

      S0 := B64URL_Index (Interfaces.Shift_Right (Acc, 18) and 16#3F#);
      S1 := B64URL_Index (Interfaces.Shift_Right (Acc, 12) and 16#3F#);
      S2 := B64URL_Index (Interfaces.Shift_Right (Acc, 6) and 16#3F#);

      Token.Data (41) := Encode_Sextet (S0);
      Token.Data (42) := Encode_Sextet (S1);
      Token.Data (43) := Encode_Sextet (S2);
      Token.Length    := Token_Text_Length;

      Hash   := Crypto.SHA256.Digest (Token.Data (1 .. Token.Length));
      Status := Status_OK;
   end Derive_Token;

   procedure Hash_Token
     (Raw_Token : Bounded_Token;
      Hash      : out Token_Hash;
      Status    : out Session_Status)
   is
   begin
      if not Is_Valid_Token (Raw_Token) then
         Hash   := Zero_Hash;
         Status := Status_Invalid_Token;
         return;
      end if;

      Hash   := Crypto.SHA256.Digest (Raw_Token.Data (1 .. Raw_Token.Length));
      Status := Status_OK;
   end Hash_Token;

   function Verify_Token_Hash
     (Raw_Token     : Bounded_Token;
      Expected_Hash : Token_Hash) return Boolean
   is
      Candidate : Token_Hash;
   begin
      if not Is_Valid_Token (Raw_Token) then
         return False;
      end if;

      Candidate :=
        Crypto.SHA256.Digest (Raw_Token.Data (1 .. Raw_Token.Length));
      return Crypto.Constant_Time.Constant_Time_Equal
        (Candidate, Expected_Hash);
   end Verify_Token_Hash;

   procedure Hash_To_Hex
     (Hash : Token_Hash;
      Hex  : out Token_Hash_Hex)
   is
      Last   : Crypto.Types.Byte_Count;
      Status : Crypto.Types.Crypto_Status;
   begin
      Hex := [others => 0];
      Crypto.Encoding.To_Hex_Lower (Hash, Hex, Last, Status);
      if not Crypto.Types.Is_OK (Status)
        or else Last /= Hash_Hex_Length
      then
         Hex := [others => 0];
      end if;
   end Hash_To_Hex;

   procedure Zeroize_Token (Token : in out Bounded_Token) is
   begin
      Token.Length := 0;
      for I in Token.Data'Range loop
         Token.Data (I) := 0;
         pragma Loop_Invariant
           (for all K in Token.Data'First .. I => Token.Data (K) = 0);
      end loop;
   end Zeroize_Token;

   procedure Zeroize_Entropy (Entropy : in out Entropy_Bytes) is
   begin
      for I in Entropy'Range loop
         Entropy (I) := 0;
         pragma Loop_Invariant
           (for all K in Entropy'First .. I => Entropy (K) = 0);
      end loop;
   end Zeroize_Entropy;

end App_Session_Management.Tokens;
