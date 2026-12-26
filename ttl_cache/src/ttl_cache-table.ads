--  Pure SPARK Gold generic statically bounded TTL cache table with
--  caller-supplied timestamps and deterministic eviction:
--    1. Update existing key in place
--    2. Lowest-index free slot
--    3. Lowest-index expired slot (Expires_At <= Now_Seconds)
--    4. Least-recently-used slot (ties broken by lowest index)

with Interfaces;
with TTL_Cache.Types; use TTL_Cache.Types;

generic
   type Value_Type is private;
   Empty_Value : Value_Type;
   Max_Entries : Positive;
package TTL_Cache.Table
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   subtype Entry_Index is Positive range 1 .. Max_Entries;
   subtype Entry_Count is Natural range 0 .. Max_Entries;

   type Cache_Table is private;

   function Capacity return Positive is (Max_Entries);

   function Active_Count (Cache : Cache_Table) return Entry_Count;

   function Table_Invariant (Cache : Cache_Table) return Boolean
     with Ghost;

   procedure Initialize (Cache : out Cache_Table)
     with Post => Table_Invariant (Cache)
                  and then Active_Count (Cache) = 0;

   procedure Clear (Cache : in out Cache_Table)
     with Pre  => Table_Invariant (Cache),
          Post => Table_Invariant (Cache)
                  and then Active_Count (Cache) = 0;

   --  Read-only lookup that does not update LRU recency or evict expired
   --  slots.
   procedure Peek
     (Cache       : Cache_Table;
      Key         : Cache_Key;
      Now_Seconds : Interfaces.Integer_64;
      Value       : out Value_Type;
      Status      : out Lookup_Status)
     with Pre => Table_Invariant (Cache);

   --  Mutating lookup: on hit, updates LRU recency; on expired match, frees
   --  the expired slot immediately.
   procedure Get
     (Cache       : in out Cache_Table;
      Key         : Cache_Key;
      Now_Seconds : Interfaces.Integer_64;
      Value       : out Value_Type;
      Status      : out Lookup_Status)
     with Pre  => Table_Invariant (Cache),
          Post => Table_Invariant (Cache);

   --  Inserts or updates a key with caller-supplied timestamp and TTL.
   procedure Put
     (Cache       : in out Cache_Table;
      Key         : Cache_Key;
      Value       : Value_Type;
      Now_Seconds : Interfaces.Integer_64;
      TTL_Seconds : Interfaces.Integer_64;
      Status      : out Put_Status)
     with Pre  => Table_Invariant (Cache),
          Post => Table_Invariant (Cache);

   --  Explicitly removes a key if present.
   procedure Delete
     (Cache   : in out Cache_Table;
      Key     : Cache_Key;
      Removed : out Boolean)
     with Pre  => Table_Invariant (Cache),
          Post => Table_Invariant (Cache)
                  and then (if Removed then
                              Active_Count (Cache) =
                                Active_Count (Cache'Old) - 1
                            else
                              Active_Count (Cache) =
                                Active_Count (Cache'Old));

   --  Frees every occupied slot whose Expires_At <= Now_Seconds.
   procedure Purge_Expired
     (Cache       : in out Cache_Table;
      Now_Seconds : Interfaces.Integer_64;
      Purged      : out Entry_Count)
     with Pre  => Table_Invariant (Cache)
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds,
          Post => Table_Invariant (Cache)
                  and then Active_Count (Cache) <= Active_Count (Cache'Old)
                  and then Long_Long_Integer (Active_Count (Cache'Old)) =
                             Long_Long_Integer (Active_Count (Cache))
                             + Long_Long_Integer (Purged);

private
   type Slot_Entry is record
      Occupied        : Boolean                := False;
      Key             : Cache_Key              := Empty_Key;
      Key_Hash        : Interfaces.Unsigned_64 := 0;
      Value           : Value_Type             := Empty_Value;
      Expires_At      : Interfaces.Integer_64  := 0;
      Last_Access_Seq : Interfaces.Unsigned_64 := 0;
   end record;

   Empty_Slot : constant Slot_Entry :=
     (Occupied        => False,
      Key             => Empty_Key,
      Key_Hash        => 0,
      Value           => Empty_Value,
      Expires_At      => 0,
      Last_Access_Seq => 0);

   type Slot_Array is array (Entry_Index) of Slot_Entry;

   type Cache_Table is record
      Slots : Slot_Array             := [others => Empty_Slot];
      Count : Entry_Count            := 0;
      Seq   : Interfaces.Unsigned_64 := 0;
   end record;

   function Active_Count (Cache : Cache_Table) return Entry_Count is
     (Cache.Count);

   function Slot_Valid
     (S   : Slot_Entry;
      Seq : Interfaces.Unsigned_64) return Boolean
   is (if S.Occupied then
         Key_Valid (S.Key)
         and then S.Key_Hash = Hash_Key (S.Key)
         and then S.Expires_At >= 1
         and then S.Expires_At <=
           Max_Timestamp_Seconds + Interfaces.Integer_64 (Max_TTL_Seconds)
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

   function Table_Invariant (Cache : Cache_Table) return Boolean is
     ((for all I in Entry_Index => Slot_Valid (Cache.Slots (I), Cache.Seq))
      and then No_Duplicate_Keys (Cache.Slots)
      and then Cache.Count = Count_Occupied_Up_To (Cache.Slots, Max_Entries));

end TTL_Cache.Table;
