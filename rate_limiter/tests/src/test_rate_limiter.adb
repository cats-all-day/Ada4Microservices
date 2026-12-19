--  Comprehensive unit tests for the pure Sans-I/O Rate_Limiter crate.

with Ada.Text_IO;
with Interfaces;
with Rate_Limiter.Types; use Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;
with Spark_Rate_Limiter_Verify;

procedure Test_Rate_Limiter is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Test_Keys_And_Validation;
   procedure Test_Quota_And_Windows;
   procedure Test_Eviction_And_Flood;
   procedure Test_Generic_Backends;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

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

      --  Inspect must not mutate table state.
      Tbl.Inspect (T, Make_Request (K, Rule3, 100, 1), D);
      Check (Is_Allowed (D)
               and then D.Remaining = 2
               and then Tbl.Active_Count (T) = 0,
             "inspect does not insert");

      --  Allow 3 requests in [100, 110).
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

      --  4th request throttled; must NOT consume quota or advance used.
      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 104, 1), D);
      Check (Is_Throttled (D)
               and then D.Status = Status_Throttled
               and then D.Used = 3
               and then D.Remaining = 0
               and then D.Retry_After_Seconds = 6,
             "req 4 throttled");

      --  Backward clock skew inside same window must NOT bypass throttle.
      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 95, 1), D);
      Check (Is_Throttled (D)
               and then D.Used = 3
               and then D.Retry_After_Seconds = 10,
             "backward clock skew clamped and still throttled");

      --  Window rollover resets quota.
      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 110, 2), D);
      Check (Is_Allowed (D)
               and then D.Used = 2
               and then D.Remaining = 1
               and then D.Reset_At_Seconds = 120,
             "window rollover + cost=2");

      --  Cost=2 exceeds remaining=1, throttled with remaining=1 unchanged.
      Tbl.Check_And_Record (T, Make_Request (K, Rule3, 111, 2), D);
      Check (Is_Throttled (D)
               and then D.Used = 2
               and then D.Remaining = 1
               and then D.Retry_After_Seconds = 9,
             "multi-cost throttled keeps remaining");

      --  Mid-window stricter policy reduction.
      Tbl.Check_And_Record (T, Make_Request (K, Rule1, 112, 1), D);
      Check (Is_Throttled (D)
               and then D.Limit = 1
               and then D.Used = 2
               and then D.Remaining = 0,
             "mid-window policy reduction");

      --  Invalid request does not mutate table.
      Tbl.Check_And_Record (T, Make_Request (Empty_Key, Rule3, 112, 1), D);
      Check (Is_Error (D) and then D.Status = Status_Invalid_Key
               and then Tbl.Active_Count (T) = 1,
             "invalid request leaves table untouched");

      --  Purge_Expired & Reset.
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

      --  Fill all 4 slots (k1 expires at 110, k2..k4 expire at 120).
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

      --  Expired slot k1 is reclaimed without counting as live eviction.
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k5"), Rule, 113, 1), D);
      Check (Is_Allowed (D)
               and then not D.Evicted_Existing
               and then Small.Active_Count (T) = 4,
             "expired slot reclaimed");

      --  Touch k2 so k3 becomes LRU.
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k2"), Rule, 114, 1), D);
      Check (Is_Allowed (D) and then D.Used = 2, "touch k2");

      --  All 4 slots active; k6 must evict LRU (k3).
      Small.Check_And_Record
        (T, Make_Request (Make_Key ("k6"), Rule, 115, 1), D);
      Check (Is_Allowed (D)
               and then D.Evicted_Existing
               and then Small.Active_Count (T) = 4,
             "live LRU evicted");

      --  k3 was evicted so inspecting it starts fresh (Used=0, Remaining=1).
      Small.Inspect (T, Make_Request (Make_Key ("k3"), Rule, 115, 1), D);
      Check (Is_Allowed (D) and then D.Remaining = 1, "k3 was LRU victim");

      --  k2 was touched and MUST still be present with Used = 2 (throttled).
      Small.Inspect (T, Make_Request (Make_Key ("k2"), Rule, 115, 1), D);
      Check (Is_Throttled (D) and then D.Used = 2, "k2 survived LRU eviction");

      --  1,000 spoofed keys must never exceed Max_Entries = 4.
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

      --  Invalid string key rejected before calling backend.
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

begin
   Test_Keys_And_Validation;
   Test_Quota_And_Windows;
   Test_Eviction_And_Flood;
   Test_Generic_Backends;
   Ada.Text_IO.Put_Line ("ALL RATE_LIMITER TESTS PASSED");
end Test_Rate_Limiter;
