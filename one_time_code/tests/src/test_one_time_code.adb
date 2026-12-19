--  Test suite for One_Time_Code (SPARK Gold Sans-I/O OTP authentication).

with Ada.Text_IO;                       use Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Schema;
with PG_Data.CRUD_SQL;
with App_Session_Management.Types;
with App_Session_Management.Tokens;
with App_Session_Management.Lifecycle;
with App_Session_Management.Cookies;
with App_Session_Management.Store;
with App_Session_Management.Flow;
with One_Time_Code.Types;               use One_Time_Code.Types;
with One_Time_Code.Codes;               use One_Time_Code.Codes;
with One_Time_Code.Challenges;          use One_Time_Code.Challenges;
with One_Time_Code.Store;               use One_Time_Code.Store;
with One_Time_Code.Handoff;             use One_Time_Code.Handoff;

procedure Test_One_Time_Code is
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;
   use type PG_Wire.Types.Octet_Array;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type PG_Data.Schema.Schema_Validation_Kind;
   use type App_Session_Management.Types.Session_Status;
   use type App_Session_Management.Types.Bounded_Subject;
   use type App_Session_Management.Lifecycle.Session_Record;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Append_Frame
     (Buf     : in out PG_Wire.Types.Octet_Array;
      Pos     : in out PG_Wire.Types.Byte_Count;
      Tag     : PG_Wire.Types.Octet;
      Payload : PG_Wire.Types.Octet_Array);
   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status);
   procedure Append_Cmd_Complete
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tag : String);
   procedure Append_OTP_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count);
   procedure Append_OTP_Data_Row
     (Buf          : in out PG_Wire.Types.Octet_Array;
      Pos          : in out PG_Wire.Types.Byte_Count;
      Id           : Challenge_Id;
      Subject      : String;
      Kind         : Interfaces.Integer_16;
      Hash         : PG_Wire.Types.Octet_Array;
      Created      : Interfaces.Integer_64;
      Expires      : Interfaces.Integer_64;
      Attempt_Cnt  : Interfaces.Integer_32;
      Max_Att      : Interfaces.Integer_32;
      Consumed     : Boolean;
      Cons_Null    : Boolean;
      Consumed_At  : Interfaces.Integer_64);
   function Make_Entropy (Seed : PG_Wire.Types.Octet)
     return Secret_Entropy_Bytes;
   function Make_Id_Entropy (Seed : PG_Wire.Types.Octet)
     return Id_Entropy_Bytes;
   function Secret_Equals (Sec : Bounded_Secret; Expected : String)
     return Boolean;
   procedure Test_Types;
   procedure Test_Codes;
   procedure Test_Challenges;
   procedure Test_Store;
   procedure Test_Handoff;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   procedure Append_Frame
     (Buf     : in out PG_Wire.Types.Octet_Array;
      Pos     : in out PG_Wire.Types.Byte_Count;
      Tag     : PG_Wire.Types.Octet;
      Payload : PG_Wire.Types.Octet_Array)
   is
      Off : constant PG_Wire.Types.Byte_Index := Buf'First + Pos;
   begin
      PG_Wire.Codec.Write_Typed_Header (Buf, Off, Tag, Payload'Length);
      if Payload'Length > 0 then
         Buf (Off + 5 .. Off + 4 + Payload'Length) := Payload;
      end if;
      Pos := Pos + 5 + Payload'Length;
   end Append_Frame;

   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status)
   is
      Pay : constant PG_Wire.Types.Octet_Array (1 .. 1) :=
        [1 => PG_Wire.Types.To_Wire (Tx)];
   begin
      Append_Frame (Buf, Pos, PG_Wire.Types.Backend_Tag_Ready_For_Query, Pay);
   end Append_Ready;

   procedure Append_Cmd_Complete
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tag : String)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 128) := [others => 0];
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_CString
        (PG_Wire.Types.From_String (Tag), Pay, 1, Nxt, W);
      Check (PG_Wire.Types.Is_OK (W), "cmd complete tag");
      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Command_Complete,
         Pay (1 .. Nxt - 1));
   end Append_Cmd_Complete;

   procedure Append_OTP_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 10);
      for I in 1 .. 10 loop
         declare
            Col : PG_Data.CRUD_SQL.Entity_Metadata renames
              Challenge_Table_Metadata;
            Nm  : PG_Data.Types.Bounded_Ident renames Col.Columns (I).Name;
         begin
            PG_Wire.Codec.Encode_CString
              (Nm.Data (1 .. Nm.Length), Pay, P, Nxt, W);
            Check (PG_Wire.Types.Is_OK (W), "row desc name");
            P := Nxt;
            PG_Wire.Codec.Encode_UInt32 (Pay, P, 0);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 4, Interfaces.Integer_16 (I));
            PG_Wire.Codec.Encode_UInt32
              (Pay, P + 6, Col.Columns (I).Expected_OID);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 10, 4);
            PG_Wire.Codec.Encode_Int32 (Pay, P + 12, -1);
            PG_Wire.Codec.Encode_Int16
              (Pay, P + 16,
               PG_Wire.Types.To_Wire (PG_Wire.Types.Format_Binary));
            P := P + 18;
         end;
      end loop;
      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Row_Description,
         Pay (1 .. P - 1));
   end Append_OTP_Row_Desc;

   procedure Append_OTP_Data_Row
     (Buf          : in out PG_Wire.Types.Octet_Array;
      Pos          : in out PG_Wire.Types.Byte_Count;
      Id           : Challenge_Id;
      Subject      : String;
      Kind         : Interfaces.Integer_16;
      Hash         : PG_Wire.Types.Octet_Array;
      Created      : Interfaces.Integer_64;
      Expires      : Interfaces.Integer_64;
      Attempt_Cnt  : Interfaces.Integer_32;
      Max_Att      : Interfaces.Integer_32;
      Consumed     : Boolean;
      Cons_Null    : Boolean;
      Consumed_At  : Interfaces.Integer_64)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Sub : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String (Subject);
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 10);

      --  1: id (UUID, 16 bytes)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 16);
      P := P + 4;
      Pay (P .. P + 15) := Id;
      P := P + 16;

      --  2: subject (TEXT)
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Sub'Length));
      P := P + 4;
      if Sub'Length > 0 then
         Pay (P .. P + Sub'Length - 1) := Sub;
         P := P + Sub'Length;
      end if;

      --  3: kind (INT2)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 2);
      PG_Wire.Codec.Encode_Int16 (Pay, P + 4, Kind);
      P := P + 6;

      --  4: code_hash (BYTEA)
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Hash'Length));
      P := P + 4;
      if Hash'Length > 0 then
         Pay (P .. P + Hash'Length - 1) := Hash;
         P := P + Hash'Length;
      end if;

      --  5: created_at (TIMESTAMPTZ)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Created);
      P := P + 12;

      --  6: expires_at (TIMESTAMPTZ)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Expires);
      P := P + 12;

      --  7: attempt_count (INT4)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 4);
      PG_Wire.Codec.Encode_Int32 (Pay, P + 4, Attempt_Cnt);
      P := P + 8;

      --  8: max_attempts (INT4)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 4);
      PG_Wire.Codec.Encode_Int32 (Pay, P + 4, Max_Att);
      P := P + 8;

      --  9: consumed (BOOL)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 1);
      Pay (P + 4) := (if Consumed then 1 else 0);
      P := P + 5;

      --  10: consumed_at (TIMESTAMPTZ, NULLABLE)
      if Cons_Null then
         PG_Wire.Codec.Encode_Int32 (Pay, P, -1);
         P := P + 4;
      else
         PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
         PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Consumed_At);
         P := P + 12;
      end if;

      Append_Frame (Buf, Pos, PG_Wire.Types.Backend_Tag_Data_Row,
                    Pay (1 .. P - 1));
   end Append_OTP_Data_Row;

   function Make_Entropy (Seed : PG_Wire.Types.Octet)
     return Secret_Entropy_Bytes
   is
      E : Secret_Entropy_Bytes := [others => 0];
   begin
      for I in E'Range loop
         E (I) := Seed xor PG_Wire.Types.Octet (I * 7);
      end loop;
      return E;
   end Make_Entropy;

   function Make_Id_Entropy (Seed : PG_Wire.Types.Octet)
     return Id_Entropy_Bytes
   is
      E : Id_Entropy_Bytes := [others => 0];
   begin
      for I in E'Range loop
         E (I) := Seed xor PG_Wire.Types.Octet (I * 11);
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
           PG_Wire.Types.Octet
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
        App_Session_Management.Types.Make_Subject ("alice@example.com");
      Bad_Sub : constant Bounded_Subject :=
        App_Session_Management.Types.Empty_Subject;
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

   procedure Test_Store is
      Now     : constant Timestamp_Seconds := 1_700_000_000;
      Subj    : constant Bounded_Subject :=
        App_Session_Management.Types.Make_Subject ("bob@example.com");
      Ch      : Challenge_Record;
      Ch_Done : Challenge_Record;
      Raw     : Bounded_Secret;
      S       : OTP_Status;
      Wire    : PG_Wire.Types.Octet_Array (1 .. 4096) := [others => 0];
      Last    : PG_Wire.Types.Byte_Count;
      D_Stat  : PG_Data.Types.Data_Status;
      Resp    : PG_Wire.Types.Octet_Array (1 .. 4096) := [others => 0];
      Pos     : PG_Wire.Types.Byte_Count;
      Cons    : PG_Wire.Types.Byte_Count;
      E_Res   : PG_OTP_Repository.Entity_Result;
      Sq_Res  : PG_OTP_Single_Query.Single_Result;
      Del_Res : PG_OTP_Repository.Delete_Result;
      Sch_Res : PG_Data.Schema.Schema_Validation_Result;
      Cr_Us   : Interfaces.Integer_64;
      Ex_Us   : Interfaces.Integer_64;
      Co_Us   : Interfaces.Integer_64;
      Asm_S   : App_Session_Management.Types.Session_Status;
      Persist : Boolean;
   begin
      Put_Line ("Running Test_Store...");
      Create_Challenge (Make_Id_Entropy (16#21#), Make_Entropy (16#43#),
                        Subj, Kind_Numeric_OTP, Now, Default_Numeric_Policy,
                        Ch, Raw, S);
      Check (S = Status_OK, "create challenge for store test");

      --  Encode repository operations.
      PG_OTP_Repository.Encode_Insert (Ch, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Insert");

      PG_OTP_Repository.Encode_Find_By_Id (Ch.Id, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Find_By_Id");

      PG_OTP_Repository.Encode_Update (Ch.Id, Ch, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Update");

      PG_OTP_Repository.Encode_Delete (Ch.Id, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete");

      PG_OTP_Repository.Encode_Validate_Schema (Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Validate_Schema");

      Encode_Find_Active_By_Subject (Subj, Now, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Find_Active_By_Subject");

      Encode_Find_By_Code_Hash (Ch.Code_Hash, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Find_By_Code_Hash");

      Encode_Delete_Expired_Query (Now, Wire, Last, D_Stat);
      Check (D_Stat = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete_Expired_Query");

      --  Convert timestamps to PG microseconds.
      App_Session_Management.Store.Unix_Seconds_To_PG_Micros
        (Ch.Created_At, Cr_Us, Asm_S);
      Check (Asm_S = App_Session_Management.Types.Status_OK, "Cr_Us");
      App_Session_Management.Store.Unix_Seconds_To_PG_Micros
        (Ch.Expires_At, Ex_Us, Asm_S);
      Check (Asm_S = App_Session_Management.Types.Status_OK, "Ex_Us");

      --  Decode unconsumed challenge row (consumed_at = NULL).
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_OTP_Data_Row
        (Resp, Pos, Ch.Id, "bob@example.com", 1, Ch.Code_Hash,
         Cr_Us, Ex_Us, 0, 5, False, True, 0);
      Append_Cmd_Complete (Resp, Pos, "SELECT 1");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);

      PG_OTP_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. Pos), E_Res, Cons);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_OK
             and then E_Res.Entity.Id = Ch.Id
             and then E_Res.Entity.Subject = Ch.Subject
             and then E_Res.Entity.Kind = Kind_Numeric_OTP
             and then E_Res.Entity.Code_Hash = Ch.Code_Hash
             and then E_Res.Entity.Created_At = Ch.Created_At
             and then E_Res.Entity.Expires_At = Ch.Expires_At
             and then E_Res.Entity.Attempt_Count = 0
             and then E_Res.Entity.Max_Attempts = 5
             and then not E_Res.Entity.Consumed
             and then E_Res.Entity.Consumed_At = 0,
             "round-trip unconsumed row");

      PG_OTP_Single_Query.Decode_Response (Resp (1 .. Pos), Sq_Res, Cons);
      Check (Sq_Res.Outcome = PG_Data.Types.Outcome_OK
             and then Sq_Res.Item.Id = Ch.Id,
             "Single_Query decode unconsumed row");

      --  Decode consumed challenge row (consumed_at non-NULL).
      Verify_Challenge (Ch, Raw, Now + 30, Ch_Done, Persist, S);
      Check (S = Status_OK and then Persist, "consume for store test");
      App_Session_Management.Store.Unix_Seconds_To_PG_Micros
        (Ch_Done.Consumed_At, Co_Us, Asm_S);
      Check (Asm_S = App_Session_Management.Types.Status_OK, "Co_Us");

      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_OTP_Data_Row
        (Resp, Pos, Ch_Done.Id, "bob@example.com", 1, Ch_Done.Code_Hash,
         Cr_Us, Ex_Us, 0, 5, True, False, Co_Us);
      Append_Cmd_Complete (Resp, Pos, "SELECT 1");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);

      PG_OTP_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. Pos), E_Res, Cons);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_OK
             and then E_Res.Entity.Consumed
             and then E_Res.Entity.Consumed_At = Now + 30,
             "round-trip consumed row");

      --  Reject corrupted row (attempt_count > max_attempts).
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_OTP_Data_Row
        (Resp, Pos, Ch.Id, "bob@example.com", 1, Ch.Code_Hash,
         Cr_Us, Ex_Us, 6, 5, False, True, 0);
      Append_Cmd_Complete (Resp, Pos, "SELECT 1");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);

      PG_OTP_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. Pos), E_Res, Cons);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject attempt_count > max_attempts");

      --  Reject corrupted row (consumed=True with NULL consumed_at).
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_OTP_Data_Row
        (Resp, Pos, Ch.Id, "bob@example.com", 1, Ch.Code_Hash,
         Cr_Us, Ex_Us, 0, 5, True, True, 0);
      Append_Cmd_Complete (Resp, Pos, "SELECT 1");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);

      PG_OTP_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. Pos), E_Res, Cons);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject consumed=True with NULL consumed_at");

      --  Reject corrupted row (wrong hash length).
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_OTP_Data_Row
        (Resp, Pos, Ch.Id, "bob@example.com", 1, Ch.Code_Hash (1 .. 16),
         Cr_Us, Ex_Us, 0, 5, False, True, 0);
      Append_Cmd_Complete (Resp, Pos, "SELECT 1");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);

      PG_OTP_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. Pos), E_Res, Cons);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject wrong code_hash length");

      --  Decode delete response.
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Cmd_Complete (Resp, Pos, "DELETE 2");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);
      PG_OTP_Repository.Decode_Delete_Response
        (Resp (1 .. Pos), Del_Res, Cons);
      Check (Del_Res.Outcome = PG_Data.Types.Outcome_OK
             and then Del_Res.Deleted_Count = 2,
             "Decode_Delete_Response");

      --  Decode validate schema response (empty catalog -> missing table).
      Pos := 0;
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_OTP_Row_Desc (Resp, Pos);
      Append_Cmd_Complete (Resp, Pos, "SELECT 0");
      Append_Ready (Resp, Pos, PG_Wire.Types.Tx_Idle);
      PG_OTP_Repository.Decode_Validate_Schema_Response
        (Resp (1 .. Pos), Sch_Res, Cons);
      Check (Sch_Res.Has_Ready
             and then Sch_Res.Kind = PG_Data.Schema.Schema_Missing_Table,
             "Decode_Validate_Schema_Response missing table");

      Check (Map_PG_Outcome (PG_Data.Types.Outcome_OK) = Status_OK,
             "Map_PG_Outcome OK");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Not_Found) =
               Status_Challenge_Not_Found,
             "Map_PG_Outcome Not_Found");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Backend_Error) =
               Status_Store_Error,
             "Map_PG_Outcome Backend_Error");

      Put_Line ("  PASS: Test_Store");
   end Test_Store;

   procedure Test_Handoff is
      Now       : constant Timestamp_Seconds := 1_700_000_000;
      Subj      : constant Bounded_Subject :=
        App_Session_Management.Types.Make_Subject ("carol@example.com");
      Sess_Pol  : constant App_Session_Management.Lifecycle.Session_Policy :=
        App_Session_Management.Lifecycle.Default_Fixed_Policy;
      Cookie_C  : constant App_Session_Management.Cookies.Cookie_Config :=
        App_Session_Management.Cookies.Default_Cookie_Config;
      Sess_E    : constant App_Session_Management.Tokens.Entropy_Bytes :=
        Make_Entropy (16#77#);
      Zero_S_E  : constant App_Session_Management.Tokens.Entropy_Bytes :=
        [others => 0];
      Ch        : Challenge_Record;
      Upd_Ch    : Challenge_Record;
      Upd_Ch2   : Challenge_Record;
      Raw       : Bounded_Secret;
      Work      : Bounded_Secret;
      Handoff   : Session_Handoff;
      Sess      : App_Session_Management.Lifecycle.Session_Record;
      Upd_Sess  : App_Session_Management.Lifecycle.Session_Record;
      Raw_Tok   : App_Session_Management.Types.Bounded_Token;
      Set_Cook  : App_Session_Management.Types.Bounded_Set_Cookie;
      Sess_Stat : App_Session_Management.Types.Session_Status;
      Persist   : Boolean;
      Emit_SC   : Boolean;
      S         : OTP_Status;
   begin
      Put_Line ("Running Test_Handoff...");

      --  Two-step Verify_For_Handoff -> Issue_Session_From_Handoff.
      Create_Challenge (Make_Id_Entropy (16#61#), Make_Entropy (16#62#),
                        Subj, Kind_Numeric_OTP, Now, Default_Numeric_Policy,
                        Ch, Raw, S);
      Check (S = Status_OK, "create challenge for two-step handoff");

      Work := Raw;
      Verify_For_Handoff (Ch, Work, Now + 15, Upd_Ch, Persist, Handoff, S);
      Check (S = Status_OK and then Persist and then Work = Empty_Secret
             and then Is_Valid_Handoff (Handoff) and then Upd_Ch.Consumed,
             "Verify_For_Handoff succeeds");

      Issue_Session_From_Handoff
        (Handoff, Sess_E, False, App_Session_Management.Types.Empty_Metadata,
         Sess_Pol, Cookie_C, Sess, Raw_Tok, Set_Cook, Sess_Stat, S);
      Check (S = Status_OK
             and then Sess_Stat = App_Session_Management.Types.Status_OK
             and then Sess.Subject = Subj
             and then Sess.Created_At = Now + 15
             and then Set_Cook.Length > 0,
             "Issue_Session_From_Handoff succeeds");

      --  Direct Flow.Issue_Session handoff without any type conversions.
      App_Session_Management.Flow.Issue_Session
        (Entropy      => Sess_E,
         Subject      => Handoff.Subject,
         Has_Metadata => False,
         Metadata     => App_Session_Management.Types.Empty_Metadata,
         Now          => Handoff.Verified_At,
         Policy       => Sess_Pol,
         Cookie_Cfg   => Cookie_C,
         Session      => Upd_Sess,
         Raw_Token    => Raw_Tok,
         Set_Cookie   => Set_Cook,
         Status       => Sess_Stat);
      Check (Sess_Stat = App_Session_Management.Types.Status_OK
             and then Upd_Sess.Subject = Subj
             and then Upd_Sess.Created_At = Now + 15,
             "direct Flow.Issue_Session handoff succeeds");

      --  Issued session validates cleanly through app_session_management.
      App_Session_Management.Flow.Complete_Validation
        (Sess, Raw_Tok, Now + 20, Sess_Pol, Cookie_C,
         Upd_Sess, Persist, Emit_SC, Set_Cook, Sess_Stat);
      Check (Sess_Stat = App_Session_Management.Types.Status_OK,
             "issued session validates in app_session_management");

      --  One-shot Complete_Login_With_OTP (success + replay + wrong code).
      Create_Challenge (Make_Id_Entropy (16#81#), Make_Entropy (16#82#),
                        Subj, Kind_Magic_Token, Now, Default_Magic_Link_Policy,
                        Ch, Raw, S);
      Check (S = Status_OK, "create magic-link challenge for one-shot login");

      --  Atomic rollback when session issuance fails (all-zero entropy).
      Work := Raw;
      Complete_Login_With_OTP
        (Ch, Work, Zero_S_E, False,
         App_Session_Management.Types.Empty_Metadata,
         Now + 10, Sess_Pol, Cookie_C,
         Upd_Ch, Persist, Sess, Raw_Tok, Set_Cook, Sess_Stat, S);
      Check (S = Status_Session_Error
             and then Work = Empty_Secret
             and then not Persist
             and then Upd_Ch = Ch
             and then not Upd_Ch.Consumed
             and then Sess = App_Session_Management.Lifecycle.Empty_Session
             and then Raw_Tok.Length = 0
             and then Set_Cook.Length = 0,
             "atomic rollback preserves unconsumed challenge");

      --  Success path consumes challenge and issues session.
      Work := Raw;
      Complete_Login_With_OTP
        (Ch, Work, Sess_E, False,
         App_Session_Management.Types.Empty_Metadata,
         Now + 10, Sess_Pol, Cookie_C,
         Upd_Ch, Persist, Sess, Raw_Tok, Set_Cook, Sess_Stat, S);
      Check (S = Status_OK and then Persist and then Work = Empty_Secret
             and then Upd_Ch.Consumed and then Sess.Subject = Subj,
             "Complete_Login_With_OTP success");

      --  Replay rejected with no session issued.
      Work := Raw;
      Complete_Login_With_OTP
        (Upd_Ch, Work, Sess_E, False,
         App_Session_Management.Types.Empty_Metadata,
         Now + 11, Sess_Pol, Cookie_C,
         Upd_Ch2, Persist, Sess, Raw_Tok, Set_Cook, Sess_Stat, S);
      Check (S = Status_Challenge_Consumed and then not Persist
             and then Work = Empty_Secret
             and then Upd_Ch2 = Upd_Ch
             and then Sess = App_Session_Management.Lifecycle.Empty_Session
             and then Raw_Tok.Length = 0
             and then Set_Cook.Length = 0,
             "Complete_Login_With_OTP rejects replay");

      Put_Line ("  PASS: Test_Handoff");
   end Test_Handoff;

begin
   Test_Types;
   Test_Codes;
   Test_Challenges;
   Test_Store;
   Test_Handoff;
   Put_Line ("ALL ONE_TIME_CODE TESTS PASSED.");
end Test_One_Time_Code;
