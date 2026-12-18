--  Implementation of PG_Pooler.Types constant-time Cancel_Key helpers.

with PG_Wire.Crypto; use PG_Wire.Crypto;

package body PG_Pooler.Types
  with SPARK_Mode => On
is

   function Cancel_Keys_Equal (A, B : Cancel_Key) return Boolean is
   begin
      if A.Backend_PID /= B.Backend_PID
        or else A.Key_Length /= B.Key_Length
      then
         return False;
      end if;

      declare
         Left  : Octet_Array (1 .. A.Key_Length) := [others => 0];
         Right : Octet_Array (1 .. B.Key_Length) := [others => 0];
      begin
         for I in 1 .. A.Key_Length loop
            Left (I)  := A.Key_Bytes (I);
            Right (I) := B.Key_Bytes (I);
            pragma Loop_Invariant
              (for all K in 1 .. I =>
                 Left (K) = A.Key_Bytes (K)
                 and then Right (K) = B.Key_Bytes (K));
         end loop;

         return Constant_Time_Equal (Left, Right);
      end;
   end Cancel_Keys_Equal;

   function Normalize_Cancel_Key (Key : Cancel_Key) return Cancel_Key is
      Result : Cancel_Key :=
        (Backend_PID => Key.Backend_PID,
         Key_Length  => Key.Key_Length,
         Key_Bytes   => [others => 0]);
   begin
      for I in 1 .. Key.Key_Length loop
         Result.Key_Bytes (I) := Key.Key_Bytes (I);
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Result.Key_Bytes (K) = Key.Key_Bytes (K));
         pragma Loop_Invariant
           (for all K in Key.Key_Length + 1 .. Max_Cancel_Key_Length =>
              Result.Key_Bytes (K) = 0);
      end loop;

      return Result;
   end Normalize_Cancel_Key;

end PG_Pooler.Types;
