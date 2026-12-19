--  Implementation of Rate_Limiter.Memory_Table.

package body Rate_Limiter.Memory_Table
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

   procedure Rebase_Sequences (Table : in out Rate_Table)
     with Pre  => Table_Invariant (Table),
          Post => Table_Invariant (Table)
                  and then Table.Seq = 0
                  and then Table.Count = Table.Count'Old
                  and then (for all I in Entry_Index =>
                              Table.Slots (I).Occupied =
                                Table.Slots'Old (I).Occupied
                              and then Table.Slots (I).Key =
                                Table.Slots'Old (I).Key
                              and then Table.Slots (I).Last_Access_Seq = 0);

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

   procedure Find_Match
     (Table     : Rate_Table;
      Key       : Rate_Key;
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : out Boolean;
      Match_Idx : out Entry_Index)
     with Pre  => Table_Invariant (Table)
                  and then Key_Valid (Key)
                  and then Key_Hash = Hash_Key (Key),
          Post => (if Matched then
                     Table.Slots (Match_Idx).Occupied
                     and then Keys_Equal (Table.Slots (Match_Idx).Key, Key));

   procedure Scan_Table
     (Table         : Rate_Table;
      Key           : Rate_Key;
      Key_Hash      : Interfaces.Unsigned_64;
      Now_Seconds   : Interfaces.Integer_64;
      Matched       : out Boolean;
      Match_Idx     : out Entry_Index;
      Has_Free      : out Boolean;
      Free_Idx      : out Entry_Index;
      Has_Expired   : out Boolean;
      Expired_Idx   : out Entry_Index;
      LRU_Idx       : out Entry_Index)
     with Pre  => Table_Invariant (Table)
                  and then Key_Valid (Key)
                  and then Key_Hash = Hash_Key (Key)
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds,
          Post =>
            (if Matched then
               Table.Slots (Match_Idx).Occupied
               and then Keys_Equal (Table.Slots (Match_Idx).Key, Key)
             else
               (for all I in Entry_Index =>
                  (if Table.Slots (I).Occupied then
                     not Keys_Equal (Table.Slots (I).Key, Key))))
            and then
              (if Has_Free then not Table.Slots (Free_Idx).Occupied)
            and then
              (if Has_Expired then
                 Table.Slots (Expired_Idx).Occupied
                 and then Now_Seconds >= Table.Slots (Expired_Idx).Reset_At)
            and then
              (if not Matched and then not Has_Free then
                 (for all I in Entry_Index => Table.Slots (I).Occupied)
                 and then Table.Slots (LRU_Idx).Occupied);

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

   procedure Initialize (Table : out Rate_Table) is
   begin
      Table.Slots := [others => Empty_Slot];
      Table.Count := 0;
      Table.Seq   := 0;
      Lemma_Count_All_Empty (Table.Slots, Max_Entries);
   end Initialize;

   procedure Reset (Table : in out Rate_Table) is
   begin
      Table.Slots := [others => Empty_Slot];
      Table.Count := 0;
      Table.Seq   := 0;
      Lemma_Count_All_Empty (Table.Slots, Max_Entries);
   end Reset;

   procedure Rebase_Sequences (Table : in out Rate_Table) is
      Old_Slots : constant Slot_Array := Table.Slots with Ghost;
   begin
      Table.Seq := 0;
      for I in Entry_Index loop
         Table.Slots (I).Last_Access_Seq := 0;
         pragma Loop_Invariant (Table.Seq = 0);
         pragma Loop_Invariant
           (for all K in Entry_Index =>
              Table.Slots (K).Occupied = Old_Slots (K).Occupied
              and then Table.Slots (K).Key = Old_Slots (K).Key
              and then Table.Slots (K).Key_Hash = Old_Slots (K).Key_Hash
              and then Table.Slots (K).Window_Start =
                Old_Slots (K).Window_Start
              and then Table.Slots (K).Reset_At = Old_Slots (K).Reset_At
              and then Table.Slots (K).Used = Old_Slots (K).Used);
         pragma Loop_Invariant
           (for all K in 1 .. I => Table.Slots (K).Last_Access_Seq = 0);
      end loop;
      Lemma_Count_All_Unchanged (Old_Slots, Table.Slots, Max_Entries);
   end Rebase_Sequences;

   procedure Purge_Expired
     (Table       : in out Rate_Table;
      Now_Seconds : Interfaces.Integer_64;
      Purged      : out Entry_Count)
   is
      Old_Count : constant Entry_Count := Table.Count;
      Prev      : Slot_Array with Ghost;
   begin
      Purged := 0;
      for I in Entry_Index loop
         pragma Loop_Invariant (Table_Invariant (Table));
         pragma Loop_Invariant (Table.Count <= Old_Count);
         pragma Loop_Invariant (Purged = Old_Count - Table.Count);
         if Table.Slots (I).Occupied
           and then Now_Seconds >= Table.Slots (I).Reset_At
         then
            Prev := Table.Slots;
            Table.Slots (I) := Empty_Slot;
            Lemma_Count_Decrement (Prev, Table.Slots, I, Max_Entries);
            Table.Count := Table.Count - 1;
            Purged := Purged + 1;
         end if;
      end loop;
   end Purge_Expired;

   procedure Find_Match
     (Table     : Rate_Table;
      Key       : Rate_Key;
      Key_Hash  : Interfaces.Unsigned_64;
      Matched   : out Boolean;
      Match_Idx : out Entry_Index)
   is
   begin
      Matched   := False;
      Match_Idx := 1;
      for I in Entry_Index loop
         if Table.Slots (I).Occupied
           and then Table.Slots (I).Key_Hash = Key_Hash
           and then Keys_Equal (Table.Slots (I).Key, Key)
         then
            Matched   := True;
            Match_Idx := I;
            return;
         end if;
      end loop;
   end Find_Match;

   procedure Scan_Table
     (Table         : Rate_Table;
      Key           : Rate_Key;
      Key_Hash      : Interfaces.Unsigned_64;
      Now_Seconds   : Interfaces.Integer_64;
      Matched       : out Boolean;
      Match_Idx     : out Entry_Index;
      Has_Free      : out Boolean;
      Free_Idx      : out Entry_Index;
      Has_Expired   : out Boolean;
      Expired_Idx   : out Entry_Index;
      LRU_Idx       : out Entry_Index)
   is
      Has_LRU : Boolean := False;
      Min_Seq : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   begin
      Matched     := False;
      Match_Idx   := 1;
      Has_Free    := False;
      Free_Idx    := 1;
      Has_Expired := False;
      Expired_Idx := 1;
      LRU_Idx     := 1;

      for I in Entry_Index loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              (if Table.Slots (K).Occupied then
                 not Keys_Equal (Table.Slots (K).Key, Key)));
         pragma Loop_Invariant
           (if Has_Free then not Table.Slots (Free_Idx).Occupied
            else (for all K in 1 .. I - 1 => Table.Slots (K).Occupied));
         pragma Loop_Invariant
           (if Has_Expired then
              Table.Slots (Expired_Idx).Occupied
              and then Now_Seconds >= Table.Slots (Expired_Idx).Reset_At);
         pragma Loop_Invariant
           (if not Has_Free and then I > 1 then Has_LRU);
         pragma Loop_Invariant
           (if Has_LRU then Table.Slots (LRU_Idx).Occupied);

         if not Table.Slots (I).Occupied then
            if not Has_Free then
               Has_Free := True;
               Free_Idx := I;
            end if;
         else
            if Table.Slots (I).Key_Hash = Key_Hash
              and then Keys_Equal (Table.Slots (I).Key, Key)
            then
               Matched   := True;
               Match_Idx := I;
               return;
            end if;
            if Keys_Equal (Table.Slots (I).Key, Key) then
               Lemma_Hash_Congruent (Table.Slots (I).Key, Key);
               pragma Assert (False);
            end if;

            if not Has_Expired
              and then Now_Seconds >= Table.Slots (I).Reset_At
            then
               Has_Expired := True;
               Expired_Idx := I;
            end if;

            if not Has_LRU
              or else Table.Slots (I).Last_Access_Seq < Min_Seq
            then
               Has_LRU := True;
               LRU_Idx := I;
               Min_Seq := Table.Slots (I).Last_Access_Seq;
            end if;
         end if;
      end loop;
   end Scan_Table;

   procedure Inspect
     (Table    : Rate_Table;
      Request  : Check_Request;
      Decision : out Rate_Decision)
   is
      V_Stat      : Decision_Status;
      H           : Interfaces.Unsigned_64;
      Matched     : Boolean;
      Match_Idx   : Entry_Index;
      Win_Start   : Interfaces.Integer_64;
      Reset_At    : Interfaces.Integer_64;
      Cur_Used    : Natural;
      New_Used    : Natural;
   begin
      Validate_Request (Request, V_Stat);
      if V_Stat /= Status_OK then
         Decision := Error_Decision (V_Stat);
         return;
      end if;

      H := Hash_Key (Request.Key);
      Find_Match (Table, Request.Key, H, Matched, Match_Idx);

      if Matched
        and then Request.Now_Seconds < Table.Slots (Match_Idx).Reset_At
      then
         Reset_At := Table.Slots (Match_Idx).Reset_At;
         Cur_Used := Table.Slots (Match_Idx).Used;
      else
         Compute_Window_Bounds
           (Request.Now_Seconds, Request.Rule.Window_Seconds,
            Win_Start, Reset_At);
         pragma Assert (Win_Start <= Request.Now_Seconds);
         Cur_Used := 0;
      end if;

      Evaluate_Quota
        (Current_Used => Cur_Used,
         Rule         => Request.Rule,
         Cost         => Request.Cost,
         Now_Seconds  => Request.Now_Seconds,
         Reset_At     => Reset_At,
         Evicted      => False,
         New_Used     => New_Used,
         Decision     => Decision);
      pragma Assert (New_Used <= Max_Limit_Quota);
   end Inspect;

   procedure Check_And_Record
     (Table    : in out Rate_Table;
      Request  : Check_Request;
      Decision : out Rate_Decision)
   is
      V_Stat      : Decision_Status;
      H           : Interfaces.Unsigned_64;
      Next_Seq    : Interfaces.Unsigned_64;
      Old_Seq     : Interfaces.Unsigned_64 with Ghost;
      Matched     : Boolean;
      Match_Idx   : Entry_Index;
      Has_Free    : Boolean;
      Free_Idx    : Entry_Index;
      Has_Expired : Boolean;
      Expired_Idx : Entry_Index;
      LRU_Idx     : Entry_Index;
      Victim      : Entry_Index;
      Evicted     : Boolean;
      Was_Free    : Boolean;
      Win_Start   : Interfaces.Integer_64;
      Reset_At    : Interfaces.Integer_64;
      Cur_Used    : Natural;
      New_Used    : Natural;
      Prev        : Slot_Array with Ghost;
   begin
      Validate_Request (Request, V_Stat);
      if V_Stat /= Status_OK then
         Decision := Error_Decision (V_Stat);
         return;
      end if;

      if Table.Seq = Interfaces.Unsigned_64'Last then
         Rebase_Sequences (Table);
      end if;
      Old_Seq  := Table.Seq;
      Next_Seq := Table.Seq + 1;

      H := Hash_Key (Request.Key);
      Scan_Table
        (Table, Request.Key, H, Request.Now_Seconds,
         Matched, Match_Idx, Has_Free, Free_Idx,
         Has_Expired, Expired_Idx, LRU_Idx);

      Prev := Table.Slots;

      if Matched then
         if Request.Now_Seconds < Table.Slots (Match_Idx).Reset_At then
            Win_Start := Table.Slots (Match_Idx).Window_Start;
            Reset_At  := Table.Slots (Match_Idx).Reset_At;
            Cur_Used  := Table.Slots (Match_Idx).Used;
         else
            Compute_Window_Bounds
              (Request.Now_Seconds, Request.Rule.Window_Seconds,
               Win_Start, Reset_At);
            Cur_Used := 0;
         end if;

         Evaluate_Quota
           (Current_Used => Cur_Used,
            Rule         => Request.Rule,
            Cost         => Request.Cost,
            Now_Seconds  => Request.Now_Seconds,
            Reset_At     => Reset_At,
            Evicted      => False,
            New_Used     => New_Used,
            Decision     => Decision);

         Table.Seq := Next_Seq;
         Table.Slots (Match_Idx).Window_Start    := Win_Start;
         Table.Slots (Match_Idx).Reset_At        := Reset_At;
         Table.Slots (Match_Idx).Used            := New_Used;
         Table.Slots (Match_Idx).Last_Access_Seq := Next_Seq;
         Lemma_Count_Unchanged (Prev, Table.Slots, Match_Idx, Max_Entries);
         pragma Assert (Slot_Valid (Table.Slots (Match_Idx), Table.Seq));
         pragma Assert
           (for all I in Entry_Index =>
              (if I /= Match_Idx and then Table.Slots (I).Occupied then
                 Slot_Valid (Prev (I), Old_Seq)
                 and then Table.Slots (I).Last_Access_Seq <= Table.Seq
                 and then Slot_Valid (Table.Slots (I), Table.Seq)));
         pragma Assert (No_Duplicate_Keys (Table.Slots));
      else
         if Has_Free then
            Victim   := Free_Idx;
            Evicted  := False;
            Was_Free := True;
         elsif Has_Expired then
            Victim   := Expired_Idx;
            Evicted  := False;
            Was_Free := False;
         else
            Victim   := LRU_Idx;
            Evicted  := True;
            Was_Free := False;
         end if;

         Compute_Window_Bounds
           (Request.Now_Seconds, Request.Rule.Window_Seconds,
            Win_Start, Reset_At);
         Evaluate_Quota
           (Current_Used => 0,
            Rule         => Request.Rule,
            Cost         => Request.Cost,
            Now_Seconds  => Request.Now_Seconds,
            Reset_At     => Reset_At,
            Evicted      => Evicted,
            New_Used     => New_Used,
            Decision     => Decision);

         Table.Seq := Next_Seq;
         Table.Slots (Victim) :=
           (Occupied        => True,
            Key             => Request.Key,
            Key_Hash        => H,
            Window_Start    => Win_Start,
            Reset_At        => Reset_At,
            Used            => New_Used,
            Last_Access_Seq => Next_Seq);

         if Was_Free then
            Lemma_Count_Increment (Prev, Table.Slots, Victim, Max_Entries);
            Table.Count := Table.Count + 1;
         else
            Lemma_Count_Unchanged (Prev, Table.Slots, Victim, Max_Entries);
         end if;
         Lemma_No_Duplicate_Replace (Prev, Table.Slots, Victim);
         pragma Assert (Slot_Valid (Table.Slots (Victim), Table.Seq));
         pragma Assert
           (for all I in Entry_Index =>
              (if I /= Victim and then Table.Slots (I).Occupied then
                 Slot_Valid (Prev (I), Old_Seq)
                 and then Table.Slots (I).Last_Access_Seq <= Table.Seq
                 and then Slot_Valid (Table.Slots (I), Table.Seq)));
      end if;
   end Check_And_Record;

end Rate_Limiter.Memory_Table;
