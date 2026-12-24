--  Comprehensive unit tests for the pure Sans-I/O Rate_Limiter crate
--  (in-memory Memory_Table, generic Limiter facade, and PostgreSQL backend).

with Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Protocol;
with PG_Data.Postgres;
with Rate_Limiter.Types;            use Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;
with Rate_Limiter.Postgres_Store;   use Rate_Limiter.Postgres_Store;
with Rate_Limiter.Postgres_Backend;
with Spark_Rate_Limiter_Verify;

procedure Test_Rate_Limiter is
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type PG_Wire.Types.Transaction_Status;

   procedure Check (Cond : Boolean; Msg : String);
   function Contains_Substring (Haystack, Needle : String) return Boolean;
   function SQL_To_String (SQL : PG_Data.Types.Bounded_SQL) return String;
   procedure Append_PG_Frame
     (Buf     : in out PG_Wire.Types.Octet_Array;
      Pos     : in out PG_Wire.Types.Byte_Count;
      Tag     : PG_Wire.Types.Octet;
      Payload : PG_Wire.Types.Octet_Array);
   procedure Append_Window_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count);
   procedure Append_Window_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Row_Id   : PG_Wire.Types.Int64;
      Key      : Rate_Key;
      WS_Sec   : Interfaces.Integer_64;
      Exp_Sec  : Interfaces.Integer_64;
      Used_Cnt : PG_Wire.Types.Int64;
      Allowed  : Boolean);
   procedure Append_Cmd_Complete
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tag : String);
   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status);
   procedure Append_Error_Frame
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      SQLSTATE : String;
      Message  : String);
   procedure Build_Upsert_OK_Response
     (Buf      : out PG_Wire.Types.Octet_Array;
      Len      : out PG_Wire.Types.Byte_Count;
      Row_Id   : PG_Wire.Types.Int64;
      Key      : Rate_Key;
      WS_Sec   : Interfaces.Integer_64;
      Exp_Sec  : Interfaces.Integer_64;
      Used_Cnt : PG_Wire.Types.Int64;
      Allowed  : Boolean);
   procedure Build_Delete_OK_Response
     (Buf : out PG_Wire.Types.Octet_Array;
      Len : out PG_Wire.Types.Byte_Count;
      Tag : String);

   procedure Test_Keys_And_Validation;
   procedure Test_Quota_And_Windows;
   procedure Test_Eviction_And_Flood;
   procedure Test_Generic_Backends;
   procedure Test_Postgres_Upsert_Encoding;
   procedure Test_Postgres_Decision_Mapping;
   procedure Test_Postgres_TTL_Cleanup;
   procedure Test_Postgres_Backend_Facade;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   function Contains_Substring (Haystack, Needle : String) return Boolean is
   begin
      if Needle'Length = 0 then
         return True;
      end if;
      if Haystack'Length < Needle'Length then
         return False;
      end if;
      for I in Haystack'First .. Haystack'Last - Needle'Length + 1 loop
         if Haystack (I .. I + Needle'Length - 1) = Needle then
            return True;
         end if;
      end loop;
      return False;
   end Contains_Substring;

   function SQL_To_String (SQL : PG_Data.Types.Bounded_SQL) return String is
      S : String (1 .. SQL.Length);
   begin
      for I in 1 .. SQL.Length loop
         S (I) := Character'Val (Natural (SQL.Data (I)));
      end loop;
      return S;
   end SQL_To_String;

   procedure Append_PG_Frame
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
   end Append_PG_Frame;

   procedure Append_Window_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 6);
      for I in 1 .. 6 loop
         declare
            Col : constant PG_Data.Types.Bounded_Ident :=
              Window_Table_Metadata.Columns (I).Name;
         begin
            PG_Wire.Codec.Encode_CString
              (Col.Data (1 .. Col.Length), Pay, P, Nxt, W);
            Check (PG_Wire.Types.Is_OK (W), "row desc col name");
            P := Nxt;
            PG_Wire.Codec.Encode_UInt32 (Pay, P, 0);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 4, PG_Wire.Types.Int16 (I));
            PG_Wire.Codec.Encode_UInt32
              (Pay, P + 6, Window_Table_Metadata.Columns (I).Expected_OID);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 10, 8);
            PG_Wire.Codec.Encode_Int32 (Pay, P + 12, -1);
            PG_Wire.Codec.Encode_Int16
              (Pay, P + 16,
               PG_Wire.Types.To_Wire (PG_Wire.Types.Format_Binary));
            P := P + 18;
         end;
      end loop;
      Append_PG_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Row_Description,
         Pay (1 .. P - 1));
   end Append_Window_Row_Desc;

   procedure Append_Window_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Row_Id   : PG_Wire.Types.Int64;
      Key      : Rate_Key;
      WS_Sec   : Interfaces.Integer_64;
      Exp_Sec  : Interfaces.Integer_64;
      Used_Cnt : PG_Wire.Types.Int64;
      Allowed  : Boolean)
   is
      Pay        : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P          : PG_Wire.Types.Cursor_Index := 3;
      WS_Micros  : PG_Wire.Types.Int64;
      Exp_Micros : PG_Wire.Types.Int64;
      OK_WS      : Boolean;
      OK_Exp     : Boolean;
   begin
      Unix_Seconds_To_PG_Micros (WS_Sec, WS_Micros, OK_WS);
      Unix_Seconds_To_PG_Micros (Exp_Sec, Exp_Micros, OK_Exp);
      Check (OK_WS and then OK_Exp, "row timestamp conversion");

      PG_Wire.Codec.Encode_Int16 (Pay, 1, 6);

      --  Col 1: id (INT8)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Row_Id);
      P := P + 12;

      --  Col 2: rate_key (BYTEA)
      PG_Wire.Codec.Encode_Int32 (Pay, P, PG_Wire.Types.Int32 (Key.Length));
      P := P + 4;
      for I in 0 .. Key.Length - 1 loop
         Pay (P + I) := PG_Wire.Types.Octet (Key.Data (1 + I));
      end loop;
      P := P + Key.Length;

      --  Col 3: window_start (TIMESTAMPTZ)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, WS_Micros);
      P := P + 12;

      --  Col 4: expires_at (TIMESTAMPTZ)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Exp_Micros);
      P := P + 12;

      --  Col 5: used_count (INT8)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Used_Cnt);
      P := P + 12;

      --  Col 6: last_allowed (BOOL)
      PG_Wire.Codec.Encode_Int32 (Pay, P, 1);
      Pay (P + 4) := (if Allowed then 1 else 0);
      P := P + 5;

      Append_PG_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Data_Row, Pay (1 .. P - 1));
   end Append_Window_Data_Row;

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
      Append_PG_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Command_Complete,
         Pay (1 .. Nxt - 1));
   end Append_Cmd_Complete;

   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status)
   is
      Pay : constant PG_Wire.Types.Octet_Array (1 .. 1) :=
        [1 => PG_Wire.Types.To_Wire (Tx)];
   begin
      Append_PG_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Ready_For_Query, Pay);
   end Append_Ready;

   procedure Append_Error_Frame
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      SQLSTATE : String;
      Message  : String)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 512) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 1;
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      Pay (P) := PG_Wire.Types.Err_Field_Severity_Unloc;
      PG_Wire.Codec.Encode_CString
        (PG_Wire.Types.From_String ("ERROR"), Pay, P + 1, Nxt, W);
      Check (PG_Wire.Types.Is_OK (W), "err sev");
      P := Nxt;

      Pay (P) := PG_Wire.Types.Err_Field_Code;
      PG_Wire.Codec.Encode_CString
        (PG_Wire.Types.From_String (SQLSTATE), Pay, P + 1, Nxt, W);
      Check (PG_Wire.Types.Is_OK (W), "err sqlstate");
      P := Nxt;

      Pay (P) := PG_Wire.Types.Err_Field_Message;
      PG_Wire.Codec.Encode_CString
        (PG_Wire.Types.From_String (Message), Pay, P + 1, Nxt, W);
      Check (PG_Wire.Types.Is_OK (W), "err msg");
      P := Nxt;

      Pay (P) := 0;
      Append_PG_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Error_Response, Pay (1 .. P));
   end Append_Error_Frame;

   procedure Build_Upsert_OK_Response
     (Buf      : out PG_Wire.Types.Octet_Array;
      Len      : out PG_Wire.Types.Byte_Count;
      Row_Id   : PG_Wire.Types.Int64;
      Key      : Rate_Key;
      WS_Sec   : Interfaces.Integer_64;
      Exp_Sec  : Interfaces.Integer_64;
      Used_Cnt : PG_Wire.Types.Int64;
      Allowed  : Boolean)
   is
      Empty : constant PG_Wire.Types.Octet_Array (1 .. 0) := [];
   begin
      Buf := [others => 0];
      Len := 0;
      Append_PG_Frame (Buf, Len, PG_Wire.Types.Backend_Tag_Parse_Complete,
                       Empty);
      Append_PG_Frame (Buf, Len, PG_Wire.Types.Backend_Tag_Bind_Complete,
                       Empty);
      Append_Window_Row_Desc (Buf, Len);
      Append_Window_Data_Row
        (Buf, Len, Row_Id, Key, WS_Sec, Exp_Sec, Used_Cnt, Allowed);
      Append_Cmd_Complete (Buf, Len, "INSERT 0 1");
      Append_Ready (Buf, Len, PG_Wire.Types.Tx_Idle);
   end Build_Upsert_OK_Response;

   procedure Build_Delete_OK_Response
     (Buf : out PG_Wire.Types.Octet_Array;
      Len : out PG_Wire.Types.Byte_Count;
      Tag : String)
   is
      Empty : constant PG_Wire.Types.Octet_Array (1 .. 0) := [];
   begin
      Buf := [others => 0];
      Len := 0;
      Append_PG_Frame (Buf, Len, PG_Wire.Types.Backend_Tag_Parse_Complete,
                       Empty);
      Append_PG_Frame (Buf, Len, PG_Wire.Types.Backend_Tag_Bind_Complete,
                       Empty);
      Append_Cmd_Complete (Buf, Len, Tag);
      Append_Ready (Buf, Len, PG_Wire.Types.Tx_Idle);
   end Build_Delete_OK_Response;

   procedure Test_Keys_And_Validation is
      K1   : constant Rate_Key := Make_Key ("client-1");
      K2   : constant Rate_Key := Make_Key ("client-1");
      K3   : constant Rate_Key := Make_Key ("client-2");
      CK   : Rate_Key;
      OK   : Boolean;
      Long : constant String (1 .. Max_Key_Length) := [others => 'x'];
      Stat : Decision_Status;
      Rule : constant Rate_Policy := Make_Policy (10, 60);
      WS   : Interfaces.Integer_64;
      RA   : Interfaces.Integer_64;
      NewU : Natural;
      D    : Rate_Decision;
   begin
      Check (Key_Valid (K1) and then Keys_Equal (K1, K2), "equal keys");
      Check (not Keys_Equal (K1, K3), "unequal keys");
      Check (Hash_Key (K1) = Hash_Key (K2), "equal key hashes");
      Check (Hash_Key (K1) /= Hash_Key (K3), "distinct key hashes");

      Make_Composite_Key ("ip", "203.0.113.5", CK, OK);
      Check (OK and then CK.Length = 14, "composite key ok");
      Check (Keys_Equal (CK, Make_Key ("ip:203.0.113.5")),
             "composite key text");

      Make_Composite_Key ("", "abc", CK, OK);
      Check (not OK and then not Key_Valid (CK), "empty scope rejected");
      Make_Composite_Key ("ip", Long, CK, OK);
      Check (not OK and then not Key_Valid (CK),
             "overlong composite rejected");

      Validate_Request (Make_Request (Empty_Key, Rule, 100, 1), Stat);
      Check (Stat = Status_Invalid_Key, "invalid key");
      Validate_Request
        (Make_Request (K1, (Limit => 0, Window_Seconds => 60), 100, 1), Stat);
      Check (Stat = Status_Invalid_Policy, "invalid policy limit=0");
      Validate_Request
        (Make_Request (K1, (Limit => 10, Window_Seconds => 0), 100, 1), Stat);
      Check (Stat = Status_Invalid_Policy, "invalid policy window=0");
      Validate_Request (Make_Request (K1, Rule, 100, 0), Stat);
      Check (Stat = Status_Invalid_Cost, "invalid cost=0");
      Validate_Request (Make_Request (K1, Rule, 100, Max_Cost + 1), Stat);
      Check (Stat = Status_Overflow, "overflow cost");
      Validate_Request (Make_Request (K1, Rule, -1, 1), Stat);
      Check (Stat = Status_Invalid_Timestamp, "negative timestamp");
      Validate_Request
        (Make_Request (K1, Rule, Max_Timestamp_Seconds + 1, 1), Stat);
      Check (Stat = Status_Overflow, "overflow timestamp");
      Validate_Request (Make_Request (K1, Rule, 100, 1), Stat);
      Check (Stat = Status_OK, "valid request");

      Compute_Window_Bounds (125, 60, WS, RA);
      Check (WS = 120 and then RA = 180, "window bounds 125/60");
      Compute_Window_Bounds (0, 10, WS, RA);
      Check (WS = 0 and then RA = 10, "window bounds 0/10");

      Evaluate_Quota (10, Rule, 1, 125, 180, False, NewU, D);
      Check (Is_Throttled (D)
               and then NewU = 10
               and then D.Remaining = 0
               and then D.Retry_After_Seconds = 55,
             "Evaluate_Quota throttled");

      Ada.Text_IO.Put_Line ("PASS: Test_Keys_And_Validation");
   end Test_Keys_And_Validation;

   procedure Test_Quota_And_Windows is
      package Tbl is new Rate_Limiter.Memory_Table (Max_Entries => 8);
      T      : Tbl.Rate_Table;
      K      : constant Rate_Key := Make_Key ("203.0.113.10");
      Rule3  : constant Rate_Policy := Make_Policy (3, 10);
      Rule1  : constant Rate_Policy := Make_Policy (1, 10);
      D      : Rate_Decision;
      Purged : Tbl.Entry_Count;
   begin
      Tbl.Initialize (T);
      Check (Tbl.Capacity = 8 and then Tbl.Active_Count (T) = 0, "init empty");

      Tbl.Inspect (T, Make_Request (K, Rule3, 100, 1), D);
      Check (Is_Allowed (D)
               and then D.Remaining = 2
               and then Tbl.Active_Count (T) = 0,
             "inspect does not insert");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 100, 1), D);
      Check (Is_Allowed (D) and then D.Used = 1 and then D.Remaining = 2
               and then D.Reset_At_Seconds = 110
               and then D.Retry_After_Seconds = 0
               and then not D.Evicted_Existing,
             "req 1 allowed");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 102, 1), D);
      Check (Is_Allowed (D) and then D.Used = 2 and then D.Remaining = 1,
             "req 2 allowed");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 103, 1), D);
      Check (Is_Allowed (D) and then D.Used = 3 and then D.Remaining = 0,
             "req 3 allowed");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 104, 1), D);
      Check (Is_Throttled (D)
               and then D.Status = Status_Throttled
               and then D.Used = 3
               and then D.Remaining = 0
               and then D.Retry_After_Seconds = 6,
             "req 4 throttled");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 95, 1), D);
      Check (Is_Throttled (D)
               and then D.Used = 3
               and then D.Retry_After_Seconds = 10,
             "backward clock skew clamped and still throttled");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 110, 2), D);
      Check (Is_Allowed (D)
               and then D.Used = 2
               and then D.Remaining = 1
               and then D.Reset_At_Seconds = 120,
             "window rollover + cost=2");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 111, 2), D);
      Check (Is_Throttled (D)
               and then D.Used = 2
               and then D.Remaining = 1
               and then D.Retry_After_Seconds = 9,
             "multi-cost throttled keeps remaining");

      Tbl.Check_And_Record (T, Make_Request (K, Rule1, 112, 1), D);
      Check (Is_Throttled (D)
               and then D.Limit = 1
               and then D.Used = 2
               and then D.Remaining = 0,
             "mid-window policy reduction");

      Tbl.Check_And_Record (T, Make_Request (Empty_Key, Rule3, 112, 1), D);
      Check (Is_Error (D) and then D.Status = Status_Invalid_Key
               and then Tbl.Active_Count (T) = 1,
             "invalid request leaves table untouched");

      Tbl.Purge_Expired (T, 119, Purged);
      Check (Purged = 0 and then Tbl.Active_Count (T) = 1, "not yet expired");
      Tbl.Purge_Expired (T, 120, Purged);
      Check (Purged = 1 and then Tbl.Active_Count (T) = 0, "expired purged");

      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 200, 1), D);
      Check (Tbl.Active_Count (T) = 1, "reinserted");
      Tbl.Reset (T);
      Check (Tbl.Active_Count (T) = 0, "reset cleared");

      Ada.Text_IO.Put_Line ("PASS: Test_Quota_And_Windows");
   end Test_Quota_And_Windows;

   procedure Test_Eviction_And_Flood is
      package Small is new Rate_Limiter.Memory_Table (Max_Entries => 4);
      T    : Small.Rate_Table;
      Rule : constant Rate_Policy := Make_Policy (2, 10);
      D    : Rate_Decision;
   begin
      Small.Initialize (T);

      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k1"), Rule, 100, 1), D);
      Check (not D.Evicted_Existing and then Small.Active_Count (T) = 1,
             "slot 1");
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k2"), Rule, 110, 1), D);
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k3"), Rule, 111, 1), D);
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k4"), Rule, 112, 1), D);
      Check (Small.Active_Count (T) = 4, "table full at 4");

      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k5"), Rule, 113, 1), D);
      Check (Is_Allowed (D)
               and then not D.Evicted_Existing
               and then Small.Active_Count (T) = 4,
             "expired slot reclaimed");

      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k2"), Rule, 114, 1), D);
      Check (Is_Allowed (D) and then D.Used = 2, "touch k2");

      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k6"), Rule, 115, 1), D);
      Check (Is_Allowed (D)
               and then D.Evicted_Existing
               and then Small.Active_Count (T) = 4,
             "live LRU evicted");

      Small.Inspect (T, Make_Request (Make_Key ("k3"), Rule, 115, 1), D);
      Check (Is_Allowed (D) and then D.Remaining = 1, "k3 was LRU victim");

      Small.Inspect (T, Make_Request (Make_Key ("k2"), Rule, 115, 1), D);
      Check (Is_Throttled (D) and then D.Used = 2, "k2 survived LRU eviction");

      for I in 1 .. 1_000 loop
         declare
            Key_S : constant String := "spoof-" & Integer'Image (I);
         begin
            Small.Check_And_Record
              (T, Make_Request (Make_Key (Key_S), Rule, 115, 1), D);
            Check (Is_Allowed (D) and then D.Evicted_Existing
                     and then Small.Active_Count (T) = 4,
                   "spoofed flood bounded");
         end;
      end loop;

      Ada.Text_IO.Put_Line ("PASS: Test_Eviction_And_Flood");
   end Test_Eviction_And_Flood;

   type Mock_External_Store is record
      Calls : Natural := 0;
   end record;

   procedure Mock_Check
     (State    : in out Mock_External_Store;
      Request  : Check_Request;
      Decision : out Rate_Decision);

   procedure Mock_Check
     (State    : in out Mock_External_Store;
      Request  : Check_Request;
      Decision : out Rate_Decision)
   is
      V : Decision_Status;
   begin
      State.Calls := State.Calls + 1;
      Validate_Request (Request, V);
      if V /= Status_OK then
         Decision := Error_Decision (V);
      elsif State.Calls <= Request.Rule.Limit then
         Decision :=
           (Outcome             => Outcome_Allowed,
            Status              => Status_OK,
            Limit               => Request.Rule.Limit,
            Used                => State.Calls,
            Remaining           => Request.Rule.Limit - State.Calls,
            Reset_At_Seconds    => Request.Now_Seconds + 10,
            Retry_After_Seconds => 0,
            Evicted_Existing    => False);
      else
         Decision :=
           (Outcome             => Outcome_Throttled,
            Status              => Status_Throttled,
            Limit               => Request.Rule.Limit,
            Used                => Request.Rule.Limit,
            Remaining           => 0,
            Reset_At_Seconds    => Request.Now_Seconds + 10,
            Retry_After_Seconds => 10,
            Evicted_Existing    => False);
      end if;
   end Mock_Check;

   function Mock_Valid (State : Mock_External_Store) return Boolean is
     (State.Calls < Natural'Last);

   procedure Test_Generic_Backends is
      package Mock_Lim is new Rate_Limiter.Limiter
        (Backend_State => Mock_External_Store,
         State_Valid   => Mock_Valid,
         Execute_Check => Mock_Check);
      Store  : Mock_External_Store;
      Rule   : constant Rate_Policy := Make_Policy (1, 10);
      D1, D2 : Rate_Decision;
      D3     : Rate_Decision;
      SmallT : Spark_Rate_Limiter_Verify.Small_Table.Rate_Table;
      Purged : Spark_Rate_Limiter_Verify.Small_Table.Entry_Count;
   begin
      Mock_Lim.Evaluate_String_Key (Store, "user-42", Rule, 500, D1);
      Check (Is_Allowed (D1) and then Store.Calls = 1, "mock backend allow");
      Mock_Lim.Evaluate_Composite_Key (Store, "ip", "1.2.3.4", Rule, 500, D2);
      Check (Is_Throttled (D2) and then Store.Calls = 2,
             "mock backend throttle");

      Mock_Lim.Evaluate_String_Key (Store, "", Rule, 500, D3);
      Check (Is_Error (D3) and then D3.Status = Status_Invalid_Key
               and then Store.Calls = 2,
             "facade rejects empty key before backend");

      Spark_Rate_Limiter_Verify.Small_Table.Initialize (SmallT);
      Spark_Rate_Limiter_Verify.Exercise_Small
        (SmallT, "k", "ip", "127.0.0.1", Rule, 500, D1, D2, D3, Purged);
      Check (Is_Error (D1) and then Is_Allowed (D2) and then Is_Allowed (D3)
               and then Purged = 0,
             "verify harness smoke");

      Ada.Text_IO.Put_Line ("PASS: Test_Generic_Backends");
   end Test_Generic_Backends;

   procedure Test_Postgres_Upsert_Encoding is
      SQL        : PG_Data.Types.Bounded_SQL;
      Stat       : PG_Data.Types.Data_Status;
      V_Stat     : Decision_Status;
      Wire_Buf   : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      Wire_Len   : PG_Wire.Types.Byte_Count;
      Is_Safe    : Boolean;
      Frames     : Natural;
      Key        : constant Rate_Key := Make_Key ("ip:203.0.113.9");
      Rule       : constant Rate_Policy := Make_Policy (10, 60);
      Req        : constant Check_Request := Make_Request (Key, Rule, 125, 2);
      Cust_Spec  : constant PG_Data.Postgres.Upsert_Spec :=
        Make_Window_Upsert_Spec
          (PG_Data.Types.Make_Ident ("svc"),
           PG_Data.Types.Make_Ident ("rl_buckets"));
      Seed_Row   : constant Window_Row :=
        (Id               => 7,
         Key              => Key,
         Window_Start_Sec => 120,
         Expires_At_Sec   => 180,
         Used_Count       => 4,
         Last_Allowed     => True);
      Resp_Buf   : PG_Wire.Types.Octet_Array (1 .. 1024);
      Resp_Len   : PG_Wire.Types.Byte_Count;
      Consumed   : PG_Wire.Types.Byte_Count;
      Upsert_Res : Window_Row_Upsert.Upsert_Result;
   begin
      Check (Is_Valid_Window_Upsert_Spec (Window_Upsert_Spec),
             "default upsert spec valid");
      Check (Is_Valid_Window_Upsert_Spec (Cust_Spec),
             "custom upsert spec valid");

      --  Atomic conditional-increment SQL contains ON CONFLICT DO UPDATE.
      Build_Atomic_Check_SQL (Window_Upsert_Spec, SQL, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "build atomic check sql ok");
      declare
         S : constant String := SQL_To_String (SQL);
      begin
         Check (Contains_Substring
                  (S, "INSERT INTO ""public"".""rate_limit_windows"""),
                "atomic sql table ref");
         Check (Contains_Substring
                  (S, "ON CONFLICT (""rate_key"", ""window_start"") " &
                      "DO UPDATE SET"),
                "atomic sql on conflict");
         Check (Contains_Substring (S, "CASE WHEN"), "atomic sql case");
         Check (Contains_Substring (S, "RETURNING ""id"""),
                "atomic sql returning");
      end;

      --  Custom schema/table SQL uses quoted custom identifiers.
      Build_Atomic_Check_SQL (Cust_Spec, SQL, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "build custom atomic sql ok");
      Check (Contains_Substring
               (SQL_To_String (SQL), "INSERT INTO ""svc"".""rl_buckets"""),
             "custom schema/table ref");

      --  Encode_Check_Upsert emits a pooler-safe unnamed Extended Query batch.
      Encode_Check_Upsert
        (Window_Upsert_Spec, Req, Wire_Buf, Wire_Len, Stat, V_Stat);
      Check (Stat = PG_Data.Types.Data_OK and then V_Stat = Status_OK,
             "encode check upsert ok");
      PG_Data.Protocol.Verify_Pooler_Safe_Batch
        (Wire_Buf (1 .. Wire_Len), Is_Safe, Frames, Stat);
      Check (Stat = PG_Data.Types.Data_OK and then Is_Safe and then Frames = 5,
             "atomic check upsert pooler-safe 5 frames");

      --  Invalid request rejected locally without emitting wire bytes.
      Encode_Check_Upsert
        (Window_Upsert_Spec, Make_Request (Empty_Key, Rule, 125, 1),
         Wire_Buf, Wire_Len, Stat, V_Stat);
      Check (Stat /= PG_Data.Types.Data_OK
               and then V_Stat = Status_Invalid_Key
               and then Wire_Len = 0,
             "invalid key rejected before wire encode");

      --  Overflow timestamp beyond PG 9999-12-31 rejected cleanly.
      Encode_Check_Upsert
        (Window_Upsert_Spec,
         Make_Request (Key, Rule, Max_PG_Unix_Seconds + 100, 1),
         Wire_Buf, Wire_Len, Stat, V_Stat);
      Check (Stat /= PG_Data.Types.Data_OK
               and then V_Stat = Status_Overflow
               and then Wire_Len = 0,
             "pg timestamp overflow rejected");

      --  Direct PG_Data.Postgres.Typed_Upsert encode & decode round-trip.
      Window_Row_Upsert.Encode_Upsert (Seed_Row, Wire_Buf, Wire_Len, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "typed upsert encode ok");
      PG_Data.Protocol.Verify_Pooler_Safe_Batch
        (Wire_Buf (1 .. Wire_Len), Is_Safe, Frames, Stat);
      Check (Stat = PG_Data.Types.Data_OK and then Is_Safe and then Frames = 5,
             "typed upsert pooler-safe");

      Build_Upsert_OK_Response
        (Resp_Buf, Resp_Len, 7, Key, 120, 180, 4, True);
      Window_Row_Upsert.Decode_Upsert_Response
        (Resp_Buf (1 .. Resp_Len), Upsert_Res, Consumed);
      Check (Upsert_Res.Outcome = PG_Data.Types.Outcome_OK
               and then Upsert_Res.Has_Ready
               and then Consumed = Resp_Len
               and then Upsert_Res.Entity.Id = 7
               and then Keys_Equal (Upsert_Res.Entity.Key, Key)
               and then Upsert_Res.Entity.Used_Count = 4
               and then Upsert_Res.Entity.Last_Allowed,
             "typed upsert decode round-trip");

      Ada.Text_IO.Put_Line ("PASS: Test_Postgres_Upsert_Encoding");
   end Test_Postgres_Upsert_Encoding;

   procedure Test_Postgres_Decision_Mapping is
      Key       : constant Rate_Key := Make_Key ("tenant:alpha");
      Rule3     : constant Rate_Policy := Make_Policy (3, 10);
      Rule1     : constant Rate_Policy := Make_Policy (1, 10);
      Buf       : PG_Wire.Types.Octet_Array (1 .. 1024);
      Len       : PG_Wire.Types.Byte_Count;
      Consumed  : PG_Wire.Types.Byte_Count;
      D         : Rate_Decision;
      Outcome   : PG_Data.Types.Operation_Outcome;
      Has_Ready : Boolean;
      Tx_Status : PG_Wire.Types.Transaction_Status;
      Empty     : constant PG_Wire.Types.Octet_Array (1 .. 0) := [];
   begin
      --  1. Allowed decision: Used=1/3, Remaining=2, Reset_At=110.
      Build_Upsert_OK_Response (Buf, Len, 1, Key, 100, 110, 1, True);
      Decode_Check_Response
        (Make_Request (Key, Rule3, 100, 1), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Outcome = PG_Data.Types.Outcome_OK
               and then Has_Ready
               and then Tx_Status = PG_Wire.Types.Tx_Idle
               and then Consumed = Len
               and then Is_Allowed (D)
               and then D.Used = 1
               and then D.Remaining = 2
               and then D.Reset_At_Seconds = 110
               and then D.Retry_After_Seconds = 0,
             "pg decode allowed");

      --  2. Throttled decision: Used=3/3, Remaining=0, Retry_After=6.
      Build_Upsert_OK_Response (Buf, Len, 1, Key, 100, 110, 3, False);
      Decode_Check_Response
        (Make_Request (Key, Rule3, 104, 1), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Outcome = PG_Data.Types.Outcome_OK
               and then Is_Throttled (D)
               and then D.Used = 3
               and then D.Remaining = 0
               and then D.Reset_At_Seconds = 110
               and then D.Retry_After_Seconds = 6,
             "pg decode throttled");

      --  3. Multi-cost throttled: Used=2/3, Cost=2 -> Remaining=1, Retry=9.
      Build_Upsert_OK_Response (Buf, Len, 1, Key, 110, 120, 2, False);
      Decode_Check_Response
        (Make_Request (Key, Rule3, 111, 2), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Is_Throttled (D)
               and then D.Used = 2
               and then D.Remaining = 1
               and then D.Retry_After_Seconds = 9,
             "pg decode multi-cost throttled");

      --  4. Mid-window stricter policy: Used=3, Limit=1 -> Remaining=0.
      Build_Upsert_OK_Response (Buf, Len, 1, Key, 110, 120, 3, False);
      Decode_Check_Response
        (Make_Request (Key, Rule1, 112, 1), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Is_Throttled (D)
               and then D.Limit = 1
               and then D.Used = 3
               and then D.Remaining = 0,
             "pg decode stricter policy");

      --  5. Inconsistent row (Last_Allowed=True, Used > Limit) fails closed.
      Build_Upsert_OK_Response (Buf, Len, 1, Key, 100, 110, 5, True);
      Decode_Check_Response
        (Make_Request (Key, Rule3, 100, 1), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Is_Error (D) and then D.Status = Status_Backend_Error,
             "inconsistent allowed row fails closed");

      --  6. Backend ErrorResponse (40001) + ReadyForQuery fails closed.
      Buf := [others => 0];
      Len := 0;
      Append_PG_Frame
        (Buf, Len, PG_Wire.Types.Backend_Tag_Parse_Complete, Empty);
      Append_Error_Frame (Buf, Len, "40001", "serialization failure");
      Append_Ready (Buf, Len, PG_Wire.Types.Tx_Idle);
      Decode_Check_Response
        (Make_Request (Key, Rule3, 100, 1), Buf (1 .. Len),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Outcome = PG_Data.Types.Outcome_Backend_Error
               and then Has_Ready
               and then Is_Error (D)
               and then D.Status = Status_Backend_Error,
             "pg backend error fails closed");

      --  7. Truncated wire response fails closed with Has_Ready = False.
      Decode_Check_Response
        (Make_Request (Key, Rule3, 100, 1), Buf (1 .. 5),
         D, Consumed, Outcome, Has_Ready, Tx_Status);
      Check (Outcome = PG_Data.Types.Outcome_Protocol_Error
               and then not Has_Ready
               and then Is_Error (D)
               and then D.Status = Status_Backend_Error,
             "truncated response fails closed");

      Ada.Text_IO.Put_Line ("PASS: Test_Postgres_Decision_Mapping");
   end Test_Postgres_Decision_Mapping;

   procedure Test_Postgres_TTL_Cleanup is
      SQL       : PG_Data.Types.Bounded_SQL;
      Stat      : PG_Data.Types.Data_Status;
      Wire_Buf  : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      Wire_Len  : PG_Wire.Types.Byte_Count;
      Is_Safe   : Boolean;
      Frames    : Natural;
      Resp_Buf  : PG_Wire.Types.Octet_Array (1 .. 512);
      Resp_Len  : PG_Wire.Types.Byte_Count;
      Consumed  : PG_Wire.Types.Byte_Count;
      Cleanup   : PG_Data.Postgres.Cleanup_Result;
      Unbatched : constant PG_Data.Postgres.TTL_Cleanup_Spec :=
        Make_TTL_Cleanup_Spec
          (Default_Schema_Name, Default_Table_Name,
           Batched => False, Skip_Locked => False);
   begin
      --  Batched SKIP LOCKED TTL SQL via PG_Data.Postgres.
      PG_Data.Postgres.Build_TTL_Cleanup_SQL (Window_TTL_Spec, SQL, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "build batched ttl sql ok");
      declare
         S : constant String := SQL_To_String (SQL);
      begin
         Check (Contains_Substring
                  (S, "DELETE FROM ""public"".""rate_limit_windows"" " &
                      "WHERE ""id"" IN"),
                "batched ttl delete in");
         Check (Contains_Substring (S, """expires_at"" <= $1"),
                "batched ttl expiry filter");
         Check (Contains_Substring (S, "LIMIT $2 FOR UPDATE SKIP LOCKED"),
                "batched ttl skip locked");
      end;

      --  Encode batched TTL cleanup and verify pooler-safe framing.
      Encode_TTL_Cleanup
        (Window_TTL_Spec, 1_700_000_000, 500, Wire_Buf, Wire_Len, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "encode batched ttl ok");
      PG_Data.Protocol.Verify_Pooler_Safe_Batch
        (Wire_Buf (1 .. Wire_Len), Is_Safe, Frames, Stat);
      Check (Stat = PG_Data.Types.Data_OK and then Is_Safe and then Frames = 4,
             "batched ttl pooler-safe 4 frames");

      --  Encode unbatched TTL cleanup.
      Encode_TTL_Cleanup
        (Unbatched, 1_700_000_000, 100, Wire_Buf, Wire_Len, Stat);
      Check (Stat = PG_Data.Types.Data_OK, "encode unbatched ttl ok");

      --  Decode DELETE 42 response.
      Build_Delete_OK_Response (Resp_Buf, Resp_Len, "DELETE 42");
      Decode_TTL_Cleanup_Response
        (Resp_Buf (1 .. Resp_Len), Cleanup, Consumed);
      Check (Cleanup.Outcome = PG_Data.Types.Outcome_OK
               and then Cleanup.Has_Ready
               and then Cleanup.Deleted_Count = 42
               and then Consumed = Resp_Len,
             "decode ttl cleanup count=42");

      --  Overflow timestamp rejected.
      Encode_TTL_Cleanup
        (Window_TTL_Spec, Max_PG_Unix_Seconds + 1, 100,
         Wire_Buf, Wire_Len, Stat);
      Check (Stat /= PG_Data.Types.Data_OK and then Wire_Len = 0,
             "ttl overflow timestamp rejected");

      Ada.Text_IO.Put_Line ("PASS: Test_Postgres_TTL_Cleanup");
   end Test_Postgres_TTL_Cleanup;

   type Sim_PG_Transport is record
      Calls         : Natural := 0;
      Fail_Next     : Boolean := False;
      Next_Used     : PG_Wire.Types.Int64 := 1;
      Next_Allowed  : Boolean := True;
      Next_WS       : Interfaces.Integer_64 := 100;
      Next_Exp      : Interfaces.Integer_64 := 110;
      Next_Key      : Rate_Key := Make_Key ("client-pg");
      Is_Cleanup    : Boolean := False;
   end record;

   function Sim_PG_Valid (T : Sim_PG_Transport) return Boolean is
     (T.Calls < Natural'Last);

   procedure Sim_PG_Exchange
     (Transport : in out Sim_PG_Transport;
      Request   : PG_Wire.Types.Octet_Array;
      Response  : out PG_Wire.Types.Octet_Array;
      Resp_Len  : out PG_Wire.Types.Byte_Count;
      OK        : out Boolean);

   procedure Sim_PG_Exchange
     (Transport : in out Sim_PG_Transport;
      Request   : PG_Wire.Types.Octet_Array;
      Response  : out PG_Wire.Types.Octet_Array;
      Resp_Len  : out PG_Wire.Types.Byte_Count;
      OK        : out Boolean)
   is
      Is_Safe : Boolean;
      Frames  : Natural;
      Stat    : PG_Data.Types.Data_Status;
   begin
      Response := [others => 0];
      Resp_Len := 0;
      Transport.Calls := Transport.Calls + 1;

      --  Every emitted request must be pooler-safe unnamed Extended Query.
      PG_Data.Protocol.Verify_Pooler_Safe_Batch
        (Request, Is_Safe, Frames, Stat);
      Check (Stat = PG_Data.Types.Data_OK and then Is_Safe,
             "transport received pooler-safe request");

      if Transport.Fail_Next then
         Transport.Fail_Next := False;
         OK := False;
         return;
      end if;

      if Transport.Is_Cleanup then
         Build_Delete_OK_Response (Response, Resp_Len, "DELETE 5");
      else
         Build_Upsert_OK_Response
           (Response, Resp_Len,
            Row_Id   => PG_Wire.Types.Int64 (Transport.Calls),
            Key      => Transport.Next_Key,
            WS_Sec   => Transport.Next_WS,
            Exp_Sec  => Transport.Next_Exp,
            Used_Cnt => Transport.Next_Used,
            Allowed  => Transport.Next_Allowed);
      end if;
      OK := True;
   end Sim_PG_Exchange;

   procedure Test_Postgres_Backend_Facade is
      package Sim_PG_Backend is new Rate_Limiter.Postgres_Backend
        (Transport_State     => Sim_PG_Transport,
         Transport_Valid     => Sim_PG_Valid,
         Exchange_Round_Trip => Sim_PG_Exchange,
         Wire_Buffer_Size    => 2048);

      --  Verify explicit standalone Rate_Limiter.Limiter instantiation too.
      package Standalone_Limiter is new Rate_Limiter.Limiter
        (Backend_State => Sim_PG_Backend.Backend_State,
         State_Valid   => Sim_PG_Backend.State_Valid,
         Execute_Check => Sim_PG_Backend.Check_And_Record);

      State   : Sim_PG_Backend.Backend_State;
      Rule    : constant Rate_Policy := Make_Policy (2, 10);
      D       : Rate_Decision;
      Deleted : PG_Wire.Types.UInt64;
      OK      : Boolean;

      --  SPARK verification harness smoke for Exercise_Postgres.
      V_State     : Spark_Rate_Limiter_Verify.PG_Backend.Backend_State;
      VD1, VD2    : Rate_Decision;
      VD3         : Rate_Decision;
      V_Deleted   : PG_Wire.Types.UInt64;
      V_Purge_OK  : Boolean;
      V_Up_Stat   : PG_Data.Types.Data_Status;
      V_Up_Out    : PG_Data.Types.Operation_Outcome;
   begin
      --  1. Allowed via built-in Limiter.Evaluate_String_Key.
      State.Transport.Next_Used    := 1;
      State.Transport.Next_Allowed := True;
      Sim_PG_Backend.Limiter.Evaluate_String_Key
        (State, "client-pg", Rule, 100, D);
      Check (Is_Allowed (D)
               and then D.Used = 1
               and then D.Remaining = 1
               and then State.Transport.Calls = 1
               and then State.Checks_Count = 1
               and then State.Last_Ready,
             "pg facade allow");

      --  2. Throttled via standalone Rate_Limiter.Limiter.Evaluate_Composite.
      State.Transport.Next_Key     := Make_Key ("ip:10.0.0.1");
      State.Transport.Next_Used    := 2;
      State.Transport.Next_Allowed := False;
      Standalone_Limiter.Evaluate_Composite_Key
        (State, "ip", "10.0.0.1", Rule, 103, D);
      Check (Is_Throttled (D)
               and then D.Used = 2
               and then D.Remaining = 0
               and then D.Retry_After_Seconds = 7
               and then State.Transport.Calls = 2,
             "pg standalone limiter throttle");

      --  3. Invalid key short-circuits BEFORE transport round-trip.
      Sim_PG_Backend.Limiter.Evaluate_String_Key (State, "", Rule, 103, D);
      Check (Is_Error (D)
               and then D.Status = Status_Invalid_Key
               and then State.Transport.Calls = 2,
             "pg facade rejects empty key without round-trip");

      --  4. Transport failure fails closed cleanly.
      State.Transport.Fail_Next := True;
      Sim_PG_Backend.Limiter.Evaluate_String_Key
        (State, "client-pg", Rule, 104, D);
      Check (Is_Error (D)
               and then D.Status = Status_Backend_Error
               and then not State.Last_Ready
               and then State.Transport.Calls = 3,
             "pg transport error fails closed");

      --  5. Batched TTL cleanup through backend.
      State.Transport.Is_Cleanup := True;
      Sim_PG_Backend.Purge_Expired (State, 200, 100, Deleted, OK);
      Check (OK and then Deleted = 5 and then State.Cleanups_Done = 1,
             "pg backend purge expired");

      --  6. SPARK verify harness smoke test.
      Spark_Rate_Limiter_Verify.Exercise_Postgres
        (V_State, Make_Key ("k"), "k", "ip", "127.0.0.1", Rule, 500,
         VD1, VD2, VD3, V_Deleted, V_Purge_OK, V_Up_Stat, V_Up_Out);
      Check (Is_Error (VD1) and then Is_Error (VD2) and then Is_Error (VD3)
               and then not V_Purge_OK
               and then V_Up_Stat = PG_Data.Types.Data_OK
               and then V_Up_Out = PG_Data.Types.Outcome_Protocol_Error,
             "pg verify harness smoke");

      Ada.Text_IO.Put_Line ("PASS: Test_Postgres_Backend_Facade");
   end Test_Postgres_Backend_Facade;

begin
   Test_Keys_And_Validation;
   Test_Quota_And_Windows;
   Test_Eviction_And_Flood;
   Test_Generic_Backends;
   Test_Postgres_Upsert_Encoding;
   Test_Postgres_Decision_Mapping;
   Test_Postgres_TTL_Cleanup;
   Test_Postgres_Backend_Facade;
   Ada.Text_IO.Put_Line ("ALL RATE_LIMITER TESTS PASSED");
end Test_Rate_Limiter;
