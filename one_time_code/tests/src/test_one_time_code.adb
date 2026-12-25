--  Test suite for One_Time_Code (SPARK Gold Sans-I/O OTP authentication).

with Ada.Text_IO;               use Ada.Text_IO;
with Interfaces;
with Crypto.Types;
with One_Time_Code.Types;       use One_Time_Code.Types;
with One_Time_Code.Codes;       use One_Time_Code.Codes;
with One_Time_Code.Challenges;  use One_Time_Code.Challenges;

procedure Test_One_Time_Code is
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Crypto.Types.Octet_Array;

   procedure Check (Cond : Boolean; Msg : String);
   function Make_Entropy (Seed : Crypto.Types.Octet)
     return Secret_Entropy_Bytes;
   function Make_Id_Entropy (Seed : Crypto.Types.Octet)
     return Id_Entropy_Bytes;
   function Secret_Equals (Sec : Bounded_Secret; Expected : String)
     return Boolean;
   procedure Test_Types;
   procedure Test_Codes;
   procedure Test_Challenges;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   function Make_Entropy (Seed : Crypto.Types.Octet)
     return Secret_Entropy_Bytes
   is
      E : Secret_Entropy_Bytes := [others => 0];
   begin
      for I in E'Range loop
         E (I) := Seed xor Crypto.Types.Octet (I * 7);
      end loop;
      return E;
   end Make_Entropy;

   function Make_Id_Entropy (Seed : Crypto.Types.Octet)
     return Id_Entropy_Bytes
   is
      E : Id_Entropy_Bytes := [others => 0];
   begin
      for I in E'Range loop
         E (I) := Seed xor Crypto.Types.Octet (I * 11);
      end loop;
      return E;
   end Make_Id_Entropy;

   function Secret_Equals (Sec : Bounded_Secret; Expected : String)
     return Boolean
   is
   begin
      if Sec.Length /= Expected'Length then
         return False;
      end if;
      for I in 1 .. Expected'Length loop
         if Sec.Data (I) /=
           Crypto.Types.Octet
             (Character'Pos (Expected (Expected'First + (I - 1))))
         then
            return False;
         end if;
      end loop;
      return True;
   end Secret_Equals;

   procedure Test_Types is
      Res   : Timestamp_Seconds;
      S     : OTP_Status;
      Kind  : Challenge_Kind;
      Valid : Boolean;
      Sec   : Bounded_Secret;
   begin
      Put_Line ("Running Test_Types...");
      Checked_Add_Seconds (1_700_000_000, 600, Res, S);
      Check (S = Status_OK and then Res = 1_700_000_600, "Checked_Add normal");

      Checked_Add_Seconds (Timestamp_Seconds'Last, 1, Res, S);
      Check (S = Status_Timestamp_Overflow and then Res = 0,
             "Checked_Add overflow");

      Sec := Make_Secret ("004219");
      Check (Is_Valid_Numeric_OTP (Sec), "valid numeric OTP");
      Check (not Is_Valid_Magic_Token (Sec), "numeric is not magic token");

      Check (Kind_To_Int16 (Kind_Numeric_OTP) = 1, "Kind_Numeric_OTP -> 1");
      Check (Kind_To_Int16 (Kind_Magic_Token) = 2, "Kind_Magic_Token -> 2");
      Int16_To_Kind (1, Kind, Valid);
      Check (Valid and then Kind = Kind_Numeric_OTP, "1 -> Numeric");
      Int16_To_Kind (2, Kind, Valid);
      Check (Valid and then Kind = Kind_Magic_Token, "2 -> Magic");
      Int16_To_Kind (99, Kind, Valid);
      Check (not Valid, "99 invalid kind");
      Put_Line ("  PASS: Test_Types");
   end Test_Types;

   procedure Test_Codes is
      Zero_Id_E  : constant Id_Entropy_Bytes := [others => 0];
      Zero_Sec_E : constant Secret_Entropy_Bytes := [others => 0];
      Id_E       : constant Id_Entropy_Bytes := Make_Id_Entropy (16#5A#);
      Id         : Challenge_Id;
      Sec_E      : Secret_Entropy_Bytes;
      Code       : Bounded_Secret;
      Hash       : Code_Hash;
      Hex        : Code_Hash_Hex;
      S          : OTP_Status;
      Wrong_Code : Bounded_Secret;
   begin
      Put_Line ("Running Test_Codes...");

      --  Challenge ID derivation.
      Derive_Challenge_Id (Zero_Id_E, Id, S);
      Check (S = Status_Invalid_Argument and then Id = Zero_Challenge_Id,
             "reject zero id entropy");

      Derive_Challenge_Id (Id_E, Id, S);
      Check (S = Status_OK and then Is_Non_Zero_Id (Id), "valid UUIDv4");
      Check ((Id (7) and 16#F0#) = 16#40#, "UUIDv4 version nibble");
      Check ((Id (9) and 16#C0#) = 16#80#, "UUIDv4 variant bits");

      --  Numeric OTP: zero entropy rejection.
      Derive_Numeric_OTP (Zero_Sec_E, Code, Hash, S);
      Check (S = Status_Invalid_Argument and then Code = Empty_Secret,
             "reject zero secret entropy");

      --  Numeric OTP: deterministic leading zeros (000042).
      Sec_E := [others => 0];
      Sec_E (4) := 42;
      Derive_Numeric_OTP (Sec_E, Code, Hash, S);
      Check (S = Status_OK and then Secret_Equals (Code, "000042"),
             "leading zero numeric OTP 000042");
      Check (Verify_Secret_Hash (Kind_Numeric_OTP, Code, Hash),
             "verify numeric OTP hash");

      --  Numeric OTP: rejection sampling skips word 0 >= 4_294_000_000
      --  (16#FFF3_3B40#), accepts word 1 = 1_234_567 -> 234567.
      Sec_E := [others => 16#FF#];
      Sec_E (5) := 16#00#;
      Sec_E (6) := 16#12#;
      Sec_E (7) := 16#D6#;
      Sec_E (8) := 16#87#;
      Derive_Numeric_OTP (Sec_E, Code, Hash, S);
      Check (S = Status_OK and then Secret_Equals (Code, "234567"),
             "rejection sampling skips tail word");

      --  Numeric OTP: all 8 words in rejection tail -> insufficient
      --  entropy.
      Sec_E := [others => 16#FF#];
      Derive_Numeric_OTP (Sec_E, Code, Hash, S);
      Check (S = Status_Insufficient_Entropy and then Code = Empty_Secret
             and then Hash = Zero_Hash,
             "all rejection-tail words rejected");

      --  Magic link token.
      Derive_Magic_Token (Zero_Sec_E, Code, Hash, S);
      Check (S = Status_Invalid_Argument and then Code = Empty_Secret,
             "reject zero magic token entropy");

      Sec_E := Make_Entropy (16#3C#);
      Derive_Magic_Token (Sec_E, Code, Hash, S);
      Check (S = Status_OK and then Is_Valid_Magic_Token (Code),
             "valid 43-char magic token");
      Check (Verify_Secret_Hash (Kind_Magic_Token, Code, Hash),
             "verify magic token hash");
      Check (not Verify_Secret_Hash (Kind_Numeric_OTP, Code, Hash),
             "wrong kind rejected");

      --  Hex formatting.
      Hash_To_Hex (Hash, Hex);
      for I in Hex'Range loop
         Check ((Hex (I) >= Character'Pos ('0')
                 and then Hex (I) <= Character'Pos ('9'))
                or else (Hex (I) >= Character'Pos ('a')
                         and then Hex (I) <= Character'Pos ('f')),
                "lowercase hex digit");
      end loop;

      --  Mismatch and bad length.
      Wrong_Code := Make_Secret ("999999");
      Check (not Verify_Secret_Hash (Kind_Numeric_OTP, Wrong_Code, Hash),
             "wrong secret rejected");
      Wrong_Code := Make_Secret ("12345");
      Check (not Verify_Secret_Hash (Kind_Numeric_OTP, Wrong_Code, Hash),
             "short secret rejected");

      --  Zeroization.
      Zeroize_Secret (Code);
      Check (Code = Empty_Secret, "Zeroize_Secret clears buffer");
      Zeroize_Secret_Entropy (Sec_E);
      Check (Is_All_Zero_Secret_Entropy (Sec_E),
             "Zeroize_Secret_Entropy clears buffer");
      declare
         Tmp_Id_E : Id_Entropy_Bytes := Id_E;
      begin
         Zeroize_Id_Entropy (Tmp_Id_E);
         Check (Is_All_Zero_Id_Entropy (Tmp_Id_E),
                "Zeroize_Id_Entropy clears buffer");
      end;

      Put_Line ("  PASS: Test_Codes");
   end Test_Codes;

   procedure Test_Challenges is
      Now     : constant Timestamp_Seconds := 1_700_000_000;
      Subj    : constant Bounded_Subject :=
        Make_Subject ("alice@example.com");
      Bad_Sub : constant Bounded_Subject :=
        Empty_Subject;
      Pol     : constant Challenge_Policy :=
        (TTL_Seconds => 600, Max_Attempts => 3);
      Id_E    : constant Id_Entropy_Bytes := Make_Id_Entropy (16#12#);
      Sec_E   : constant Secret_Entropy_Bytes := Make_Entropy (16#34#);
      Ch      : Challenge_Record;
      Upd     : Challenge_Record;
      Upd2    : Challenge_Record;
      Raw     : Bounded_Secret;
      Wrong   : constant Bounded_Secret := Make_Secret ("000000");
      Work    : Bounded_Secret;
      Persist : Boolean;
      S       : OTP_Status;
   begin
      Put_Line ("Running Test_Challenges...");

      --  Invalid subject and overflow.
      Create_Challenge (Id_E, Sec_E, Bad_Sub, Kind_Numeric_OTP, Now, Pol,
                        Ch, Raw, S);
      Check (S = Status_Invalid_Subject and then Ch = Empty_Challenge,
             "invalid subject rejected");

      Create_Challenge (Id_E, Sec_E, Subj, Kind_Numeric_OTP,
                        Timestamp_Seconds'Last, Pol, Ch, Raw, S);
      Check (S = Status_Timestamp_Overflow and then Ch = Empty_Challenge,
             "timestamp overflow rejected");

      --  Valid numeric challenge creation.
      Create_Challenge (Id_E, Sec_E, Subj, Kind_Numeric_OTP, Now, Pol,
                        Ch, Raw, S);
      Check (S = Status_OK and then Challenge_Invariant (Ch),
             "create numeric challenge");
      Check (Remaining_TTL (Ch, Now) = 600, "initial remaining TTL");
      Check (Remaining_Attempts (Ch) = 3, "initial remaining attempts");

      --  Clock skew and exact expiry boundary.
      Verify_Challenge (Ch, Raw, Now - 1, Upd, Persist, S);
      Check (S = Status_Clock_Skew and then not Persist and then Upd = Ch,
             "clock skew rejected");

      Verify_Challenge (Ch, Raw, Now + 600, Upd, Persist, S);
      Check (S = Status_Challenge_Expired and then not Persist
             and then Upd = Ch, "exact expiry boundary rejected");

      --  Single-use consumption at Now + 599 (last valid second).
      Verify_Challenge (Ch, Raw, Now + 599, Upd, Persist, S);
      Check (S = Status_OK and then Persist and then Upd.Consumed
             and then Upd.Consumed_At = Now + 599,
             "valid OTP consumes challenge at Expires_At - 1");

      --  Replay rejected even with exact valid secret.
      Verify_Challenge (Upd, Raw, Now + 599, Upd2, Persist, S);
      Check (S = Status_Challenge_Consumed and then not Persist
             and then Upd2 = Upd, "replay rejected");

      --  Failed attempts increment and lock out at Max_Attempts.
      Check (not Secret_Equals (Raw, "000000"), "test fixture not 000000");
      Verify_Challenge (Ch, Wrong, Now + 1, Upd, Persist, S);
      Check (S = Status_Code_Mismatch and then Persist
             and then Upd.Attempt_Count = 1, "attempt 1 mismatch");

      Verify_Challenge (Upd, Wrong, Now + 2, Upd2, Persist, S);
      Check (S = Status_Code_Mismatch and then Persist
             and then Upd2.Attempt_Count = 2, "attempt 2 mismatch");

      Verify_Challenge (Upd2, Wrong, Now + 3, Upd, Persist, S);
      Check (S = Status_Challenge_Locked and then Persist
             and then Upd.Attempt_Count = 3 and then Is_Locked (Upd),
             "attempt 3 locks challenge");

      --  Once locked, even the correct code is rejected.
      Verify_Challenge (Upd, Raw, Now + 4, Upd2, Persist, S);
      Check (S = Status_Challenge_Locked and then not Persist
             and then Upd2 = Upd, "locked challenge rejects valid OTP");

      --  Verify_Challenge_And_Zeroize clears secret on both pass and fail.
      Work := Wrong;
      Verify_Challenge_And_Zeroize (Ch, Work, Now + 5, Upd, Persist, S);
      Check (S = Status_Code_Mismatch and then Work = Empty_Secret,
             "zeroize on mismatch");

      Work := Raw;
      Verify_Challenge_And_Zeroize (Ch, Work, Now + 5, Upd, Persist, S);
      Check (S = Status_OK and then Work = Empty_Secret
             and then Upd.Consumed, "zeroize on success");

      --  Magic link challenge round-trip.
      Create_Challenge (Id_E, Sec_E, Subj, Kind_Magic_Token, Now,
                        Default_Magic_Link_Policy, Ch, Raw, S);
      Check (S = Status_OK and then Ch.Max_Attempts = 1,
             "create magic-link challenge");
      Verify_Challenge (Ch, Raw, Now + 10, Upd, Persist, S);
      Check (S = Status_OK and then Upd.Consumed, "verify magic-link token");

      Put_Line ("  PASS: Test_Challenges");
   end Test_Challenges;

begin
   Test_Types;
   Test_Codes;
   Test_Challenges;
   Put_Line ("ALL ONE_TIME_CODE TESTS PASSED");
end Test_One_Time_Code;
