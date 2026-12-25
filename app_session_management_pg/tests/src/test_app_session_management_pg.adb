--  Test suite for App_Session_Management_PG (PostgreSQL session adapter).

with Ada.Text_IO;                        use Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Schema;
with PG_Data.CRUD_SQL;
with App_Session_Management.Types;       use App_Session_Management.Types;
with App_Session_Management.Tokens;      use App_Session_Management.Tokens;
with App_Session_Management.Lifecycle;   use App_Session_Management.Lifecycle;
with App_Session_Management_PG.Store;    use App_Session_Management_PG.Store;

procedure Test_App_Session_Management_PG is
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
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
   procedure Append_Session_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count);
   procedure Append_Session_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Hash     : PG_Wire.Types.Octet_Array;
      Subject  : String;
      Created  : Interfaces.Integer_64;
      Seen     : Interfaces.Integer_64;
      Expires  : Interfaces.Integer_64;
      Abs_Exp  : Interfaces.Integer_64;
      Revoked  : Boolean;
      Rev_Null : Boolean;
      Rev_At   : Interfaces.Integer_64;
      Meta_Has : Boolean;
      Meta_Str : String);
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

   procedure Append_Session_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 9);
      for I in 1 .. 9 loop
         declare
            Col : PG_Data.CRUD_SQL.Entity_Metadata renames
              Session_Table_Metadata;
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
   end Append_Session_Row_Desc;

   procedure Append_Session_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Hash     : PG_Wire.Types.Octet_Array;
      Subject  : String;
      Created  : Interfaces.Integer_64;
      Seen     : Interfaces.Integer_64;
      Expires  : Interfaces.Integer_64;
      Abs_Exp  : Interfaces.Integer_64;
      Revoked  : Boolean;
      Rev_Null : Boolean;
      Rev_At   : Interfaces.Integer_64;
      Meta_Has : Boolean;
      Meta_Str : String)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Sub : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String (Subject);
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 9);

      --  1: token_hash
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Hash'Length));
      P := P + 4;
      if Hash'Length > 0 then
         Pay (P .. P + Hash'Length - 1) := Hash;
         P := P + Hash'Length;
      end if;

      --  2: subject
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Sub'Length));
      P := P + 4;
      if Sub'Length > 0 then
         Pay (P .. P + Sub'Length - 1) := Sub;
         P := P + Sub'Length;
      end if;

      --  3..6: timestamps
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Created);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Seen);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Expires);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Abs_Exp);
      P := P + 12;

      --  7: revoked
      PG_Wire.Codec.Encode_Int32 (Pay, P, 1);
      Pay (P + 4) := (if Revoked then 1 else 0);
      P := P + 5;

      --  8: revoked_at
      if Rev_Null then
         PG_Wire.Codec.Encode_Int32 (Pay, P, -1);
         P := P + 4;
      else
         PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
         PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Rev_At);
         P := P + 12;
      end if;

      --  9: metadata
      if not Meta_Has then
         PG_Wire.Codec.Encode_Int32 (Pay, P, -1);
         P := P + 4;
      else
         declare
            M : constant PG_Wire.Types.Octet_Array :=
              PG_Wire.Types.From_String (Meta_Str);
         begin
            PG_Wire.Codec.Encode_Int32
              (Pay, P, Interfaces.Integer_32 (M'Length));
            P := P + 4;
            if M'Length > 0 then
               Pay (P .. P + M'Length - 1) := M;
               P := P + M'Length;
            end if;
         end;
      end if;

      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Data_Row, Pay (1 .. P - 1));
   end Append_Session_Data_Row;

   procedure Test_Store is
      Us       : Interfaces.Integer_64;
      Sec      : Timestamp_Seconds;
      S        : Session_Status;
      Ent      : constant Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I + 7)];
      Subj     : constant Bounded_Subject := Make_Subject ("user-99");
      Meta     : constant Bounded_Metadata := Make_Metadata ("org=acme");
      T0       : constant Timestamp_Seconds := 1_700_000_000;
      Sess     : Session_Record;
      Tok      : Bounded_Token;
      Out_Buf  : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      DS       : PG_Data.Types.Data_Status;
      Resp     : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      R_Pos    : PG_Wire.Types.Byte_Count := 0;
      Consumed : PG_Wire.Types.Byte_Count;
      E_Res    : PG_Session_Repository.Entity_Result;
      D_Res    : PG_Session_Repository.Delete_Result;
      Sch_Res  : PG_Data.Schema.Schema_Validation_Result;
      C_Us     : Interfaces.Integer_64;
      E_Us     : Interfaces.Integer_64;
      A_Us     : Interfaces.Integer_64;
   begin
      --  Timestamp conversion boundaries and round-trip.
      Unix_Seconds_To_PG_Micros (0, Us, S);
      Check (S = Status_OK and then Us = Min_PG_Micros, "epoch 0 -> PG");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = 0, "epoch 0 round-trip");

      Unix_Seconds_To_PG_Micros (PG_Epoch_Offset_Seconds, Us, S);
      Check (S = Status_OK and then Us = 0, "PG epoch -> 0");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = PG_Epoch_Offset_Seconds,
             "PG epoch round-trip");

      Unix_Seconds_To_PG_Micros (Max_PG_Unix_Seconds, Us, S);
      Check (S = Status_OK and then Us = Max_PG_Micros, "max PG -> micros");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = Max_PG_Unix_Seconds,
             "max PG round-trip");

      Unix_Seconds_To_PG_Micros (Max_PG_Unix_Seconds + 1, Us, S);
      Check (S = Status_Timestamp_Overflow, "post-9999 rejected");

      PG_Micros_To_Unix_Seconds (Min_PG_Micros - 1, Sec, S);
      Check (S = Status_Timestamp_Overflow, "pre-1970 rejected");

      PG_Micros_To_Unix_Seconds (123, Sec, S);
      Check (S = Status_Invalid_Argument, "sub-second micros rejected");

      Check (PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata
               (Session_Table_Metadata),
             "Session_Table_Metadata valid");

      Create_Session
        (Ent, Subj, True, Meta, T0, Default_Sliding_Policy, Sess, Tok, S);
      Check (S = Status_OK, "create session for store");

      --  Encode all repository queries cleanly.
      PG_Session_Repository.Encode_Validate_Schema (Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Validate_Schema");
      PG_Session_Repository.Encode_Insert (Sess, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Insert");
      PG_Session_Repository.Encode_Find_By_Id
        (Sess.Token_Hash, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Find_By_Id");
      PG_Session_Repository.Encode_Update
        (Sess.Token_Hash, Sess, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Update");
      PG_Session_Repository.Encode_Delete (Sess.Token_Hash, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete");
      Encode_Delete_Expired_Query (T0, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete_Expired_Query");

      --  Decode valid session row (non-null metadata, null revoked_at).
      Unix_Seconds_To_PG_Micros (T0, C_Us, S);
      Check (S = Status_OK, "C_Us");
      Unix_Seconds_To_PG_Micros (T0 + 1800, E_Us, S);
      Check (S = Status_OK, "E_Us");
      Unix_Seconds_To_PG_Micros (T0 + 86_400, A_Us, S);
      Check (S = Status_OK, "A_Us");

      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash, "user-99", C_Us, C_Us, E_Us, A_Us,
         False, True, 0, True, "org=acme");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_OK
             and then Session_Invariant (E_Res.Entity)
             and then E_Res.Entity = Sess,
             "Decode_Find_By_Id_Response round-trip");

      --  Decode corrupted row: bad hash length (31 bytes).
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash (1 .. 31), "user-99", C_Us, C_Us,
         E_Us, A_Us, False, True, 0, False, "");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject 31-byte token_hash from DB");

      --  Decode corrupted row: revoked=False with non-null revoked_at.
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash, "user-99", C_Us, C_Us,
         E_Us, A_Us, False, False, C_Us, False, "");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject unrevoked row with revoked_at");

      --  Decode Delete response.
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Cmd_Complete (Resp, R_Pos, "DELETE 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);
      PG_Session_Repository.Decode_Delete_Response
        (Resp (1 .. R_Pos), D_Res, Consumed);
      Check (D_Res.Outcome = PG_Data.Types.Outcome_OK
             and then D_Res.Deleted_Count = 1,
             "Decode_Delete_Response");

      --  Outcome mapper sanity check (also keep Sch_Res exercised).
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_OK) = Status_OK,
             "Map_PG_Outcome OK");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Not_Found) =
               Status_Cookie_Not_Found,
             "Map_PG_Outcome Not_Found");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Protocol_Error) =
               Status_Store_Error,
             "Map_PG_Outcome Error");
      --  Decode schema validation response (0 rows -> Schema_Missing_Table).
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 0");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);
      PG_Session_Repository.Decode_Validate_Schema_Response
        (Resp (1 .. R_Pos), Sch_Res, Consumed);
      Check (Sch_Res.Has_Ready
             and then Sch_Res.Kind = PG_Data.Schema.Schema_Missing_Table,
             "Decode_Validate_Schema_Response missing table");

      Put_Line ("PASS: Test_Store");
   end Test_Store;

begin
   Test_Store;
   Put_Line ("ALL APP_SESSION_MANAGEMENT_PG TESTS PASSED");
end Test_App_Session_Management_PG;
