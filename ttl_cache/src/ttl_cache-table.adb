--  Implementation of TTL_Cache.Table.

package body TTL_Cache.Table
  with SPARK_Mode => On
is
   procedure Lemma_Count_Unchanged
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
     with Ghost,
          Pre  => (for all K in Entry_Index =>
                     (if K /= Idx then
                        New_Slots (K).Occupied = Old_Slots (K).Occupied))
                  and then New_Slots (Idx).Occupied = Old_Slots (Idx).Occupied,
          Post => Count_Occupied_Up_To (New_Slots, Last_Idx) =
                    Count_Occupied_Up_To (Old_Slots, Last_Idx),
          Subprogram_Variant => (Decreases => Last_Idx);

   procedure Lemma_Count_Increment
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
     with Ghost,
          Pre  => (for all K in Entry_Index =>
                     (if K /= Idx then
                        New_Slots (K).Occupied = Old_Slots (K).Occupied))
                  and then not Old_Slots (Idx).Occupied
                  and then New_Slots (Idx).Occupied,
          Post => (if Idx <= Last_Idx then
                     Count_Occupied_Up_To (New_Slots, Last_Idx) =
                       Count_Occupied_Up_To (Old_Slots, Last_Idx) + 1
                   else
                     Count_Occupied_Up_To (New_Slots, Last_Idx) =
                       Count_Occupied_Up_To (Old_Slots, Last_Idx)),
          Subprogram_Variant => (Decreases => Last_Idx);

   procedure Lemma_Count_Decrement
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
     with Ghost,
          Pre  => (for all K in Entry_Index =>
                     (if K /= Idx then
                        New_Slots (K).Occupied = Old_Slots (K).Occupied))
                  and then Old_Slots (Idx).Occupied
                  and then not New_Slots (Idx).Occupied,
          Post => (if Idx <= Last_Idx then
                     Count_Occupied_Up_To (Old_Slots, Last_Idx) =
                       Count_Occupied_Up_To (New_Slots, Last_Idx) + 1
                   else
                     Count_Occupied_Up_To (New_Slots, Last_Idx) =
                       Count_Occupied_Up_To (Old_Slots, Last_Idx)),
          Subprogram_Variant => (Decreases => Last_Idx);

   procedure Lemma_Count_All_Unchanged
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Last_Idx  : Entry_Count)
     with Ghost,
          Pre  => (for all K in 1 .. Last_Idx =>
                     New_Slots (K).Occupied = Old_Slots (K).Occupied),
          Post => Count_Occupied_Up_To (New_Slots, Last_Idx) =
                    Count_Occupied_Up_To (Old_Slots, Last_Idx),
          Subprogram_Variant => (Decreases => Last_Idx);

   procedure Lemma_Count_All_Empty
     (Slots    : Slot_Array;
      Last_Idx : Entry_Count)
     with Ghost,
          Pre  => (for all K in 1 .. Last_Idx => not Slots (K).Occupied),
          Post => Count_Occupied_Up_To (Slots, Last_Idx) = 0,
          Subprogram_Variant => (Decreases => Last_Idx);

   procedure Lemma_No_Duplicate_Replace
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index)
     with Ghost,
          Pre  => No_Duplicate_Keys (Old_Slots)
                  and then (for all K in Entry_Index =>
                              (if K /= Idx then
                                 New_Slots (K).Occupied =
                                   Old_Slots (K).Occupied
                                 and then New_Slots (K).Key =
                                   Old_Slots (K).Key))
                  and then (for all K in Entry_Index =>
                              (if K /= Idx and then Old_Slots (K).Occupied
                               then not Keys_Equal
                                      (Old_Slots (K).Key,
                                       New_Slots (Idx).Key))),
          Post => No_Duplicate_Keys (New_Slots);

   procedure Rebase_Sequences (Cache : in out Cache_Table)
     with Pre  => Table_Invariant (Cache),
          Post => Table_Invariant (Cache)
                  and then Cache.Seq = 0
                  and then Cache.Count = Cache.Count'Old
                  and then (for all I in Entry_Index =>
                              Cache.Slots (I).Occupied =
                                Cache.Slots'Old (I).Occupied
                              and then Cache.Slots (I).Key =
                                Cache.Slots'Old (I).Key
                              and then Cache.Slots (I).Key_Hash =
                                Cache.Slots'Old (I).Key_Hash
                              and then Cache.Slots (I).Value =
                                Cache.Slots'Old (I).Value
                              and then Cache.Slots (I).Expires_At =
                                Cache.Slots'Old (I).Expires_At
                              and then Cache.Slots (I).Last_Access_Seq = 0);

   procedure Find_Match
     (Cache     : Cache_Table;
      Key       : Cache_Key;
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : out Boolean;
      Match_Idx : out Entry_Index)
     with Pre  => Table_Invariant (Cache)
                  and then Key_Valid (Key)
                  and then Key_Hash = Hash_Key (Key),
          Post => (if Matched then
                     Cache.Slots (Match_Idx).Occupied
                     and then Keys_Equal (Cache.Slots (Match_Idx).Key, Key)
                   else
                     (for all I in Entry_Index =>
                        (if Cache.Slots (I).Occupied then
                           not Keys_Equal (Cache.Slots (I).Key, Key))));

   procedure Scan_Table
     (Cache       : Cache_Table;
      Key         : Cache_Key;
      Key_Hash    : Interfaces.Unsigned_64;
      Now_Seconds : Interfaces.Integer_64;
      Matched     : out Boolean;
      Match_Idx   : out Entry_Index;
      Has_Free    : out Boolean;
      Free_Idx    : out Entry_Index;
      Has_Expired : out Boolean;
      Expired_Idx : out Entry_Index;
      LRU_Idx     : out Entry_Index)
     with Pre  => Table_Invariant (Cache)
                  and then Key_Valid (Key)
                  and then Key_Hash = Hash_Key (Key)
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds,
          Post => (if Matched then
                     Cache.Slots (Match_Idx).Occupied
                     and then Keys_Equal (Cache.Slots (Match_Idx).Key, Key)
                   else
                     (for all I in Entry_Index =>
                        (if Cache.Slots (I).Occupied then
                           not Keys_Equal (Cache.Slots (I).Key, Key))))
                  and then (if Has_Free then
                              not Cache.Slots (Free_Idx).Occupied
                            else
                              (for all I in Entry_Index =>
                                 Cache.Slots (I).Occupied))
                  and then (if Has_Expired then
                              Cache.Slots (Expired_Idx).Occupied
                              and then Cache.Slots (Expired_Idx).Expires_At <=
                                         Now_Seconds);

   procedure Lemma_Count_Unchanged
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
   is
   begin
      if Last_Idx > 0 then
         Lemma_Count_Unchanged (Old_Slots, New_Slots, Idx, Last_Idx - 1);
      end if;
   end Lemma_Count_Unchanged;

   procedure Lemma_Count_Increment
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
   is
   begin
      if Last_Idx > 0 then
         Lemma_Count_Increment (Old_Slots, New_Slots, Idx, Last_Idx - 1);
      end if;
   end Lemma_Count_Increment;

   procedure Lemma_Count_Decrement
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index;
      Last_Idx  : Entry_Count)
   is
   begin
      if Last_Idx > 0 then
         Lemma_Count_Decrement (Old_Slots, New_Slots, Idx, Last_Idx - 1);
      end if;
   end Lemma_Count_Decrement;

   procedure Lemma_Count_All_Unchanged
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Last_Idx  : Entry_Count)
   is
   begin
      if Last_Idx > 0 then
         Lemma_Count_All_Unchanged (Old_Slots, New_Slots, Last_Idx - 1);
      end if;
   end Lemma_Count_All_Unchanged;

   procedure Lemma_Count_All_Empty
     (Slots    : Slot_Array;
      Last_Idx : Entry_Count)
   is
   begin
      if Last_Idx > 0 then
         Lemma_Count_All_Empty (Slots, Last_Idx - 1);
      end if;
   end Lemma_Count_All_Empty;

   procedure Lemma_No_Duplicate_Replace
     (Old_Slots : Slot_Array;
      New_Slots : Slot_Array;
      Idx       : Entry_Index)
   is
   begin
      pragma Assert
        (for all I in Entry_Index =>
           (for all J in Entry_Index =>
              (if I < J
                 and then New_Slots (I).Occupied
                 and then New_Slots (J).Occupied
               then
                 (if I = Idx then
                    not Keys_Equal (Old_Slots (J).Key, New_Slots (Idx).Key)
                    and then not Keys_Equal
                                   (New_Slots (I).Key, New_Slots (J).Key)
                  elsif J = Idx then
                    not Keys_Equal (Old_Slots (I).Key, New_Slots (Idx).Key)
                    and then not Keys_Equal
                                   (New_Slots (I).Key, New_Slots (J).Key)
                  else
                    not Keys_Equal (Old_Slots (I).Key, Old_Slots (J).Key)))));
   end Lemma_No_Duplicate_Replace;

   procedure Rebase_Sequences (Cache : in out Cache_Table) is
      Old_Slots : constant Slot_Array := Cache.Slots with Ghost;
   begin
      for I in Entry_Index loop
         pragma Loop_Invariant
           (for all K in Entry_Index =>
              Cache.Slots (K).Occupied = Old_Slots (K).Occupied
              and then Cache.Slots (K).Key = Old_Slots (K).Key
              and then Cache.Slots (K).Key_Hash = Old_Slots (K).Key_Hash
              and then Cache.Slots (K).Value = Old_Slots (K).Value
              and then Cache.Slots (K).Expires_At = Old_Slots (K).Expires_At
              and then (if K < I then
                          Cache.Slots (K).Last_Access_Seq = 0
                        else
                          Cache.Slots (K).Last_Access_Seq =
                            Old_Slots (K).Last_Access_Seq));
         Cache.Slots (I).Last_Access_Seq := 0;
      end loop;
      Cache.Seq := 0;
      Lemma_Count_All_Unchanged (Old_Slots, Cache.Slots, Max_Entries);
   end Rebase_Sequences;

   procedure Find_Match
     (Cache     : Cache_Table;
      Key       : Cache_Key;
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : out Boolean;
      Match_Idx : out Entry_Index)
   is
   begin
      Matched   := False;
      Match_Idx := Entry_Index'First;

      for I in Entry_Index loop
         pragma Loop_Invariant (not Matched);
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              (if Cache.Slots (K).Occupied then
                 not Keys_Equal (Cache.Slots (K).Key, Key)));

         if Cache.Slots (I).Occupied then
            if Cache.Slots (I).Key_Hash = Key_Hash
              and then Keys_Equal (Cache.Slots (I).Key, Key)
            then
               Matched   := True;
               Match_Idx := I;
               return;
            end if;

            if Keys_Equal (Cache.Slots (I).Key, Key) then
               Lemma_Hash_Congruence (Cache.Slots (I).Key, Key);
            end if;
         end if;
      end loop;
   end Find_Match;

   procedure Scan_Table
     (Cache       : Cache_Table;
      Key         : Cache_Key;
      Key_Hash    : Interfaces.Unsigned_64;
      Now_Seconds : Interfaces.Integer_64;
      Matched     : out Boolean;
      Match_Idx   : out Entry_Index;
      Has_Free    : out Boolean;
      Free_Idx    : out Entry_Index;
      Has_Expired : out Boolean;
      Expired_Idx : out Entry_Index;
      LRU_Idx     : out Entry_Index)
   is
      Best_LRU_Seq : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Has_LRU      : Boolean                := False;
   begin
      Matched     := False;
      Match_Idx   := Entry_Index'First;
      Has_Free    := False;
      Free_Idx    := Entry_Index'First;
      Has_Expired := False;
      Expired_Idx := Entry_Index'First;
      LRU_Idx     := Entry_Index'First;

      for I in Entry_Index loop
         pragma Loop_Invariant
           (if Matched then
              Cache.Slots (Match_Idx).Occupied
              and then Keys_Equal (Cache.Slots (Match_Idx).Key, Key)
            else
              (for all K in 1 .. I - 1 =>
                 (if Cache.Slots (K).Occupied then
                    not Keys_Equal (Cache.Slots (K).Key, Key))));
         pragma Loop_Invariant
           (if Has_Free then
              not Cache.Slots (Free_Idx).Occupied
            else
              (for all K in 1 .. I - 1 => Cache.Slots (K).Occupied));
         pragma Loop_Invariant
           (if Has_Expired then
              Cache.Slots (Expired_Idx).Occupied
              and then Cache.Slots (Expired_Idx).Expires_At <= Now_Seconds);

         if not Cache.Slots (I).Occupied then
            if not Has_Free then
               Has_Free := True;
               Free_Idx := I;
            end if;
         else
            if not Matched then
               if Cache.Slots (I).Key_Hash = Key_Hash
                 and then Keys_Equal (Cache.Slots (I).Key, Key)
               then
                  Matched   := True;
                  Match_Idx := I;
               elsif Keys_Equal (Cache.Slots (I).Key, Key) then
                  Lemma_Hash_Congruence (Cache.Slots (I).Key, Key);
               end if;
            end if;

            if not Has_Expired
              and then Cache.Slots (I).Expires_At <= Now_Seconds
            then
               Has_Expired := True;
               Expired_Idx := I;
            end if;

            if not Has_LRU
              or else Cache.Slots (I).Last_Access_Seq < Best_LRU_Seq
            then
               Has_LRU      := True;
               Best_LRU_Seq := Cache.Slots (I).Last_Access_Seq;
               LRU_Idx      := I;
            end if;
         end if;
      end loop;
   end Scan_Table;

   procedure Initialize (Cache : out Cache_Table) is
   begin
      Cache :=
        (Slots => [others => Empty_Slot],
         Count => 0,
         Seq   => 0);
      Lemma_Count_All_Empty (Cache.Slots, Max_Entries);
   end Initialize;

   procedure Clear (Cache : in out Cache_Table) is
   begin
      Initialize (Cache);
   end Clear;

   procedure Peek
     (Cache       : Cache_Table;
      Key         : Cache_Key;
      Now_Seconds : Interfaces.Integer_64;
      Value       : out Value_Type;
      Status      : out Lookup_Status)
   is
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : Boolean;
      Match_Idx : Entry_Index;
   begin
      Value := Empty_Value;
      if not Key_Valid (Key)
        or else Now_Seconds < 0
        or else Now_Seconds > Max_Timestamp_Seconds
      then
         Status := Lookup_Invalid_Input;
         return;
      end if;

      Key_Hash := Hash_Key (Key);
      Find_Match (Cache, Key, Key_Hash, Matched, Match_Idx);

      if not Matched then
         Status := Lookup_Miss_Not_Found;
      elsif Cache.Slots (Match_Idx).Expires_At <= Now_Seconds then
         Status := Lookup_Miss_Expired;
      else
         Value  := Cache.Slots (Match_Idx).Value;
         Status := Lookup_Hit;
      end if;
   end Peek;

   procedure Get
     (Cache       : in out Cache_Table;
      Key         : Cache_Key;
      Now_Seconds : Interfaces.Integer_64;
      Value       : out Value_Type;
      Status      : out Lookup_Status)
   is
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : Boolean;
      Match_Idx : Entry_Index;
      Old_Slots : Slot_Array with Ghost;
   begin
      Value := Empty_Value;
      if not Key_Valid (Key)
        or else Now_Seconds < 0
        or else Now_Seconds > Max_Timestamp_Seconds
      then
         Status := Lookup_Invalid_Input;
         return;
      end if;

      Key_Hash := Hash_Key (Key);
      Find_Match (Cache, Key, Key_Hash, Matched, Match_Idx);

      if not Matched then
         Status := Lookup_Miss_Not_Found;
         return;
      end if;

      if Cache.Slots (Match_Idx).Expires_At <= Now_Seconds then
         Old_Slots               := Cache.Slots;
         Cache.Slots (Match_Idx) := Empty_Slot;
         Lemma_Count_Decrement
           (Old_Slots, Cache.Slots, Match_Idx, Max_Entries);
         Cache.Count             := Cache.Count - 1;
         Status                  := Lookup_Miss_Expired;
         return;
      end if;

      if Cache.Seq = Interfaces.Unsigned_64'Last then
         Rebase_Sequences (Cache);
      end if;
      Cache.Seq := Cache.Seq + 1;

      Old_Slots                               := Cache.Slots;
      Cache.Slots (Match_Idx).Last_Access_Seq := Cache.Seq;
      Lemma_Count_Unchanged
        (Old_Slots, Cache.Slots, Match_Idx, Max_Entries);
      Value  := Cache.Slots (Match_Idx).Value;
      Status := Lookup_Hit;
   end Get;

   procedure Put
     (Cache       : in out Cache_Table;
      Key         : Cache_Key;
      Value       : Value_Type;
      Now_Seconds : Interfaces.Integer_64;
      TTL_Seconds : Interfaces.Integer_64;
      Status      : out Put_Status)
   is
      Key_Hash    : Interfaces.Unsigned_64;
      Matched     : Boolean;
      Match_Idx   : Entry_Index;
      Has_Free    : Boolean;
      Free_Idx    : Entry_Index;
      Has_Expired : Boolean;
      Expired_Idx : Entry_Index;
      LRU_Idx     : Entry_Index;
      Target_Idx  : Entry_Index;
      Expires_At  : Interfaces.Integer_64;
      Old_Slots   : Slot_Array with Ghost;
   begin
      if not Key_Valid (Key)
        or else Now_Seconds < 0
        or else Now_Seconds > Max_Timestamp_Seconds
        or else TTL_Seconds < 1
        or else TTL_Seconds > Interfaces.Integer_64 (Max_TTL_Seconds)
      then
         Status := Put_Invalid_Input;
         return;
      end if;

      if Cache.Seq = Interfaces.Unsigned_64'Last then
         Rebase_Sequences (Cache);
      end if;
      Cache.Seq := Cache.Seq + 1;

      Key_Hash   := Hash_Key (Key);
      Expires_At := Now_Seconds + TTL_Seconds;

      Scan_Table
        (Cache       => Cache,
         Key         => Key,
         Key_Hash    => Key_Hash,
         Now_Seconds => Now_Seconds,
         Matched     => Matched,
         Match_Idx   => Match_Idx,
         Has_Free    => Has_Free,
         Free_Idx    => Free_Idx,
         Has_Expired => Has_Expired,
         Expired_Idx => Expired_Idx,
         LRU_Idx     => LRU_Idx);

      Old_Slots := Cache.Slots;

      if Matched then
         Target_Idx               := Match_Idx;
         Cache.Slots (Target_Idx) :=
           (Occupied        => True,
            Key             => Key,
            Key_Hash        => Key_Hash,
            Value           => Value,
            Expires_At      => Expires_At,
            Last_Access_Seq => Cache.Seq);
         Lemma_Count_Unchanged
           (Old_Slots, Cache.Slots, Target_Idx, Max_Entries);
         Status := Put_Updated_Existing;
         return;
      end if;

      if Has_Free then
         Target_Idx               := Free_Idx;
         Cache.Slots (Target_Idx) :=
           (Occupied        => True,
            Key             => Key,
            Key_Hash        => Key_Hash,
            Value           => Value,
            Expires_At      => Expires_At,
            Last_Access_Seq => Cache.Seq);
         Lemma_Count_Increment
           (Old_Slots, Cache.Slots, Target_Idx, Max_Entries);
         Lemma_No_Duplicate_Replace (Old_Slots, Cache.Slots, Target_Idx);
         Cache.Count := Cache.Count + 1;
         Status      := Put_Stored_New;
      elsif Has_Expired then
         Target_Idx               := Expired_Idx;
         Cache.Slots (Target_Idx) :=
           (Occupied        => True,
            Key             => Key,
            Key_Hash        => Key_Hash,
            Value           => Value,
            Expires_At      => Expires_At,
            Last_Access_Seq => Cache.Seq);
         Lemma_Count_Unchanged
           (Old_Slots, Cache.Slots, Target_Idx, Max_Entries);
         Lemma_No_Duplicate_Replace (Old_Slots, Cache.Slots, Target_Idx);
         Status := Put_Evicted_Expired;
      else
         Target_Idx               := LRU_Idx;
         Cache.Slots (Target_Idx) :=
           (Occupied        => True,
            Key             => Key,
            Key_Hash        => Key_Hash,
            Value           => Value,
            Expires_At      => Expires_At,
            Last_Access_Seq => Cache.Seq);
         Lemma_Count_Unchanged
           (Old_Slots, Cache.Slots, Target_Idx, Max_Entries);
         Lemma_No_Duplicate_Replace (Old_Slots, Cache.Slots, Target_Idx);
         Status := Put_Evicted_LRU;
      end if;
   end Put;

   procedure Delete
     (Cache   : in out Cache_Table;
      Key     : Cache_Key;
      Removed : out Boolean)
   is
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : Boolean;
      Match_Idx : Entry_Index;
      Old_Slots : Slot_Array with Ghost;
   begin
      Removed := False;
      if not Key_Valid (Key) then
         return;
      end if;

      Key_Hash := Hash_Key (Key);
      Find_Match (Cache, Key, Key_Hash, Matched, Match_Idx);

      if Matched then
         Old_Slots               := Cache.Slots;
         Cache.Slots (Match_Idx) := Empty_Slot;
         Lemma_Count_Decrement
           (Old_Slots, Cache.Slots, Match_Idx, Max_Entries);
         Cache.Count             := Cache.Count - 1;
         Removed                 := True;
      end if;
   end Delete;

   procedure Purge_Expired
     (Cache       : in out Cache_Table;
      Now_Seconds : Interfaces.Integer_64;
      Purged      : out Entry_Count)
   is
      Old_Slots     : Slot_Array with Ghost;
      Initial_Count : constant Entry_Count := Cache.Count with Ghost;
   begin
      Purged := 0;

      for I in Entry_Index loop
         pragma Loop_Invariant (Table_Invariant (Cache));
         pragma Loop_Invariant (Cache.Count <= Initial_Count);
         pragma Loop_Invariant
           (Long_Long_Integer (Initial_Count) =
              Long_Long_Integer (Cache.Count) + Long_Long_Integer (Purged));

         if Cache.Slots (I).Occupied
           and then Cache.Slots (I).Expires_At <= Now_Seconds
         then
            Old_Slots       := Cache.Slots;
            Cache.Slots (I) := Empty_Slot;
            Lemma_Count_Decrement (Old_Slots, Cache.Slots, I, Max_Entries);
            Cache.Count     := Cache.Count - 1;
            Purged          := Purged + 1;
         end if;
      end loop;
   end Purge_Expired;

end TTL_Cache.Table;
