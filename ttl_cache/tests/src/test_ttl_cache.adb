--  Unit test suite for the pure SPARK Gold ttl_cache crate.

with Ada.Command_Line;
with Ada.Text_IO;
with Interfaces;
with TTL_Cache.Types; use TTL_Cache.Types;
with Spark_TTL_Cache_Verify; use Spark_TTL_Cache_Verify;

procedure Test_TTL_Cache is
   use Ada.Text_IO;
   use Interfaces;

   Passed : Natural := 0;
   Failed : Natural := 0;

   procedure Check (Name : String; Cond : Boolean);
   function Key_Of (S : String) return Cache_Key;

   procedure Check (Name : String; Cond : Boolean) is
   begin
      if Cond then
         Passed := Passed + 1;
      else
         Failed := Failed + 1;
         Put_Line ("FAIL: " & Name);
      end if;
   end Check;

   function Key_Of (S : String) return Cache_Key is
      K  : Cache_Key;
      OK : Boolean;
   begin
      Make_Key_From_String (S, K, OK);
      Check ("Key_Of(" & S & ")", OK);
      return K;
   end Key_Of;

   C      : Small_Int_Cache.Cache_Table;
   P_Stat : Put_Status;
   G_Stat : Lookup_Status;
   Val    : Natural;
   Purged : Small_Int_Cache.Entry_Count;
   Rem_OK : Boolean;
   K_Bad  : Cache_Key;
   OK_Bad : Boolean;
begin
   --  1. Key validation & hashing
   Make_Key_From_String ("", K_Bad, OK_Bad);
   Check ("empty key rejected", not OK_Bad and then K_Bad.Length = 0);
   Check ("same key same hash", Hash_Key (Key_Of ("a")) =
            Hash_Key (Key_Of ("a")));

   --  2. Init, Put, Peek, Get, TTL boundary (Now < Expires vs Now >= Expires)
   Small_Int_Cache.Initialize (C);
   Check ("init count 0", Small_Int_Cache.Active_Count (C) = 0);

   Small_Int_Cache.Put (C, Key_Of ("alpha"), 42, 1_000, 10, P_Stat);
   Check ("put new", P_Stat = Put_Stored_New);
   Check ("count 1", Small_Int_Cache.Active_Count (C) = 1);

   Small_Int_Cache.Peek (C, Key_Of ("alpha"), 1_009, Val, G_Stat);
   Check ("peek before expiry hit", G_Stat = Lookup_Hit and then Val = 42);

   Small_Int_Cache.Peek (C, Key_Of ("alpha"), 1_010, Val, G_Stat);
   Check ("peek at exact expiry miss",
          G_Stat = Lookup_Miss_Expired and then Val = 0);
   Check ("peek does not mutate count", Small_Int_Cache.Active_Count (C) = 1);

   Small_Int_Cache.Get (C, Key_Of ("alpha"), 1_010, Val, G_Stat);
   Check ("get at expiry frees slot",
          G_Stat = Lookup_Miss_Expired
          and then Small_Int_Cache.Active_Count (C) = 0);

   --  3. Deterministic eviction: free -> expired -> LRU
   Small_Int_Cache.Put (C, Key_Of ("k1"), 1, 2_000, 100, P_Stat);
   Check ("k1 new", P_Stat = Put_Stored_New);
   Small_Int_Cache.Put (C, Key_Of ("k2"), 2, 2_000, 5, P_Stat);
   Check ("k2 new", P_Stat = Put_Stored_New);
   Small_Int_Cache.Put (C, Key_Of ("k3"), 3, 2_000, 100, P_Stat);
   Check ("k3 new", P_Stat = Put_Stored_New);
   Small_Int_Cache.Put (C, Key_Of ("k4"), 4, 2_000, 100, P_Stat);
   Check ("k4 new", P_Stat = Put_Stored_New);
   Check ("table full", Small_Int_Cache.Active_Count (C) = 4);

   --  Touch k1 so k3 becomes LRU among non-expired entries, while k2 expires
   --  at t = 2_005.
   Small_Int_Cache.Get (C, Key_Of ("k1"), 2_001, Val, G_Stat);
   Check ("touch k1 hit", G_Stat = Lookup_Hit and then Val = 1);

   --  At t = 2_006, k2 is expired -> must evict k2 (expired before LRU)
   Small_Int_Cache.Put (C, Key_Of ("k5"), 5, 2_006, 100, P_Stat);
   Check ("evict expired k2", P_Stat = Put_Evicted_Expired);
   Small_Int_Cache.Peek (C, Key_Of ("k2"), 2_006, Val, G_Stat);
   Check ("k2 gone", G_Stat = Lookup_Miss_Not_Found);
   Small_Int_Cache.Peek (C, Key_Of ("k5"), 2_006, Val, G_Stat);
   Check ("k5 present", G_Stat = Lookup_Hit and then Val = 5);

   --  Now all 4 (k1, k5, k3, k4) are live; k3 has oldest Last_Access_Seq
   Small_Int_Cache.Put (C, Key_Of ("k6"), 6, 2_007, 100, P_Stat);
   Check ("evict LRU k3", P_Stat = Put_Evicted_LRU);
   Small_Int_Cache.Peek (C, Key_Of ("k3"), 2_007, Val, G_Stat);
   Check ("k3 evicted", G_Stat = Lookup_Miss_Not_Found);
   Small_Int_Cache.Peek (C, Key_Of ("k1"), 2_007, Val, G_Stat);
   Check ("k1 retained because touched",
          G_Stat = Lookup_Hit and then Val = 1);

   --  4. Update in place & Delete & Purge_Expired
   Small_Int_Cache.Put (C, Key_Of ("k1"), 111, 2_008, 10, P_Stat);
   Check ("update k1", P_Stat = Put_Updated_Existing);
   Small_Int_Cache.Get (C, Key_Of ("k1"), 2_008, Val, G_Stat);
   Check ("updated value 111", G_Stat = Lookup_Hit and then Val = 111);

   Small_Int_Cache.Delete (C, Key_Of ("k4"), Rem_OK);
   Check ("delete k4", Rem_OK and then Small_Int_Cache.Active_Count (C) = 3);
   Small_Int_Cache.Delete (C, Key_Of ("k4"), Rem_OK);
   Check ("delete missing false", not Rem_OK);

   Small_Int_Cache.Purge_Expired (C, 2_020, Purged);
   Check ("purge k1 only", Purged = 1
          and then Small_Int_Cache.Active_Count (C) = 2);

   --  5. Invalid inputs rejected cleanly
   Small_Int_Cache.Put (C, Key_Of ("k7"), 7, 2_020, 0, P_Stat);
   Check ("ttl 0 rejected", P_Stat = Put_Invalid_Input);
   Small_Int_Cache.Put (C, Key_Of ("k7"), 7, -1, 10, P_Stat);
   Check ("negative timestamp rejected", P_Stat = Put_Invalid_Input);

   Put_Line ("ttl_cache tests: " & Passed'Image & " passed," &
               Failed'Image & " failed.");
   if Failed > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_TTL_Cache;
