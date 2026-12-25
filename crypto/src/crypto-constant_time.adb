--  Implementation of Crypto.Constant_Time.

package body Crypto.Constant_Time
  with SPARK_Mode => On
is

   function Constant_Time_Equal
     (A : Octet_Array;
      B : Octet_Array) return Boolean
   is
      Diff : Octet := 0;
   begin
      if A'Length /= B'Length then
         return False;
      end if;

      if A'Length = 0 then
         return True;
      end if;

      for I in 0 .. A'Length - 1 loop
         pragma Loop_Invariant
           ((Diff = 0) =
              (for all K in 0 .. I - 1 =>
                 A (A'First + K) = B (B'First + K)));
         Diff := Diff or (A (A'First + I) xor B (B'First + I));
      end loop;

      return Diff = 0;
   end Constant_Time_Equal;

end Crypto.Constant_Time;
