--  Test suite for One_Time_Code_PG (PostgreSQL OTP adapter).

with Ada.Text_IO;               use Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Schema;
with PG_Data.CRUD_SQL;
with One_Time_Code.Types;       use One_Time_Code.Types;
with One_Time_Code.Challenges;  use One_Time_Code.Challenges;
with One_Time_Code_PG.Store;    use One_Time_Code_PG.Store;

procedure Test_One_Time_Code_PG is
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;
   use type PG_Wire.Types.Octet_Array;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type PG_Data.Schema.Schema_Validation_Kind;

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
   procedure Test_Store;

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

   procedure Test_Store is
      Now     : constant Timestamp_Seconds := 1_700_000_000;
      Subj    : constant Bounded_Subject :=
        Make_Subject ("bob@example.com");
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
      Asm_S   : OTP_Status;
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
      Unix_Seconds_To_PG_Micros
        (Ch.Created_At, Cr_Us, Asm_S);
      Check (Asm_S = Status_OK, "Cr_Us");
      Unix_Seconds_To_PG_Micros
        (Ch.Expires_At, Ex_Us, Asm_S);
      Check (Asm_S = Status_OK, "Ex_Us");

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
      Unix_Seconds_To_PG_Micros
        (Ch_Done.Consumed_At, Co_Us, Asm_S);
      Check (Asm_S = Status_OK, "Co_Us");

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

begin
   Test_Store;
   Put_Line ("ALL ONE_TIME_CODE_PG TESTS PASSED");
end Test_One_Time_Code_PG;
