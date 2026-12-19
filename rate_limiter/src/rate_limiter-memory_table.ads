--  Pure SPARK Gold statically bounded in-memory fixed-window rate-limit
--  table with deterministic eviction (free -> expired -> LRU) and strict
--  no-duplicate-key & count invariants.

with Interfaces;
with Rate_Limiter.Types; use Rate_Limiter.Types;

generic
   Max_Entries : Positive;
package Rate_Limiter.Memory_Table
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   subtype Entry_Index is Positive range 1 .. Max_Entries;
   subtype Entry_Count is Natural range 0 .. Max_Entries;

   type Rate_Table is private;

   function Capacity return Positive is (Max_Entries);

   function Active_Count (Table : Rate_Table) return Entry_Count;

   function Table_Invariant (Table : Rate_Table) return Boolean
     with Ghost;

   procedure Initialize (Table : out Rate_Table)
     with Post => Table_Invariant (Table)
                  and then Active_Count (Table) = 0;

   procedure Reset (Table : in out Rate_Table)
     with Pre  => Table_Invariant (Table),
          Post => Table_Invariant (Table)
                  and then Active_Count (Table) = 0;

   procedure Purge_Expired
     (Table       : in out Rate_Table;
      Now_Seconds : Interfaces.Integer_64;
      Purged      : out Entry_Count)
     with Pre  => Table_Invariant (Table)
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds,
          Post => (Active_Count (Table) <= Active_Count (Table)'Old
                   and Long_Long_Integer (Active_Count (Table)'Old) =
                     Long_Long_Integer (Active_Count (Table))
                     + Long_Long_Integer (Purged))
                  and then Table_Invariant (Table);

   --  Read-only check returning the decision without mutating table state.
   procedure Inspect
     (Table    : Rate_Table;
      Request  : Check_Request;
      Decision : out Rate_Decision)
     with Pre  => Table_Invariant (Table),
          Post => Decision_Consistent (Decision);

   --  Atomically checks and records a request in the fixed-capacity table.
   --  Eviction order when key is absent:
   --    1. Lowest-index free slot (Evicted_Existing = False)
   --    2. Lowest-index expired slot (Evicted_Existing = False)
   --    3. Least-recently-used slot, ties broken by lowest index
   --       (Evicted_Existing = True)
   procedure Check_And_Record
     (Table    : in out Rate_Table;
      Request  : Check_Request;
      Decision : out Rate_Decision)
     with Pre  => Table_Invariant (Table),
          Post => Table_Invariant (Table)
                  and then Decision_Consistent (Decision);

private
   type Slot_Entry is record
      Occupied        : Boolean               := False;
      Key             : Rate_Key              := Empty_Key;
      Key_Hash        : Interfaces.Unsigned_64 := 0;
      Window_Start    : Interfaces.Integer_64 := 0;
      Reset_At        : Interfaces.Integer_64 := 0;
      Used            : Natural               := 0;
      Last_Access_Seq : Interfaces.Unsigned_64 := 0;
   end record;

   Empty_Slot : constant Slot_Entry :=
     (Occupied        => False,
      Key             => (Data => [others => 0], Length => 0),
      Key_Hash        => 0,
      Window_Start    => 0,
      Reset_At        => 0,
      Used            => 0,
      Last_Access_Seq => 0);

   type Slot_Array is array (Entry_Index) of Slot_Entry;

   type Rate_Table is record
      Slots : Slot_Array             := [others => Empty_Slot];
      Count : Entry_Count            := 0;
      Seq   : Interfaces.Unsigned_64 := 0;
   end record;

   function Active_Count (Table : Rate_Table) return Entry_Count is
     (Table.Count);

   function Slot_Valid
     (S   : Slot_Entry;
      Seq : Interfaces.Unsigned_64) return Boolean
   is (if S.Occupied then
         Key_Valid (S.Key)
         and then S.Key_Hash = Hash_Key (S.Key)
         and then S.Window_Start >= 0
         and then S.Window_Start < S.Reset_At
         and then S.Reset_At - S.Window_Start <=
           Interfaces.Integer_64 (Max_Window_Seconds)
         and then S.Used <= Max_Limit_Quota
         and then S.Last_Access_Seq <= Seq
       else True)
     with Ghost;

   function Count_Occupied_Up_To
     (Slots    : Slot_Array;
      Last_Idx : Entry_Count) return Entry_Count
   is (if Last_Idx = 0 then
         0
       else
         Count_Occupied_Up_To (Slots, Last_Idx - 1)
         + (if Slots (Last_Idx).Occupied then 1 else 0))
     with Ghost,
          Subprogram_Variant => (Decreases => Last_Idx),
          Post => Count_Occupied_Up_To'Result <= Last_Idx;

   function No_Duplicate_Keys (Slots : Slot_Array) return Boolean is
     (for all I in Entry_Index =>
        (for all J in Entry_Index =>
           (if I < J
              and then Slots (I).Occupied
              and then Slots (J).Occupied
            then not Keys_Equal (Slots (I).Key, Slots (J).Key))))
     with Ghost;

   function Table_Invariant (Table : Rate_Table) return Boolean is
     ((for all I in Entry_Index => Slot_Valid (Table.Slots (I), Table.Seq))
      and then No_Duplicate_Keys (Table.Slots)
      and then Table.Count = Count_Occupied_Up_To (Table.Slots, Max_Entries));

end Rate_Limiter.Memory_Table;
