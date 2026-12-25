--  Constant-time comparison over equal-length byte sequences.

with Interfaces;
with Crypto.Types; use Crypto.Types;

package Crypto.Constant_Time
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   function Constant_Time_Equal
     (A : Octet_Array;
      B : Octet_Array) return Boolean
     with Post =>
       Constant_Time_Equal'Result =
         (A'Length = B'Length
          and then
            (for all I in 0 .. A'Length - 1 =>
               A (A'First + I) = B (B'First + I)));

end Crypto.Constant_Time;
