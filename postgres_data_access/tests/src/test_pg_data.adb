--  Test suite for PG_Data (Types, Values, Protocol, Query, Schema, CRUD).

with Ada.Text_IO;       use Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;     use PG_Wire.Types;
with PG_Wire.Codec;     use PG_Wire.Codec;
with PG_Wire.Frontend;  use PG_Wire.Frontend;
with PG_Wire.Backend;   use PG_Wire.Backend;
with PG_Data.Types;     use PG_Data.Types;
with PG_Data.Values;    use PG_Data.Values;
with PG_Data.Protocol;  use PG_Data.Protocol;
with PG_Data.Query;     use PG_Data.Query;
with PG_Data.Schema;    use PG_Data.Schema;
with PG_Data.CRUD_SQL;  use PG_Data.CRUD_SQL;
with PG_Data.JSONB;     use PG_Data.JSONB;
with PG_Data.Join;      use PG_Data.Join;
with PG_Data.Postgres;  use PG_Data.Postgres;
with PG_Pooler.Types;   use PG_Pooler.Types;
with PG_Pooler.Pool;    use PG_Pooler.Pool;
with Spark_Repo_Verify; use Spark_Repo_Verify;
with Spark_ORM_Verify;  use Spark_ORM_Verify;

procedure Test_PG_Data is
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Append_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Tag     : Octet;
      Payload : Octet_Array);
   procedure Append_Row_Desc_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Cols    : Column_Meta_Array;
      Count   : Column_Count_Type);
   procedure Append_Data_Row_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Cells   : Nullable_Span_Array;
      Val_Buf : Octet_Array);
   procedure Append_Cmd_Complete
     (Buf : in out Octet_Array;
      Pos : in out Byte_Count;
      Tag : String);
   procedure Append_Ready
     (Buf : in out Octet_Array;
      Pos : in out Byte_Count;
      Tx  : Transaction_Status);
   procedure Append_Error_Frame
     (Buf      : in out Octet_Array;
      Pos      : in out Byte_Count;
      SQLSTATE : String;
      Message  : String;
      Constr   : String := "");
   procedure Test_Types_And_Values;
   procedure Test_Protocol_And_Framing;
   procedure Test_Custom_Query;
   procedure Test_Schema_Validation;
   procedure Test_Crud_Repository;
   procedure Test_Pooler_Integration;
   procedure Test_JSONB_Codec;
   procedure Test_Typed_Join;
   procedure Test_Postgres_Upsert;
   procedure Test_Postgres_Skip_Locked;
   procedure Test_Postgres_TTL_Cleanup;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   procedure Append_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Tag     : Octet;
      Payload : Octet_Array)
   is
      Off : constant Byte_Index := Buf'First + Pos;
   begin
      Write_Typed_Header (Buf, Off, Tag, Payload'Length);
      if Payload'Length > 0 then
         Buf (Off + 5 .. Off + 4 + Payload'Length) := Payload;
      end if;
      Pos := Pos + 5 + Payload'Length;
   end Append_Frame;

   procedure Append_Row_Desc_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Cols    : Column_Meta_Array;
      Count   : Column_Count_Type)
   is
      Pay : Octet_Array (1 .. 1024) := [others => 0];
      P   : Cursor_Index := 3;
      Nxt : Cursor_Index;
      W   : Wire_Status;
   begin
      Encode_Int16 (Pay, 1, Int16 (Count));
      for I in 1 .. Count loop
         Encode_CString
           (Cols (I).Name.Data (1 .. Cols (I).Name.Length),
            Pay, P, Nxt, W);
         Check (Is_OK (W), "row desc name");
         P := Nxt;
         Encode_UInt32 (Pay, P, 0);
         Encode_Int16 (Pay, P + 4, Int16 (I));
         Encode_UInt32 (Pay, P + 6, Cols (I).Type_OID);
         Encode_Int16 (Pay, P + 10, 4);
         Encode_Int32 (Pay, P + 12, -1);
         Encode_Int16 (Pay, P + 16, To_Wire (Cols (I).Format));
         P := P + 18;
      end loop;
      Append_Frame (Buf, Pos, Backend_Tag_Row_Description, Pay (1 .. P - 1));
   end Append_Row_Desc_Frame;

   procedure Append_Data_Row_Frame
     (Buf     : in out Octet_Array;
      Pos     : in out Byte_Count;
      Cells   : Nullable_Span_Array;
      Val_Buf : Octet_Array)
   is
      Pay : Octet_Array (1 .. 1024) := [others => 0];
      P   : Cursor_Index := 3;
   begin
      Encode_Int16 (Pay, 1, Int16 (Cells'Length));
      for I in Cells'Range loop
         if Cells (I).Is_Null then
            Encode_Int32 (Pay, P, -1);
            P := P + 4;
         else
            Encode_Int32 (Pay, P, Int32 (Cells (I).Span.Length));
            P := P + 4;
            if Cells (I).Span.Length > 0 then
               Pay (P .. P + Cells (I).Span.Length - 1) :=
                 Val_Buf (Cells (I).Span.First ..
                          Cells (I).Span.First + Cells (I).Span.Length - 1);
               P := P + Cells (I).Span.Length;
            end if;
         end if;
      end loop;
      Append_Frame (Buf, Pos, Backend_Tag_Data_Row, Pay (1 .. P - 1));
   end Append_Data_Row_Frame;

   procedure Append_Cmd_Complete
     (Buf : in out Octet_Array;
      Pos : in out Byte_Count;
      Tag : String)
   is
      Pay : Octet_Array (1 .. 128) := [others => 0];
      Nxt : Cursor_Index;
      W   : Wire_Status;
   begin
      Encode_CString (From_String (Tag), Pay, 1, Nxt, W);
      Check (Is_OK (W), "cmd complete tag");
      Append_Frame
        (Buf, Pos, Backend_Tag_Command_Complete, Pay (1 .. Nxt - 1));
   end Append_Cmd_Complete;

   procedure Append_Ready
     (Buf : in out Octet_Array;
      Pos : in out Byte_Count;
      Tx  : Transaction_Status)
   is
      Pay : constant Octet_Array (1 .. 1) := [1 => To_Wire (Tx)];
   begin
      Append_Frame (Buf, Pos, Backend_Tag_Ready_For_Query, Pay);
   end Append_Ready;

   procedure Append_Error_Frame
     (Buf      : in out Octet_Array;
      Pos      : in out Byte_Count;
      SQLSTATE : String;
      Message  : String;
      Constr   : String := "")
   is
      Pay : Octet_Array (1 .. 512) := [others => 0];
      P   : Cursor_Index := 1;
      Nxt : Cursor_Index;
      W   : Wire_Status;
   begin
      Pay (P) := Err_Field_Severity_Unloc;
      Encode_CString (From_String ("ERROR"), Pay, P + 1, Nxt, W);
      Check (Is_OK (W), "err sev");
      P := Nxt;

      Pay (P) := Err_Field_Code;
      Encode_CString (From_String (SQLSTATE), Pay, P + 1, Nxt, W);
      Check (Is_OK (W), "err sqlstate");
      P := Nxt;

      Pay (P) := Err_Field_Message;
      Encode_CString (From_String (Message), Pay, P + 1, Nxt, W);
      Check (Is_OK (W), "err message");
      P := Nxt;

      if Constr'Length > 0 then
         Pay (P) := Err_Field_Constraint_Name;
         Encode_CString (From_String (Constr), Pay, P + 1, Nxt, W);
         Check (Is_OK (W), "err constr");
         P := Nxt;
      end if;

      Pay (P) := 0;
      Append_Frame (Buf, Pos, Backend_Tag_Error_Response, Pay (1 .. P));
   end Append_Error_Frame;

   procedure Test_Types_And_Values is
      Id     : Bounded_Ident;
      Status : Data_Status;
      Params : Param_List;
      Row    : Row_View;
      Buf    : Octet_Array (1 .. 256) := [others => 0];

      V_Bool   : Boolean;
      V_I16    : Int16;
      V_I32    : Int32;
      V_I64    : Int64;
      V_OID    : OID;
      V_Text   : String (1 .. 16);
      V_Bytes  : Octet_Array (1 .. 16);
      V_UUID   : UUID_Bytes;
      V_Ts     : Int64;
      V_Ident  : Bounded_Ident;
      Len      : Natural;
      Is_Null  : Boolean;

      Sample_UUID : constant UUID_Bytes :=
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];

      Err_Info    : Backend_Error_Info;
      Err_Payload : Octet_Array (1 .. 128) := [others => 0];
      Err_Fields  : Error_Notice_Fields;
      Next_Pos    : Cursor_Index;
      W_Status    : Wire_Status;
   begin
      To_Ident ("users_2026", Id, Status);
      Check (Status = Data_OK and then Id.Length = 10, "valid ident");
      To_Ident ("1bad", Id, Status);
      Check (Status = Data_Invalid_Identifier, "leading digit rejected");
      To_Ident ("bad-name", Id, Status);
      Check (Status = Data_Invalid_Identifier, "hyphen rejected");
      To_Ident ("", Id, Status);
      Check (Status = Data_Invalid_Identifier, "empty ident rejected");

      Check (Classify_SQLSTATE ("23505") = Constraint_Unique, "23505");
      Check (Classify_SQLSTATE ("23503") = Constraint_Foreign_Key, "23503");
      Check (Classify_SQLSTATE ("23502") = Constraint_Not_Null, "23502");
      Check (Classify_SQLSTATE ("23514") = Constraint_Check, "23514");
      Check (Classify_SQLSTATE ("23P01") = Constraint_Exclusion, "23P01");
      Check (Classify_SQLSTATE ("42P01") = Constraint_None, "42P01");
      Check (Tx_Status_Char (Tx_Idle) = 'I'
             and then Tx_Status_Char (Tx_In_Transaction) = 'T'
             and then Tx_Status_Char (Tx_Failed_Transaction) = 'E',
             "tx status char");

      Err_Payload (1) := Err_Field_Code;
      Encode_CString (From_String ("23505"), Err_Payload, 2, Next_Pos,
                      W_Status);
      Check (Is_OK (W_Status), "err code");
      Err_Payload (Next_Pos) := Err_Field_Message;
      Encode_CString (From_String ("duplicate key"), Err_Payload,
                      Next_Pos + 1, Next_Pos, W_Status);
      Check (Is_OK (W_Status), "err msg");
      Err_Payload (Next_Pos) := Err_Field_Constraint_Name;
      Encode_CString (From_String ("users_email_key"), Err_Payload,
                      Next_Pos + 1, Next_Pos, W_Status);
      Check (Is_OK (W_Status), "err constraint");
      Err_Payload (Next_Pos) := 0;
      Decode_Error_Or_Notice (Err_Payload (1 .. Next_Pos), Err_Fields,
                              W_Status);
      Check (Is_OK (W_Status), "decode error payload");
      Populate_Backend_Error (Err_Payload (1 .. Next_Pos), Err_Fields,
                              Err_Info);
      Check (Is_Constraint_Violation (Err_Info)
             and then Err_Info.Constraint_Kind = Constraint_Unique
             and then Ident_Equals (Err_Info.Constraint_Name,
                                    Make_Ident ("users_email_key")),
             "populate backend error");

      Clear (Params);
      Bind_Bool (Params, True, Status);
      Check (Status = Data_OK, "bind bool");
      Bind_Int16 (Params, -123, Status);
      Check (Status = Data_OK, "bind i16");
      Bind_Int32 (Params, 456_789, Status);
      Check (Status = Data_OK, "bind i32");
      Bind_Int64 (Params, Int64'First, Status);
      Check (Status = Data_OK, "bind i64 min");
      Bind_OID (Params, OID_Text, Status);
      Check (Status = Data_OK, "bind oid");
      Bind_String (Params, "hello", Status);
      Check (Status = Data_OK, "bind string");
      Bind_Bytea (Params, [16#AA#, 16#BB#], Status);
      Check (Status = Data_OK, "bind bytea");
      Bind_UUID (Params, Sample_UUID, Status);
      Check (Status = Data_OK, "bind uuid");
      Bind_Timestamp (Params, 999_999, Status);
      Check (Status = Data_OK, "bind ts");
      Bind_Null (Params, OID_Text, Status);
      Check (Status = Data_OK and then Params.Count = 10, "bind null");
      Check (Is_Valid_Params (Params), "valid params invariant");

      Row.Has_Meta     := True;
      Row.Column_Count := 10;

      Row.Meta (1)   := (Name => Make_Ident ("b"), Type_OID => OID_Bool,
                         Format => Format_Binary, Name_Truncated => False);
      Buf (1)        := 1;
      Row.Values (1) := (Is_Null => False, Span => (First => 1, Length => 1));

      Row.Meta (2)   := (Name => Make_Ident ("i16"), Type_OID => OID_Int2,
                         Format => Format_Binary, Name_Truncated => False);
      Encode_Int16 (Buf, 2, -123);
      Row.Values (2) := (Is_Null => False, Span => (First => 2, Length => 2));

      Row.Meta (3)   := (Name => Make_Ident ("i32"), Type_OID => OID_Int4,
                         Format => Format_Binary, Name_Truncated => False);
      Encode_Int32 (Buf, 4, 456_789);
      Row.Values (3) := (Is_Null => False, Span => (First => 4, Length => 4));

      Row.Meta (4)   := (Name => Make_Ident ("i64"), Type_OID => OID_Int8,
                         Format => Format_Text, Name_Truncated => False);
      declare
         Min_Txt : constant Octet_Array :=
           From_String ("-9223372036854775808");
      begin
         Buf (8 .. 8 + Min_Txt'Length - 1) := Min_Txt;
         Row.Values (4) :=
           (Is_Null => False,
            Span    => (First => 8, Length => Min_Txt'Length));
      end;

      Row.Meta (5)   := (Name => Make_Ident ("o"), Type_OID => OID_OID,
                         Format => Format_Text, Name_Truncated => False);
      declare
         Oid_Txt : constant Octet_Array := From_String ("25");
      begin
         Buf (30 .. 31) := Oid_Txt;
         Row.Values (5) :=
           (Is_Null => False, Span => (First => 30, Length => 2));
      end;

      Row.Meta (6)   := (Name => Make_Ident ("txt"), Type_OID => OID_Text,
                         Format => Format_Binary, Name_Truncated => False);
      Buf (32 .. 36) := From_String ("hello");
      Row.Values (6) := (Is_Null => False, Span => (First => 32, Length => 5));

      Row.Meta (7)   := (Name => Make_Ident ("bin"), Type_OID => OID_Bytea,
                         Format => Format_Binary, Name_Truncated => False);
      Buf (37 .. 38) := [16#AA#, 16#BB#];
      Row.Values (7) := (Is_Null => False, Span => (First => 37, Length => 2));

      Row.Meta (8)   := (Name => Make_Ident ("uid"), Type_OID => OID_UUID,
                         Format => Format_Binary, Name_Truncated => False);
      Buf (39 .. 54) := Sample_UUID;
      Row.Values (8) :=
        (Is_Null => False, Span => (First => 39, Length => 16));

      Row.Meta (9)   :=
        (Name => Make_Ident ("ts"), Type_OID => OID_Timestamptz,
         Format => Format_Binary, Name_Truncated => False);
      Encode_Int64 (Buf, 55, 999_999);
      Row.Values (9) := (Is_Null => False, Span => (First => 55, Length => 8));

      Row.Meta (10)   := (Name => Make_Ident ("nul"), Type_OID => OID_Text,
                          Format => Format_Binary, Name_Truncated => False);
      Row.Values (10) := (Is_Null => True, Span => (First => 1, Length => 0));

      Read_Bool (Row, Buf, 1, False, V_Bool, Is_Null, Status);
      Check (Status = Data_OK and then V_Bool, "read bool");
      Read_Int16 (Row, Buf, 2, False, V_I16, Is_Null, Status);
      Check (Status = Data_OK and then V_I16 = -123, "read i16");
      Read_Int32 (Row, Buf, 3, False, V_I32, Is_Null, Status);
      Check (Status = Data_OK and then V_I32 = 456_789, "read i32");
      Read_Int64 (Row, Buf, 4, False, V_I64, Is_Null, Status);
      Check (Status = Data_OK and then V_I64 = Int64'First,
             "read i64 min txt");
      Read_OID (Row, Buf, 5, False, V_OID, Is_Null, Status);
      Check (Status = Data_OK and then V_OID = OID_Text, "read oid txt");
      Read_Text (Row, Buf, 6, False, V_Text, Len, Is_Null, Status);
      Check (Status = Data_OK and then Len = 5
             and then V_Text (1 .. 5) = "hello", "read text");
      Read_Ident (Row, Buf, 6, False, V_Ident, Is_Null, Status);
      Check (Status = Data_OK
             and then Ident_Equals (V_Ident, Make_Ident ("hello")),
             "read ident");
      Read_Bytes (Row, Buf, 7, False, V_Bytes, Len, Is_Null, Status);
      Check (Status = Data_OK and then Len = 2 and then V_Bytes (1) = 16#AA#,
             "read bytes");
      Read_UUID (Row, Buf, 8, False, V_UUID, Is_Null, Status);
      Check (Status = Data_OK and then V_UUID = Sample_UUID, "read uuid");
      Read_Timestamp (Row, Buf, 9, False, V_Ts, Is_Null, Status);
      Check (Status = Data_OK and then V_Ts = 999_999, "read timestamp");

      Read_Text (Row, Buf, 10, False, V_Text, Len, Is_Null, Status);
      Check (Status = Data_Unexpected_Null, "unexpected null rejected");
      Read_Text (Row, Buf, 10, True, V_Text, Len, Is_Null, Status);
      Check (Status = Data_OK and then Is_Null and then Len = 0,
             "nullable column accepted");

      declare
         Tiny_Str : String (1 .. 2);
      begin
         Read_Text (Row, Buf, 6, False, Tiny_Str, Len, Is_Null, Status);
         Check (Status = Data_Buffer_Overflow,
                "small dest buffer overflow");
      end;

      Put_Line ("PASS: Test_Types_And_Values");
   end Test_Types_And_Values;

   procedure Test_Protocol_And_Framing is
      Params      : Param_List;
      Wire_Out    : Octet_Array (1 .. 512) := [others => 0];
      Last        : Byte_Count;
      Status      : Data_Status;
      Safe        : Boolean;
      Frame_Cnt   : Natural;
      Named_Buf   : Octet_Array (1 .. 256) := [others => 0];
      Seg         : Byte_Count;
      W_Status    : Wire_Status;

      Resp        : Octet_Array (1 .. 512) := [others => 0];
      Resp_Len    : Byte_Count := 0;
      Cmd_Res     : Command_Result;
      Consumed    : Byte_Count;

      Ex          : Query_Exchange;
      Ev          : Exchange_Event;
      Row         : Row_View;
   begin
      Clear (Params);
      Bind_Int32 (Params, 42, Status);
      Check (Status = Data_OK, "bind 42");
      Encode_Query
        (From_String ("SELECT id FROM t WHERE id = $1"),
         Params, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode query");
      Verify_Pooler_Safe_Batch
        (Wire_Out (1 .. Last), Safe, Frame_Cnt, Status);
      Check (Status = Data_OK and then Safe and then Frame_Cnt = 5,
             "query batch is pooler safe (unnamed + Sync)");

      --  Named prepared statement must be flagged as unsafe for pooler.
      Encode_Parse
        (From_String ("stmt_1"), From_String ("SELECT 1"), [],
         Named_Buf, Seg, W_Status);
      Check (Is_OK (W_Status), "encode named parse");
      Encode_Sync (Named_Buf (Seg + 1 .. Named_Buf'Last), Last, W_Status);
      Check (Is_OK (W_Status), "encode sync");
      Verify_Pooler_Safe_Batch
        (Named_Buf (1 .. Seg + Last), Safe, Frame_Cnt, Status);
      Check (Status = Data_OK and then not Safe,
             "named statement rejected by pooler safety audit");

      --  Transaction commands emit unnamed extended query + Sync.
      Encode_Transaction_Command (Tx_Cmd_Begin, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode BEGIN");
      Verify_Pooler_Safe_Batch
        (Wire_Out (1 .. Last), Safe, Frame_Cnt, Status);
      Check (Status = Data_OK and then Safe and then Frame_Cnt = 4,
             "BEGIN batch safe");

      --  Backend command framing with interleaved Notice + ReadyForQuery('T').
      Resp_Len := 0;
      Append_Frame (Resp, Resp_Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Resp_Len, Backend_Tag_Bind_Complete, Empty_Octets);
      declare
         Notice_Pay : Octet_Array (1 .. 32) := [others => 0];
         Nxt        : Cursor_Index;
      begin
         Notice_Pay (1) := Err_Field_Message;
         Encode_CString
           (From_String ("ok"), Notice_Pay, 2, Nxt, W_Status);
         Check (Is_OK (W_Status), "notice msg");
         Notice_Pay (Nxt) := 0;
         Append_Frame
           (Resp, Resp_Len, Backend_Tag_Notice_Response,
            Notice_Pay (1 .. Nxt));
      end;
      Append_Cmd_Complete (Resp, Resp_Len, "BEGIN");
      Append_Ready (Resp, Resp_Len, Tx_In_Transaction);

      Decode_Command_Response (Resp (1 .. Resp_Len), Cmd_Res, Consumed);
      Check (Cmd_Res.Outcome = Outcome_OK
             and then Cmd_Res.Has_Ready
             and then Cmd_Res.Tx_Status = Tx_In_Transaction
             and then Consumed = Resp_Len,
             "BEGIN response complete with Tx='T'");

      --  Truncated response (missing ReadyForQuery) must NOT report complete.
      Decode_Command_Response
        (Resp (1 .. Resp_Len - 6), Cmd_Res, Consumed);
      Check (Cmd_Res.Outcome = Outcome_Protocol_Error
             and then not Cmd_Res.Has_Ready
             and then Cmd_Res.Status = Data_Incomplete_Response,
             "missing ReadyForQuery reports incomplete");

      --  Out-of-order frame (BindComplete before ParseComplete) fails.
      Resp_Len := 0;
      Append_Frame (Resp, Resp_Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Begin_Exchange (Ex, Expect_Describe => False);
      Step_Backend (Ex, Resp (1 .. Resp_Len), Ev, Row);
      Check (Ev.Kind = Event_Protocol_Error and then not Ex.Has_Ready,
             "out-of-order BindComplete rejected");

      --  ErrorResponse still waits for ReadyForQuery('E').
      Resp_Len := 0;
      Append_Error_Frame (Resp, Resp_Len, "42P01", "missing relation");
      Begin_Exchange (Ex, Expect_Describe => True);
      Step_Backend (Ex, Resp (1 .. Resp_Len), Ev, Row);
      Check (Ev.Kind = Event_Error_Response and then not Ex.Has_Ready,
             "ErrorResponse waits for ReadyForQuery");
      Append_Ready (Resp, Resp_Len, Tx_Failed_Transaction);
      Step_Backend (Ex, Resp (Ev.Consumed + 1 .. Resp_Len), Ev, Row);
      Check (Ev.Kind = Event_Completed
             and then Ex.Has_Ready
             and then Ex.Phase = Ex_Completed_With_Error
             and then Ex.Tx_Status = Tx_Failed_Transaction,
             "ErrorResponse completes only on ReadyForQuery('E')");

      Put_Line ("PASS: Test_Protocol_And_Framing");
   end Test_Protocol_And_Framing;

   type Pair_Row is record
      Id   : Int64  := 0;
      Name : String (1 .. 16) := [others => ' '];
      Len  : Natural := 0;
   end record;

   Default_Pair : constant Pair_Row :=
     (Id => 0, Name => [others => ' '], Len => 0);

   procedure Map_Pair
     (Row    : Row_View;
      Data   : Octet_Array;
      Item   : out Pair_Row;
      Status : out Data_Status);

   procedure Map_Pair
     (Row    : Row_View;
      Data   : Octet_Array;
      Item   : out Pair_Row;
      Status : out Data_Status)
   is
      Is_Null : Boolean;
   begin
      Item := Default_Pair;
      Read_Int64 (Row, Data, 1, False, Item.Id, Is_Null, Status);
      if Status /= Data_OK then
         return;
      end if;
      Read_Text (Row, Data, 2, False, Item.Name, Item.Len, Is_Null, Status);
   end Map_Pair;

   package Pair_Bounded_Query is new Bounded_Query
     (Row_Type    => Pair_Row,
      Default_Row => Default_Pair,
      Max_Rows    => 2,
      Map_Row     => Map_Pair);

   package Pair_Single_Query is new Single_Query
     (Row_Type    => Pair_Row,
      Default_Row => Default_Pair,
      Map_Row     => Map_Pair);

   procedure Test_Custom_Query is
      Cols    : Column_Meta_Array :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Resp    : Octet_Array (1 .. 1024) := [others => 0];
      Len     : Byte_Count := 0;
      V_Buf   : Octet_Array (1 .. 64) := [others => 0];
      Cells   : Nullable_Span_Array (1 .. 2);
      B_Res   : Pair_Bounded_Query.Query_Result;
      S_Res   : Pair_Single_Query.Single_Result;
      Used    : Byte_Count;
   begin
      Cols (1) := (Name => Make_Ident ("id"), Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (2) := (Name => Make_Ident ("name"), Type_OID => OID_Text,
                   Format => Format_Binary, Name_Truncated => False);

      --  1. Single row result.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 2);
      Encode_Int64 (V_Buf, 1, 77);
      V_Buf (9 .. 13) := From_String ("alice");
      Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
      Cells (2) := (Is_Null => False, Span => (First => 9, Length => 5));
      Append_Data_Row_Frame (Resp, Len, Cells, V_Buf);
      Append_Cmd_Complete (Resp, Len, "SELECT 1");
      Append_Ready (Resp, Len, Tx_Idle);

      Pair_Single_Query.Decode_Response (Resp (1 .. Len), S_Res, Used);
      Check (S_Res.Outcome = Outcome_OK
             and then S_Res.Has_Ready
             and then S_Res.Tx_Status = Tx_Idle
             and then S_Res.Item.Id = 77
             and then S_Res.Item.Len = 5
             and then S_Res.Item.Name (1 .. 5) = "alice"
             and then Used = Len,
             "Single_Query OK");

      Pair_Bounded_Query.Decode_Response (Resp (1 .. Len), B_Res, Used);
      Check (B_Res.Outcome = Outcome_OK
             and then B_Res.Count = 1
             and then B_Res.Rows (1).Id = 77
             and then B_Res.Has_Ready,
             "Bounded_Query 1 row OK");

      --  2. Empty result -> Outcome_Empty / Outcome_Not_Found.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 2);
      Append_Cmd_Complete (Resp, Len, "SELECT 0");
      Append_Ready (Resp, Len, Tx_Idle);

      Pair_Bounded_Query.Decode_Response (Resp (1 .. Len), B_Res, Used);
      Check (B_Res.Outcome = Outcome_Empty
             and then B_Res.Count = 0
             and then B_Res.Has_Ready,
             "Bounded_Query empty");

      Pair_Single_Query.Decode_Response (Resp (1 .. Len), S_Res, Used);
      Check (S_Res.Outcome = Outcome_Not_Found and then S_Res.Has_Ready,
             "Single_Query not found");

      --  3. 3 rows -> Bounded_Query overflow + Single_Query Too_Many_Rows,
      --     both draining cleanly to ReadyForQuery('T').
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 2);
      for R in 1 .. 3 loop
         Encode_Int64 (V_Buf, 1, Int64 (R));
         V_Buf (9 .. 11) := From_String ("bob");
         Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
         Cells (2) := (Is_Null => False, Span => (First => 9, Length => 3));
         Append_Data_Row_Frame (Resp, Len, Cells, V_Buf);
      end loop;
      Append_Cmd_Complete (Resp, Len, "SELECT 3");
      Append_Ready (Resp, Len, Tx_In_Transaction);

      Pair_Bounded_Query.Decode_Response (Resp (1 .. Len), B_Res, Used);
      Check (B_Res.Outcome = Outcome_Buffer_Overflow
             and then B_Res.Status = Data_Row_Limit_Exceeded
             and then B_Res.Has_Ready
             and then B_Res.Tx_Status = Tx_In_Transaction
             and then Used = Len,
             "Bounded_Query overflow still drains to ReadyForQuery");

      Pair_Single_Query.Decode_Response (Resp (1 .. Len), S_Res, Used);
      Check (S_Res.Outcome = Outcome_Too_Many_Rows
             and then S_Res.Has_Ready
             and then S_Res.Tx_Status = Tx_In_Transaction
             and then Used = Len,
             "Single_Query too many rows still drains to ReadyForQuery");

      Put_Line ("PASS: Test_Custom_Query");
   end Test_Custom_Query;

   procedure Test_Schema_Validation is
      Table      : Expected_Table;
      Bad_Table  : Expected_Table;
      Batch_Sch  : Expected_Schema;
      Batch      : Schema_Batch_Validator;
      Wire_Out   : Octet_Array (1 .. 1024) := [others => 0];
      Last       : Byte_Count;
      Status     : Data_Status;
      Safe       : Boolean;
      Frames     : Natural;

      Cat_Cols   : Column_Meta_Array :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Resp       : Octet_Array (1 .. 2048) := [others => 0];
      Len        : Byte_Count := 0;
      V_Buf      : Octet_Array (1 .. 128) := [others => 0];
      Cells      : Nullable_Span_Array (1 .. 3);
      Res        : Schema_Validation_Result;
      Used       : Byte_Count;

      procedure Append_Cat_Row
        (Col_Name : String;
         Type_OID : OID;
         Nullable : Boolean);

      procedure Append_Cat_Row
        (Col_Name : String;
         Type_OID : OID;
         Nullable : Boolean)
      is
         N_Len : constant Natural := Col_Name'Length;
      begin
         V_Buf (1 .. N_Len) := From_String (Col_Name);
         Encode_UInt32 (V_Buf, N_Len + 1, Type_OID);
         V_Buf (N_Len + 5) := (if Nullable then 1 else 0);
         Cells (1) :=
           (Is_Null => False, Span => (First => 1, Length => N_Len));
         Cells (2) :=
           (Is_Null => False, Span => (First => N_Len + 1, Length => 4));
         Cells (3) :=
           (Is_Null => False, Span => (First => N_Len + 5, Length => 1));
         Append_Data_Row_Frame (Resp, Len, Cells, V_Buf);
      end Append_Cat_Row;
   begin
      Table.Schema_Name  := Make_Ident ("public");
      Table.Table_Name   := Make_Ident ("users");
      Table.Column_Count := 2;
      Table.Columns (1)  :=
        (Name => Make_Ident ("id"), Expected_OID => OID_Int8,
         Nullable => False);
      Table.Columns (2)  :=
        (Name => Make_Ident ("email"), Expected_OID => OID_Text,
         Nullable => True);
      Check (Is_Valid_Expected_Table (Table), "valid expected table");
      Check (Catalog_Validate_SQL (1 .. 6) = "SELECT",
             "catalog validation SQL is read-only SELECT");

      Encode_Validate_Table (Table, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode validate table");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Safe, Frames, Status);
      Check (Status = Data_OK and then Safe and then Frames = 5,
             "validate table is pooler-safe unnamed batch");

      Cat_Cols (1) := (Name => Make_Ident ("attname"), Type_OID => OID_Text,
                       Format => Format_Binary, Name_Truncated => False);
      Cat_Cols (2) := (Name => Make_Ident ("atttypid"), Type_OID => OID_OID,
                       Format => Format_Binary, Name_Truncated => False);
      Cat_Cols (3) := (Name => Make_Ident ("nullable"), Type_OID => OID_Bool,
                       Format => Format_Binary, Name_Truncated => False);

      --  1. Valid table (including an extra unvalidated DB column).
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cat_Row ("id", OID_Int8, False);
      Append_Cat_Row ("email", OID_Text, True);
      Append_Cat_Row ("extra_col", OID_Bool, True);
      Append_Cmd_Complete (Resp, Len, "SELECT 3");
      Append_Ready (Resp, Len, Tx_Idle);

      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Valid
             and then Res.Has_Ready
             and then Res.Tx_Status = Tx_Idle
             and then Res.Observed_Column_Count = 3
             and then Used = Len,
             "schema valid with extra DB column");

      --  2. Missing table (0 rows).
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cmd_Complete (Resp, Len, "SELECT 0");
      Append_Ready (Resp, Len, Tx_Idle);

      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Missing_Table and then Res.Has_Ready,
             "schema missing table");

      --  3. Missing column.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cat_Row ("id", OID_Int8, False);
      Append_Cmd_Complete (Resp, Len, "SELECT 1");
      Append_Ready (Resp, Len, Tx_Idle);

      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Missing_Column
             and then Res.Mismatch_Column_Index = 2
             and then Ident_Equals (Res.Mismatch_Column_Name,
                                    Make_Ident ("email"))
             and then Res.Has_Ready,
             "schema missing column");

      --  4. Type mismatch.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cat_Row ("id", OID_Int4, False);
      Append_Cat_Row ("email", OID_Text, True);
      Append_Cmd_Complete (Resp, Len, "SELECT 2");
      Append_Ready (Resp, Len, Tx_Idle);

      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Type_Mismatch
             and then Res.Mismatch_Column_Index = 1
             and then Res.Expected_OID = OID_Int8
             and then Res.Actual_OID = OID_Int4
             and then Res.Has_Ready,
             "schema type mismatch");

      --  5. Nullability mismatch.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cat_Row ("id", OID_Int8, True);
      Append_Cat_Row ("email", OID_Text, True);
      Append_Cmd_Complete (Resp, Len, "SELECT 2");
      Append_Ready (Resp, Len, Tx_Idle);

      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Nullability_Mismatch
             and then Res.Mismatch_Column_Index = 1
             and then not Res.Expected_Nullable
             and then Res.Actual_Nullable
             and then Res.Has_Ready,
             "schema nullability mismatch");

      --  6. Backend error + ReadyForQuery('E').
      Len := 0;
      Append_Error_Frame (Resp, Len, "42501", "permission denied");
      Append_Ready (Resp, Len, Tx_Failed_Transaction);
      Decode_Validate_Table_Response (Table, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Backend_Error
             and then Res.Has_Ready
             and then Res.Tx_Status = Tx_Failed_Transaction,
             "schema backend error");

      --  7. Truncated response -> Schema_Protocol_Error, Has_Ready = False.
      Decode_Validate_Table_Response
        (Table, Resp (1 .. Len - 6), Res, Used);
      Check (Res.Kind = Schema_Protocol_Error and then not Res.Has_Ready,
             "schema truncated protocol error");

      --  8. Multi-table batch validation.
      Bad_Table := Table;
      Bad_Table.Table_Name := Make_Ident ("orders");
      Batch_Sch.Table_Count := 2;
      Batch_Sch.Tables (1)  := Table;
      Batch_Sch.Tables (2)  := Bad_Table;
      Start_Batch (Batch, Batch_Sch);
      Encode_Current_Table (Batch, Wire_Out, Last, Status);
      Check (Status = Data_OK, "batch table 1 encode");

      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cat_Row ("id", OID_Int8, False);
      Append_Cat_Row ("email", OID_Text, True);
      Append_Cmd_Complete (Resp, Len, "SELECT 2");
      Append_Ready (Resp, Len, Tx_Idle);
      Process_Current_Response (Batch, Resp (1 .. Len), Res, Used);
      Check (Res.Kind = Schema_Valid and then not Batch.Completed
             and then Batch.Current_Idx = 2,
             "batch advances to table 2");

      Encode_Current_Table (Batch, Wire_Out, Last, Status);
      Check (Status = Data_OK, "batch table 2 encode");
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cat_Cols, 3);
      Append_Cmd_Complete (Resp, Len, "SELECT 0");
      Append_Ready (Resp, Len, Tx_Idle);
      Process_Current_Response (Batch, Resp (1 .. Len), Res, Used);
      Check (Batch.Completed
             and then not Batch.All_Valid
             and then Batch.First_Result.Kind = Schema_Missing_Table,
             "batch stops with missing table on table 2");

      Put_Line ("PASS: Test_Schema_Validation");
   end Test_Schema_Validation;

   procedure Test_Crud_Repository is
      SQL      : Bounded_SQL;
      Status   : Data_Status;
      Wire_Out : Octet_Array (1 .. 1024) := [others => 0];
      Last     : Byte_Count;
      Safe     : Boolean;
      Frames   : Natural;

      Cols     : Column_Meta_Array :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Resp     : Octet_Array (1 .. 2048) := [others => 0];
      Len      : Byte_Count := 0;
      V_Buf    : Octet_Array (1 .. 128) := [others => 0];
      Cells    : Nullable_Span_Array (1 .. 3);
      Used     : Byte_Count;

      U        : User_Entity := Default_User;
      E_Res    : Explicit_User_Repo.Entity_Result;
      A_Res    : Auto_User_Repo.Entity_Result;
      D_Res    : Explicit_User_Repo.Delete_Result;
      P_Res    : Explicit_User_Repo.Page_Result;
      Req      : Page_Request;

      procedure Append_User_Row
        (Id     : Int64;
         Name   : String;
         Active : Boolean);

      procedure Append_User_Row
        (Id     : Int64;
         Name   : String;
         Active : Boolean)
      is
         N_Len : constant Natural := Name'Length;
      begin
         Encode_Int64 (V_Buf, 1, Id);
         V_Buf (9 .. 8 + N_Len) := From_String (Name);
         V_Buf (9 + N_Len) := (if Active then 1 else 0);
         Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
         Cells (2) :=
           (Is_Null => False, Span => (First => 9, Length => N_Len));
         Cells (3) :=
           (Is_Null => False, Span => (First => 9 + N_Len, Length => 1));
         Append_Data_Row_Frame (Resp, Len, Cells, V_Buf);
      end Append_User_Row;
   begin
      --  1. Check parameterized SQL builders.
      Build_Insert_SQL (Explicit_User_Meta, SQL, Status);
      Check (Status = Data_OK, "explicit insert SQL");
      Build_Insert_SQL (Auto_User_Meta, SQL, Status);
      Check (Status = Data_OK, "auto-id insert SQL");
      Build_Update_SQL (Explicit_User_Meta, SQL, Status);
      Check (Status = Data_OK, "update SQL");
      Build_Delete_SQL (Explicit_User_Meta, SQL, Status);
      Check (Status = Data_OK, "delete SQL");
      Build_Find_All_SQL (Explicit_User_Meta, Sort_Desc, SQL, Status);
      Check (Status = Data_OK, "find_all desc SQL");

      U.Id           := 10;
      U.Name (1 .. 5) := "alice";
      U.Name_Len     := 5;
      U.Active       := True;

      Explicit_User_Repo.Encode_Insert (U, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode insert");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Safe, Frames, Status);
      Check (Safe and then Frames = 5, "insert pooler-safe");

      Auto_User_Repo.Encode_Insert (U, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode auto insert");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Safe, Frames, Status);
      Check (Safe and then Frames = 5, "auto insert pooler-safe");

      Cols (1) := (Name => Make_Ident ("id"), Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (2) := (Name => Make_Ident ("name"), Type_OID => OID_Text,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (3) := (Name => Make_Ident ("active"), Type_OID => OID_Bool,
                   Format => Format_Binary, Name_Truncated => False);

      --  2. Insert RETURNING -> Outcome_OK.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 3);
      Append_User_Row (10, "alice", True);
      Append_Cmd_Complete (Resp, Len, "INSERT 0 1");
      Append_Ready (Resp, Len, Tx_Idle);

      Explicit_User_Repo.Decode_Insert_Response (Resp (1 .. Len), E_Res, Used);
      Check (E_Res.Outcome = Outcome_OK
             and then E_Res.Has_Ready
             and then E_Res.Tx_Status = Tx_Idle
             and then E_Res.Entity.Id = 10
             and then E_Res.Entity.Name (1 .. 5) = "alice",
             "insert decode OK");

      Auto_User_Repo.Decode_Insert_Response (Resp (1 .. Len), A_Res, Used);
      Check (A_Res.Outcome = Outcome_OK and then A_Res.Entity.Id = 10,
             "auto insert decode OK");

      --  3. Find_By_Id -> Not_Found.
      Explicit_User_Repo.Encode_Find_By_Id (999, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode find_by_id");
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 3);
      Append_Cmd_Complete (Resp, Len, "SELECT 0");
      Append_Ready (Resp, Len, Tx_Idle);
      Explicit_User_Repo.Decode_Find_By_Id_Response
        (Resp (1 .. Len), E_Res, Used);
      Check (E_Res.Outcome = Outcome_Not_Found and then E_Res.Has_Ready,
             "find_by_id not found");

      --  4. Update -> unique constraint violation (23505) + Ready('E').
      Explicit_User_Repo.Encode_Update (10, U, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode update");
      Len := 0;
      Append_Error_Frame
        (Resp, Len, "23505", "duplicate key", "users_name_key");
      Append_Ready (Resp, Len, Tx_Failed_Transaction);
      Explicit_User_Repo.Decode_Update_Response (Resp (1 .. Len), E_Res, Used);
      Check (E_Res.Outcome = Outcome_Constraint_Error
             and then E_Res.Backend_Error.Constraint_Kind = Constraint_Unique
             and then E_Res.Has_Ready
             and then E_Res.Tx_Status = Tx_Failed_Transaction,
             "update unique violation surfaces Tx='E'");

      --  5. Delete -> affected 0 -> Not_Found; affected 1 -> OK.
      Explicit_User_Repo.Encode_Delete (10, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode delete");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Safe, Frames, Status);
      Check (Safe and then Frames = 4, "delete pooler-safe");

      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Cmd_Complete (Resp, Len, "DELETE 0");
      Append_Ready (Resp, Len, Tx_Idle);
      Explicit_User_Repo.Decode_Delete_Response (Resp (1 .. Len), D_Res, Used);
      Check (D_Res.Outcome = Outcome_Not_Found
             and then D_Res.Deleted_Count = 0
             and then D_Res.Has_Ready,
             "delete 0 rows -> Outcome_Not_Found");

      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Cmd_Complete (Resp, Len, "DELETE 1");
      Append_Ready (Resp, Len, Tx_Idle);
      Explicit_User_Repo.Decode_Delete_Response (Resp (1 .. Len), D_Res, Used);
      Check (D_Res.Outcome = Outcome_OK
             and then D_Res.Deleted_Count = 1
             and then D_Res.Has_Ready,
             "delete 1 row -> Outcome_OK");

      --  6. Paginated Find_All (Max_Page_Size=4, Page_Size=2, 3 rows ->
      --     Page_Number=2 has Has_Previous=True, Has_Next=True, Item_Count=2).
      Req := (Page_Number => 2, Page_Size => 2, Direction => Sort_Asc);
      Explicit_User_Repo.Encode_Find_All (Req, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode find_all page 2");

      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 3);
      Append_User_Row (3, "carol", True);
      Append_User_Row (4, "dave", False);
      Append_User_Row (5, "eve", True);
      Append_Cmd_Complete (Resp, Len, "SELECT 3");
      Append_Ready (Resp, Len, Tx_Idle);

      Explicit_User_Repo.Decode_Find_All_Response
        (Req, Resp (1 .. Len), P_Res, Used);
      Check (P_Res.Outcome = Outcome_OK
             and then P_Res.Has_Ready
             and then P_Res.Page_Number = 2
             and then P_Res.Page_Size = 2
             and then P_Res.Item_Count = 2
             and then P_Res.Has_Previous
             and then P_Res.Has_Next
             and then P_Res.Items (1).Id = 3
             and then P_Res.Items (2).Id = 4,
             "find_all page 2 with Has_Next and Has_Previous");

      --  7. Empty page -> Outcome_Empty.
      Len := 0;
      Append_Frame (Resp, Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, Len, Cols, 3);
      Append_Cmd_Complete (Resp, Len, "SELECT 0");
      Append_Ready (Resp, Len, Tx_Idle);
      Explicit_User_Repo.Decode_Find_All_Response
        (Req, Resp (1 .. Len), P_Res, Used);
      Check (P_Res.Outcome = Outcome_Empty
             and then P_Res.Item_Count = 0
             and then not P_Res.Has_Next
             and then P_Res.Has_Previous,
             "find_all empty page");

      Put_Line ("PASS: Test_Crud_Repository");
   end Test_Crud_Repository;

   procedure Test_Pooler_Integration is
      Pool      : Pool_State;
      Cfg       : constant Pool_Config :=
        (Client_Cap => 4, Server_Cap => 2, Queue_Cap => 4);
      C_Key     : constant Cancel_Key :=
        (Backend_PID => 101, Key_Length => 4,
         Key_Bytes => [1 => 1, 2 => 2, 3 => 3, 4 => 4, others => 0]);
      S_Key     : constant Cancel_Key :=
        (Backend_PID => 202, Key_Length => 4,
         Key_Bytes => [1 => 9, 2 => 8, 3 => 7, 4 => 6, others => 0]);
      Client    : Client_Id;
      Server    : Server_Id;
      Wakeup    : Wakeup_Result;
      P_Err     : Pool_Error;

      Wire_Out  : Octet_Array (1 .. 1024) := [others => 0];
      Last      : Byte_Count;
      Status    : Data_Status;
      Resp      : Octet_Array (1 .. 1024) := [others => 0];
      Resp_Len  : Byte_Count := 0;

      procedure Feed_Client_Batch (Batch : Octet_Array);
      procedure Feed_Backend_Batch
        (Data         : Octet_Array;
         Expect_Rel   : Boolean);

      procedure Feed_Client_Batch (Batch : Octet_Array) is
         Off   : Byte_Count := 0;
         C_Res : Client_Step_Result;
      begin
         while Off < Batch'Length loop
            On_Client_Frame
              (Pool, Client, Batch (Batch'First + Off .. Batch'Last), C_Res);
            Check (C_Res.Error = Pool_OK
                   and then C_Res.Action = Client_Act_Forward_To_Server
                   and then C_Res.Consumed > 0,
                   "pooler accepts PG_Data frontend frame");
            Off := Off + C_Res.Consumed;
         end loop;
      end Feed_Client_Batch;

      procedure Feed_Backend_Batch
        (Data         : Octet_Array;
         Expect_Rel   : Boolean)
      is
         Off   : Byte_Count := 0;
         B_Res : Backend_Step_Result;
      begin
         while Off < Data'Length loop
            On_Backend_Frame
              (Pool, Server, Data (Data'First + Off .. Data'Last), B_Res);
            Check (B_Res.Error = Pool_OK and then B_Res.Consumed > 0,
                   "pooler accepts backend frame");
            Off := Off + B_Res.Consumed;
            if Off = Data'Length then
               Check (B_Res.Server_Released = Expect_Rel,
                      "pooler server release matches Tx_Status");
            else
               Check (not B_Res.Server_Released,
                      "pooler holds server until ReadyForQuery");
            end if;
         end loop;
      end Feed_Backend_Batch;

      Cmd_Res   : Command_Result;
      Consumed  : Byte_Count;
      Spark_Ok  : Boolean;
   begin
      Initialize (Pool, Cfg);
      Register_Client
        (Pool, Protocol_Version_3_2, C_Key, Client, P_Err);
      Check (P_Err = Pool_OK, "register client");
      Register_Server
        (Pool, Protocol_Version_3_2, S_Key, Server, Wakeup, P_Err);
      Check (P_Err = Pool_OK and then not Wakeup.Has_Woken_Client,
             "register server");

      --  1. Autocommit Find_By_Id: ReadyForQuery('I') releases server!
      Explicit_User_Repo.Encode_Find_By_Id (1, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode find_by_id for pooler");
      Feed_Client_Batch (Wire_Out (1 .. Last));
      Check (Server_Status (Pool, Server) = Server_Assigned,
             "server assigned during query");

      Resp_Len := 0;
      Append_Frame (Resp, Resp_Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Resp_Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Frame (Resp, Resp_Len, Backend_Tag_No_Data, Empty_Octets);
      Append_Cmd_Complete (Resp, Resp_Len, "SELECT 0");
      Append_Ready (Resp, Resp_Len, Tx_Idle);
      Feed_Backend_Batch (Resp (1 .. Resp_Len), Expect_Rel => True);
      Check (Server_Status (Pool, Server) = Server_Idle,
             "server released back to idle on ReadyForQuery('I')");

      --  2. Explicit BEGIN pins server on ReadyForQuery('T').
      Encode_Transaction_Command (Tx_Cmd_Begin, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode BEGIN for pooler");
      Feed_Client_Batch (Wire_Out (1 .. Last));

      Resp_Len := 0;
      Append_Frame (Resp, Resp_Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Resp_Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Cmd_Complete (Resp, Resp_Len, "BEGIN");
      Append_Ready (Resp, Resp_Len, Tx_In_Transaction);
      Feed_Backend_Batch (Resp (1 .. Resp_Len), Expect_Rel => False);
      Check (Server_Status (Pool, Server) = Server_Assigned,
             "server pinned during Tx='T'");

      --  3. Failed statement yields ReadyForQuery('E'), still pinned.
      Explicit_User_Repo.Encode_Delete (1, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode delete for pooler");
      Feed_Client_Batch (Wire_Out (1 .. Last));

      Resp_Len := 0;
      Append_Error_Frame (Resp, Resp_Len, "23503", "fk violation");
      Append_Ready (Resp, Resp_Len, Tx_Failed_Transaction);
      Feed_Backend_Batch (Resp (1 .. Resp_Len), Expect_Rel => False);
      Check (Server_Status (Pool, Server) = Server_Assigned,
             "server pinned on Tx='E'");

      --  4. ROLLBACK returns ReadyForQuery('I') and releases server.
      Encode_Transaction_Command (Tx_Cmd_Rollback, Wire_Out, Last, Status);
      Check (Status = Data_OK, "encode ROLLBACK for pooler");
      Feed_Client_Batch (Wire_Out (1 .. Last));

      Resp_Len := 0;
      Append_Frame (Resp, Resp_Len, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, Resp_Len, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Cmd_Complete (Resp, Resp_Len, "ROLLBACK");
      Append_Ready (Resp, Resp_Len, Tx_Idle);
      Feed_Backend_Batch (Resp (1 .. Resp_Len), Expect_Rel => True);
      Check (Server_Status (Pool, Server) = Server_Idle,
             "server released after ROLLBACK -> Tx='I'");

      Decode_Command (Resp (1 .. Resp_Len), Cmd_Res, Consumed);
      Check (Cmd_Res.Outcome = Outcome_OK and then Cmd_Res.Tx_Status = Tx_Idle,
             "ROLLBACK decoded cleanly");

      Exercise_Verified_Repo (Resp (1 .. Resp_Len), Wire_Out, Spark_Ok);
      Check (Spark_Ok, "Spark_Repo_Verify exercised");

      Put_Line ("PASS: Test_Pooler_Integration");
   end Test_Pooler_Integration;

   procedure Test_JSONB_Codec is
      Valid_JSON   : constant Octet_Array :=
        From_String ("{""priority"":9,""retry"":true}");
      Invalid_JSON : constant Octet_Array := From_String ("{""bad"":");
      Wire_Buf     : Octet_Array (1 .. 128) := [others => 0];
      Dec_Buf      : Octet_Array (1 .. 128) := [others => 0];
      Small_Buf    : Octet_Array (1 .. 4) := [others => 0];
      Written      : Byte_Count;
      Len          : Natural;
      Valid        : Boolean;
      Is_Null      : Boolean;
      Status       : Data_Status;
      Params       : Param_List;
      Row          : Row_View := Empty_Row_View;
      Meta_In      : constant Job_Meta := (Priority => 42, Retry => True);
      Meta_Out     : Job_Meta;
   begin
      Validate_JSON_Payload (Valid_JSON, Valid);
      Check (Valid, "valid RFC 8259 JSON accepted");

      Validate_JSON_Payload (Invalid_JSON, Valid);
      Check (not Valid, "malformed JSON rejected");

      Validate_JSON_Payload (Empty_Octets, Valid);
      Check (not Valid, "empty JSON rejected");

      Encode_JSONB_Binary (Valid_JSON, Wire_Buf, Written, Status);
      Check (Status = Data_OK and then Written = Valid_JSON'Length + 1,
             "Encode_JSONB_Binary succeeds with +1 version byte");
      Check (Wire_Buf (1) = JSONB_Binary_Version,
             "JSONB binary version byte is 0x01");

      Decode_JSONB_Binary
        (Wire_Buf (1 .. Written), Dec_Buf, Len, Status);
      Check (Status = Data_OK and then Len = Valid_JSON'Length,
             "Decode_JSONB_Binary round-trips length");
      Check (Dec_Buf (1 .. Len) = Valid_JSON,
             "Decode_JSONB_Binary round-trips payload");

      --  Wrong version byte rejected
      Wire_Buf (1) := 16#02#;
      Decode_JSONB_Binary
        (Wire_Buf (1 .. Written), Dec_Buf, Len, Status);
      Check (Status = Data_Type_Decode_Error and then Len = 0,
             "bad JSONB version byte rejected");

      --  Invalid JSON rejected on encode
      Encode_JSONB_Binary (Invalid_JSON, Wire_Buf, Written, Status);
      Check (Status = Data_Type_Decode_Error and then Written = 0,
             "Encode_JSONB_Binary rejects invalid JSON");

      --  Buffer overflow on encode
      Encode_JSONB_Binary (Valid_JSON, Small_Buf, Written, Status);
      Check (Status = Data_Buffer_Overflow and then Written = 0,
             "Encode_JSONB_Binary rejects small buffer");

      --  Bind_JSONB & Bind_JSONB_String
      Clear (Params);
      Bind_JSONB_String (Params, "{""k"":1}", Status);
      Check (Status = Data_OK and then Params.Count = 1
             and then Params.OIDs (1) = OID_JSONB
             and then Params.Formats (1) = Format_Binary,
             "Bind_JSONB_String binds binary OID_JSONB");
      Check (Params.Buf (Params.Values (1).Span.First) = JSONB_Binary_Version,
             "Bind_JSONB_String prefixes 0x01");

      --  Read_JSONB binary + text + NULL + type mismatch
      Row.Column_Count := 2;
      Row.Has_Meta     := True;
      Row.Meta (1)     :=
        (Name => Make_Ident ("payload"), Type_OID => OID_JSONB,
         Format => Format_Binary, Name_Truncated => False);
      Row.Meta (2)     :=
        (Name => Make_Ident ("raw"), Type_OID => OID_JSONB,
         Format => Format_Text, Name_Truncated => False);
      Row.Values (1)   := Params.Values (1);
      Row.Values (2)   := (Is_Null => True, Span => (First => 1, Length => 0));

      Read_JSONB
        (Row, Params.Buf, 1, False, Dec_Buf, Len, Is_Null, Status);
      Check (Status = Data_OK and then not Is_Null
             and then Dec_Buf (1 .. Len) = From_String ("{""k"":1}"),
             "Read_JSONB binary round-trip");

      Read_JSONB
        (Row, Params.Buf, 2, True, Dec_Buf, Len, Is_Null, Status);
      Check (Status = Data_OK and then Is_Null and then Len = 0,
             "Read_JSONB allows NULL when Allow_Null=True");

      Read_JSONB
        (Row, Params.Buf, 2, False, Dec_Buf, Len, Is_Null, Status);
      Check (Status = Data_Unexpected_Null and then Is_Null,
             "Read_JSONB rejects NULL when Allow_Null=False");

      Row.Meta (1).Type_OID := OID_Int4;
      Read_JSONB
        (Row, Params.Buf, 1, False, Dec_Buf, Len, Is_Null, Status);
      Check (Status = Data_Type_Mismatch,
             "Read_JSONB rejects non-JSON OID");

      --  Text format JSONB column
      Row.Meta (2).Format := Format_Text;
      Row.Values (2)      :=
        (Is_Null => False, Span => (First => 1, Length => Valid_JSON'Length));
      Read_JSONB (Row, Valid_JSON, 2, False, Dec_Buf, Len, Is_Null, Status);
      Check (Status = Data_OK and then not Is_Null
             and then Dec_Buf (1 .. Len) = Valid_JSON,
             "Read_JSONB text format round-trip");

      --  Typed_JSONB record round-trip via JSON_Binder
      Clear (Params);
      Job_Meta_JSONB.Bind_Param (Params, Meta_In, Status);
      Check (Status = Data_OK and then Params.Count = 1,
             "Typed_JSONB.Bind_Param succeeds");

      Row.Meta (1).Type_OID := OID_JSONB;
      Row.Meta (1).Format   := Format_Binary;
      Row.Values (1)        := Params.Values (1);
      Job_Meta_JSONB.Read_Column
        (Row, Params.Buf, 1, False, Meta_Out, Is_Null, Status);
      Check (Status = Data_OK and then not Is_Null
             and then Meta_Out = Meta_In,
             "Typed_JSONB.Read_Column round-trips Job_Meta");

      Put_Line ("PASS: Test_JSONB_Codec");
   end Test_JSONB_Codec;

   procedure Test_Typed_Join is
      SQL      : Bounded_SQL;
      Status   : Data_Status;
      Wire_Out : Octet_Array (1 .. 1024) := [others => 0];
      Last     : Byte_Count;
      Is_Safe  : Boolean;
      Frames   : Natural;
      Req      : constant Page_Request :=
        (Page_Number => 1, Page_Size => 2, Direction => Sort_Asc);

      Expected_Inner_All : constant String :=
        "SELECT ""u"".""id"", ""u"".""name"", ""u"".""active"", " &
        """o"".""id"", ""o"".""user_id"", ""o"".""amount"", " &
        """o"".""created_at"" FROM ""public"".""users"" AS ""u"" " &
        "INNER JOIN ""public"".""orders"" AS ""o"" " &
        "ON ""u"".""id"" = ""o"".""user_id"" " &
        "ORDER BY ""o"".""id"" ASC LIMIT $1 OFFSET $2";

      Expected_Left_By_Id : constant String :=
        "SELECT ""u"".""id"", ""u"".""name"", ""u"".""active"", " &
        """o"".""id"", ""o"".""user_id"", ""o"".""amount"", " &
        """o"".""created_at"" FROM ""public"".""users"" AS ""u"" " &
        "LEFT JOIN ""public"".""orders"" AS ""o"" " &
        "ON ""u"".""id"" = ""o"".""user_id"" " &
        "WHERE ""u"".""id"" = $1 " &
        "ORDER BY ""u"".""id"" DESC LIMIT $2 OFFSET $3";

      Expected_Left_Single : constant String :=
        "SELECT ""u"".""id"", ""u"".""name"", ""u"".""active"", " &
        """o"".""id"", ""o"".""user_id"", ""o"".""amount"", " &
        """o"".""created_at"" FROM ""public"".""users"" AS ""u"" " &
        "LEFT JOIN ""public"".""orders"" AS ""o"" " &
        "ON ""u"".""id"" = ""o"".""user_id"" " &
        "WHERE ""u"".""id"" = $1";

      Cols     : Column_Meta_Array := [others => Empty_Column_Meta];
      Resp     : Octet_Array (1 .. 2048) := [others => 0];
      R_Pos    : Byte_Count := 0;
      Val_Buf  : Octet_Array (1 .. 128) := [others => 0];
      Cells    : Nullable_Span_Array (1 .. 7);
      Inner_P  : User_Orders_Inner_Join.Join_Page_Result;
      Left_P   : User_Orders_Left_Join.Join_Page_Result;
      Left_S   : User_Orders_Left_Join.Join_Single_Result;
      Consumed : Byte_Count;
      Full_Row : Row_View := Empty_Row_View;
      Sub_Row  : Row_View;
   begin
      Build_Join_All_SQL (Inner_User_Order_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Inner_All),
             "Build_Join_All_SQL (Inner_Join) matches expected SQL");

      Build_Join_By_Left_Id_SQL (Left_User_Order_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Left_By_Id),
             "Build_Join_By_Left_Id_SQL (Left_Join) matches expected SQL");

      Build_Join_Single_By_Left_Id_SQL (Left_User_Order_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Left_Single),
             "Build_Join_Single_By_Left_Id_SQL matches expected SQL");

      --  Pooler-safety audit for join encoders
      User_Orders_Inner_Join.Encode_Find_All (Req, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Find_All succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 5,
             "Typed_Join.Encode_Find_All is pooler-safe");

      User_Orders_Left_Join.Encode_Find_By_Left_Id
        (7, Req, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Find_By_Left_Id succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 5,
             "Typed_Join.Encode_Find_By_Left_Id is pooler-safe");

      --  Slice_Row_View out-of-range check
      Full_Row.Column_Count := 3;
      Slice_Row_View (Full_Row, 3, 2, Sub_Row, Status);
      Check (Status = Data_Column_Out_Of_Range
             and then Sub_Row.Column_Count = 0,
             "Slice_Row_View rejects out-of-bounds slice");

      --  Build a 7-column join RowDescription (3 user + 4 order)
      Cols (1) := (Name => Ident_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (2) := (Name => Ident_Name, Type_OID => OID_Text,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (3) := (Name => Ident_Active, Type_OID => OID_Bool,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (4) := (Name => Ident_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (5) := (Name => Ident_User_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (6) := (Name => Ident_Amount, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (7) := (Name => Ident_Created_At, Type_OID => OID_Timestamptz,
                   Format => Format_Binary, Name_Truncated => False);

      --  Encode row 1 (matched user + order) and row 2 (user + NULL order)
      Encode_Int64 (Val_Buf, 1, 7);
      Val_Buf (9 .. 11) := From_String ("Ada");
      Val_Buf (12)      := 1;
      Encode_Int64 (Val_Buf, 13, 101);
      Encode_Int64 (Val_Buf, 21, 7);
      Encode_Int64 (Val_Buf, 29, 2500);
      Encode_Int64 (Val_Buf, 37, 999_000);

      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 7);

      --  Row 1: matched
      Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
      Cells (2) := (Is_Null => False, Span => (First => 9, Length => 3));
      Cells (3) := (Is_Null => False, Span => (First => 12, Length => 1));
      Cells (4) := (Is_Null => False, Span => (First => 13, Length => 8));
      Cells (5) := (Is_Null => False, Span => (First => 21, Length => 8));
      Cells (6) := (Is_Null => False, Span => (First => 29, Length => 8));
      Cells (7) := (Is_Null => False, Span => (First => 37, Length => 8));
      Append_Data_Row_Frame (Resp, R_Pos, Cells, Val_Buf);

      --  Row 2: LEFT JOIN unmatched (all right columns NULL)
      Cells (4) := (Is_Null => True, Span => (First => 1, Length => 0));
      Cells (5) := (Is_Null => True, Span => (First => 1, Length => 0));
      Cells (6) := (Is_Null => True, Span => (First => 1, Length => 0));
      Cells (7) := (Is_Null => True, Span => (First => 1, Length => 0));
      Append_Data_Row_Frame (Resp, R_Pos, Cells, Val_Buf);

      Append_Cmd_Complete (Resp, R_Pos, "SELECT 2");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      User_Orders_Left_Join.Decode_Find_All_Response
        (Req, Resp (1 .. R_Pos), Left_P, Consumed);
      Check (Left_P.Outcome = Outcome_OK and then Left_P.Item_Count = 2
             and then Consumed = R_Pos and then Left_P.Has_Ready,
             "Left_Join decodes 2 rows cleanly");
      Check (Left_P.Items (1).Left.Id = 7
             and then Left_P.Items (1).Has_Right
             and then Left_P.Items (1).Right.Order_Id = 101
             and then Left_P.Items (1).Right.Amount = 2500,
             "Left_Join row 1 maps both Left and Right");
      Check (Left_P.Items (2).Left.Id = 7
             and then not Left_P.Items (2).Has_Right
             and then Left_P.Items (2).Right = Default_Order,
             "Left_Join row 2 maps unmatched NULL right side");

      --  Inner_Join rejects all-NULL right row
      User_Orders_Inner_Join.Decode_Find_All_Response
        (Req, Resp (1 .. R_Pos), Inner_P, Consumed);
      Check (Inner_P.Outcome = Outcome_Decode_Error
             and then Inner_P.Status = Data_Unexpected_Null
             and then Inner_P.Has_Ready,
             "Inner_Join rejects all-NULL right row");

      --  Single 1:1 Left_Join lookup with NULL right side
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 7);
      Append_Data_Row_Frame (Resp, R_Pos, Cells, Val_Buf);
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, Tx_In_Transaction);

      User_Orders_Left_Join.Decode_Find_Single_By_Left_Id_Response
        (Resp (1 .. R_Pos), Left_S, Consumed);
      Check (Left_S.Outcome = Outcome_OK
             and then Left_S.Tx_Status = Tx_In_Transaction
             and then Left_S.Item.Left.Id = 7
             and then not Left_S.Item.Has_Right,
             "Single Left_Join decodes unmatched row with Tx_In_Transaction");

      Put_Line ("PASS: Test_Typed_Join");
   end Test_Typed_Join;

   procedure Test_Postgres_Upsert is
      SQL      : Bounded_SQL;
      Status   : Data_Status;
      Wire_Out : Octet_Array (1 .. 1024) := [others => 0];
      Last     : Byte_Count;
      Is_Safe  : Boolean;
      Frames   : Natural;
      Params   : Param_List;
      Cols     : Column_Meta_Array := [others => Empty_Column_Meta];
      Resp     : Octet_Array (1 .. 1024) := [others => 0];
      R_Pos    : Byte_Count := 0;
      Val_Buf  : Octet_Array (1 .. 64) := [others => 0];
      Cells    : Nullable_Span_Array (1 .. 3);
      U_Res    : User_Upsert_Update.Upsert_Result;
      UI_Res   : User_Upsert_Ignore.Upsert_Result;
      Consumed : Byte_Count;

      No_Ret_Spec : constant Upsert_Spec :=
        (Entity           => Auto_User_Meta,
         Target_Kind      => Target_Columns,
         Target_Col_Count => 1,
         Target_Cols      => [1 => 2, others => 1],
         Constraint_Name  => Empty_Ident,
         Action           => Do_Update,
         Update_Col_Count => 1,
         Update_Cols      => [1 => 3, others => 1],
         Returning_All    => False);

      Expected_Update_SQL : constant String :=
        "INSERT INTO ""public"".""users"" (""id"", ""name"", ""active"") " &
        "VALUES ($1, $2, $3) ON CONFLICT (""id"") DO UPDATE SET " &
        """name"" = EXCLUDED.""name"", ""active"" = EXCLUDED.""active"" " &
        "RETURNING ""id"", ""name"", ""active""";

      Expected_Ignore_SQL : constant String :=
        "INSERT INTO ""public"".""users"" (""id"", ""name"", ""active"") " &
        "VALUES ($1, $2, $3) ON CONFLICT ON CONSTRAINT ""users_pk"" " &
        "DO NOTHING RETURNING ""id"", ""name"", ""active""";

      Expected_Auto_SQL : constant String :=
        "INSERT INTO ""public"".""users"" (""name"", ""active"") " &
        "VALUES ($1, $2) ON CONFLICT (""name"") DO UPDATE SET " &
        """active"" = EXCLUDED.""active""";
   begin
      Build_Upsert_SQL (User_Upsert_Update_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Update_SQL),
             "Build_Upsert_SQL (Target_Columns + Do_Update) exact match");

      Build_Upsert_SQL (User_Upsert_Ignore_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Ignore_SQL),
             "Build_Upsert_SQL (Target_Constraint + Do_Nothing) exact match");

      Build_Upsert_SQL (No_Ret_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Auto_SQL),
             "Build_Upsert_SQL (Auto_Generated_Id, no RETURNING) match");

      --  Pooler-safe batch audit
      User_Upsert_Update.Encode_Upsert (Default_User, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Typed_Upsert.Encode_Upsert succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 5,
             "Typed_Upsert batch is pooler-safe");

      Clear (Params);
      Bind_String (Params, "Bob", Status);
      Bind_Bool (Params, True, Status);
      Encode_Upsert_Command (No_Ret_Spec, Params, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Upsert_Command succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 4,
             "Encode_Upsert_Command batch is pooler-safe");

      --  Decode 1 returned row -> Outcome_OK
      Cols (1) := (Name => Ident_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (2) := (Name => Ident_Name, Type_OID => OID_Text,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (3) := (Name => Ident_Active, Type_OID => OID_Bool,
                   Format => Format_Binary, Name_Truncated => False);
      Encode_Int64 (Val_Buf, 1, 99);
      Val_Buf (9 .. 11) := From_String ("Bob");
      Val_Buf (12)      := 1;
      Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
      Cells (2) := (Is_Null => False, Span => (First => 9, Length => 3));
      Cells (3) := (Is_Null => False, Span => (First => 12, Length => 1));

      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 3);
      Append_Data_Row_Frame (Resp, R_Pos, Cells, Val_Buf);
      Append_Cmd_Complete (Resp, R_Pos, "INSERT 0 1");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      User_Upsert_Update.Decode_Upsert_Response
        (Resp (1 .. R_Pos), U_Res, Consumed);
      Check (U_Res.Outcome = Outcome_OK and then U_Res.Entity.Id = 99
             and then U_Res.Entity.Active and then U_Res.Has_Ready,
             "Typed_Upsert decodes returned row");

      --  Decode 0 rows (ON CONFLICT DO NOTHING) -> Outcome_Not_Found
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 3);
      Append_Cmd_Complete (Resp, R_Pos, "INSERT 0 0");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      User_Upsert_Ignore.Decode_Upsert_Response
        (Resp (1 .. R_Pos), UI_Res, Consumed);
      Check (UI_Res.Outcome = Outcome_Not_Found and then UI_Res.Has_Ready,
             "ON CONFLICT DO NOTHING maps 0 rows to Outcome_Not_Found");

      Put_Line ("PASS: Test_Postgres_Upsert");
   end Test_Postgres_Upsert;

   procedure Test_Postgres_Skip_Locked is
      SQL      : Bounded_SQL;
      Status   : Data_Status;
      Wire_Out : Octet_Array (1 .. 1024) := [others => 0];
      Last     : Byte_Count;
      Is_Safe  : Boolean;
      Frames   : Natural;
      Params   : Param_List;
      Cols     : Column_Meta_Array := [others => Empty_Column_Meta];
      Resp     : Octet_Array (1 .. 1024) := [others => 0];
      R_Pos    : Byte_Count := 0;
      Val_Buf  : Octet_Array (1 .. 64) := [others => 0];
      Cells    : Nullable_Span_Array (1 .. 4);
      C_Res    : Order_Claim_Batch.Claim_Batch_Result;
      Consumed : Byte_Count;

      Lock_Spec : constant Lock_Query_Spec :=
        (Entity          => Order_Meta,
         Has_Filter      => True,
         Filter_Col      => 2,
         Has_Time_Filter => True,
         Time_Col        => 4,
         Order_Col       => 1,
         Direction       => Sort_Asc,
         Strength        => Lock_For_Update,
         Wait_Policy     => Skip_Locked);

      No_Wait_Spec : constant Lock_Query_Spec :=
        (Entity          => Order_Meta,
         Has_Filter      => False,
         Filter_Col      => 1,
         Has_Time_Filter => False,
         Time_Col        => 1,
         Order_Col       => 4,
         Direction       => Sort_Desc,
         Strength        => Lock_For_No_Key_Update,
         Wait_Policy     => No_Wait);

      CTE_Spec : constant Claim_CTE_Spec :=
        (Base      => Lock_Spec,
         State_Col => 3);

      Expected_Lock_SQL : constant String :=
        "SELECT ""id"", ""user_id"", ""amount"", ""created_at"" " &
        "FROM ""public"".""orders"" " &
        "WHERE ""user_id"" = $1 AND ""created_at"" <= $2 " &
        "ORDER BY ""id"" ASC LIMIT $3 FOR UPDATE SKIP LOCKED";

      Expected_No_Wait_SQL : constant String :=
        "SELECT ""id"", ""user_id"", ""amount"", ""created_at"" " &
        "FROM ""public"".""orders"" " &
        "ORDER BY ""created_at"" DESC LIMIT $1 FOR NO KEY UPDATE NOWAIT";

      Expected_CTE_SQL : constant String :=
        "WITH ""claimed"" AS (SELECT ""id"" FROM ""public"".""orders"" " &
        "WHERE ""user_id"" = $1 AND ""created_at"" <= $2 " &
        "ORDER BY ""id"" ASC LIMIT $3 FOR UPDATE SKIP LOCKED) " &
        "UPDATE ""public"".""orders"" AS ""t"" SET ""amount"" = $4 " &
        "FROM ""claimed"" WHERE ""t"".""id"" = ""claimed"".""id"" " &
        "RETURNING ""t"".""id"", ""t"".""user_id"", ""t"".""amount"", " &
        """t"".""created_at""";
   begin
      Build_Locking_Select_SQL (Lock_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Lock_SQL),
             "Build_Locking_Select_SQL (FOR UPDATE SKIP LOCKED) exact match");

      Build_Locking_Select_SQL (No_Wait_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_No_Wait_SQL),
             "Build_Locking_Select_SQL (FOR NO KEY UPDATE NOWAIT) match");

      Build_Claim_CTE_SQL (CTE_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_CTE_SQL),
             "Build_Claim_CTE_SQL exact match");

      Clear (Params);
      Bind_Int64 (Params, 7, Status);
      Bind_Timestamptz (Params, 1_000_000, Status);
      Bind_Int64 (Params, 5, Status);
      Encode_Locking_Select (Lock_Spec, Params, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Locking_Select succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 5,
             "Encode_Locking_Select is pooler-safe");

      Bind_Int64 (Params, 0, Status);
      Encode_Claim_CTE (CTE_Spec, Params, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Claim_CTE succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 5,
             "Encode_Claim_CTE is pooler-safe");

      --  Decode claimed batch (1 row)
      Cols (1) := (Name => Ident_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (2) := (Name => Ident_User_Id, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (3) := (Name => Ident_Amount, Type_OID => OID_Int8,
                   Format => Format_Binary, Name_Truncated => False);
      Cols (4) := (Name => Ident_Created_At, Type_OID => OID_Timestamptz,
                   Format => Format_Binary, Name_Truncated => False);

      Encode_Int64 (Val_Buf, 1, 501);
      Encode_Int64 (Val_Buf, 9, 7);
      Encode_Int64 (Val_Buf, 17, 0);
      Encode_Int64 (Val_Buf, 25, 1_000_000);
      Cells (1) := (Is_Null => False, Span => (First => 1, Length => 8));
      Cells (2) := (Is_Null => False, Span => (First => 9, Length => 8));
      Cells (3) := (Is_Null => False, Span => (First => 17, Length => 8));
      Cells (4) := (Is_Null => False, Span => (First => 25, Length => 8));

      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 4);
      Append_Data_Row_Frame (Resp, R_Pos, Cells, Val_Buf);
      Append_Cmd_Complete (Resp, R_Pos, "UPDATE 1");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      Order_Claim_Batch.Decode_Batch_Response
        (Resp (1 .. R_Pos), C_Res, Consumed);
      Check (C_Res.Outcome = Outcome_OK and then C_Res.Count = 1
             and then C_Res.Items (1).Order_Id = 501
             and then C_Res.Has_Ready,
             "Typed_Claim_Batch decodes claimed row");

      --  Empty claim queue -> Outcome_Empty
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Row_Desc_Frame (Resp, R_Pos, Cols, 4);
      Append_Cmd_Complete (Resp, R_Pos, "UPDATE 0");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      Order_Claim_Batch.Decode_Batch_Response
        (Resp (1 .. R_Pos), C_Res, Consumed);
      Check (C_Res.Outcome = Outcome_Empty and then C_Res.Count = 0
             and then C_Res.Has_Ready,
             "Typed_Claim_Batch maps empty queue to Outcome_Empty");

      Put_Line ("PASS: Test_Postgres_Skip_Locked");
   end Test_Postgres_Skip_Locked;

   procedure Test_Postgres_TTL_Cleanup is
      SQL      : Bounded_SQL;
      Status   : Data_Status;
      Wire_Out : Octet_Array (1 .. 1024) := [others => 0];
      Last     : Byte_Count;
      Is_Safe  : Boolean;
      Frames   : Natural;
      Resp     : Octet_Array (1 .. 512) := [others => 0];
      R_Pos    : Byte_Count := 0;
      C_Res    : Cleanup_Result;
      Consumed : Byte_Count;
      Spark_Ok : Boolean;

      Unbatched_Spec : constant TTL_Cleanup_Spec :=
        (Schema_Name   => Ident_Public,
         Table_Name    => Ident_Sessions,
         Id_Col        => Ident_Id,
         Expiry_Col    => Ident_Expires_At,
         Comparison    => Older_Than,
         Batched       => False,
         Skip_Locked   => False,
         Has_Scope_Col => False,
         Scope_Col     => Empty_Ident);

      Expected_Batched_SQL : constant String :=
        "DELETE FROM ""public"".""sessions"" WHERE ""id"" IN " &
        "(SELECT ""id"" FROM ""public"".""sessions"" " &
        "WHERE ""expires_at"" <= $1 ORDER BY ""expires_at"" ASC " &
        "LIMIT $2 FOR UPDATE SKIP LOCKED)";

      Expected_Scoped_SQL : constant String :=
        "DELETE FROM ""public"".""sessions"" WHERE ""id"" IN " &
        "(SELECT ""id"" FROM ""public"".""sessions"" " &
        "WHERE ""expires_at"" < $1 AND ""scope"" = $2 " &
        "ORDER BY ""expires_at"" ASC LIMIT $3 FOR UPDATE SKIP LOCKED)";

      Expected_Unbatched_SQL : constant String :=
        "DELETE FROM ""public"".""sessions"" WHERE ""expires_at"" < $1";
   begin
      Build_TTL_Cleanup_SQL (Session_TTL_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Batched_SQL),
             "Build_TTL_Cleanup_SQL (batched SKIP LOCKED) exact match");

      Build_TTL_Cleanup_SQL (Scoped_TTL_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Scoped_SQL),
             "Build_TTL_Cleanup_SQL (scoped batched) exact match");

      Build_TTL_Cleanup_SQL (Unbatched_Spec, SQL, Status);
      Check (Status = Data_OK
             and then SQL.Data (1 .. SQL.Length)
                        = From_String (Expected_Unbatched_SQL),
             "Build_TTL_Cleanup_SQL (unbatched) exact match");

      Encode_TTL_Cleanup
        (Session_TTL_Spec, 5_000_000, 500, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_TTL_Cleanup succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 4,
             "Encode_TTL_Cleanup is pooler-safe");

      Encode_Scoped_TTL_Cleanup
        (Scoped_TTL_Spec, 5_000_000, "otp", 250, Wire_Out, Last, Status);
      Check (Status = Data_OK, "Encode_Scoped_TTL_Cleanup succeeds");
      Verify_Pooler_Safe_Batch (Wire_Out (1 .. Last), Is_Safe, Frames, Status);
      Check (Status = Data_OK and then Is_Safe and then Frames = 4,
             "Encode_Scoped_TTL_Cleanup is pooler-safe");

      --  Decode DELETE 42 response
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, Backend_Tag_Parse_Complete, Empty_Octets);
      Append_Frame (Resp, R_Pos, Backend_Tag_Bind_Complete, Empty_Octets);
      Append_Cmd_Complete (Resp, R_Pos, "DELETE 42");
      Append_Ready (Resp, R_Pos, Tx_Idle);

      Decode_TTL_Cleanup_Response (Resp (1 .. R_Pos), C_Res, Consumed);
      Check (C_Res.Outcome = Outcome_OK and then C_Res.Deleted_Count = 42
             and then C_Res.Has_Ready and then C_Res.Tx_Status = Tx_Idle
             and then Consumed = R_Pos,
             "Decode_TTL_Cleanup_Response reports 42 deleted rows");

      --  Incomplete response (missing ReadyForQuery) -> Outcome_Protocol_Error
      Decode_TTL_Cleanup_Response (Resp (1 .. R_Pos - 6), C_Res, Consumed);
      Check (C_Res.Outcome = Outcome_Protocol_Error
             and then not C_Res.Has_Ready,
             "Decode_TTL_Cleanup_Response rejects truncated response");

      --  Exercise SPARK_Mode => On ORM verification harness at runtime
      Exercise_Verified_ORM (Resp (1 .. R_Pos), Wire_Out, Spark_Ok);
      Check (Spark_Ok, "Spark_ORM_Verify exercised");

      Put_Line ("PASS: Test_Postgres_TTL_Cleanup");
   end Test_Postgres_TTL_Cleanup;

begin
   Test_Types_And_Values;
   Test_Protocol_And_Framing;
   Test_Custom_Query;
   Test_Schema_Validation;
   Test_Crud_Repository;
   Test_Pooler_Integration;
   Test_JSONB_Codec;
   Test_Typed_Join;
   Test_Postgres_Upsert;
   Test_Postgres_Skip_Locked;
   Test_Postgres_TTL_Cleanup;
   Put_Line ("ALL TESTS PASSED");
end Test_PG_Data;
