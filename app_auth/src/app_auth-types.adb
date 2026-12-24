--  Implementation of App_Auth.Types bounded constructors and Grant_Set.

package body App_Auth.Types
  with SPARK_Mode => On
is
   function Make_Subject (S : String) return Bounded_Subject is
      Result : Bounded_Subject := Empty_Subject;
   begin
      Result.Length := S'Length;
      for I in 1 .. S'Length loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Result.Data (K) =
                Octet (Character'Pos (S (S'First + (K - 1)))));
         Result.Data (I) := Octet (Character'Pos (S (S'First + (I - 1))));
      end loop;
      return Result;
   end Make_Subject;

   function Make_Grant (S : String) return Bounded_Grant is
      Result : Bounded_Grant := Empty_Grant;
   begin
      Result.Length := S'Length;
      for I in 1 .. S'Length loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Result.Data (K) =
                Octet (Character'Pos (S (S'First + (K - 1)))));
         Result.Data (I) := Octet (Character'Pos (S (S'First + (I - 1))));
      end loop;
      return Result;
   end Make_Grant;

   procedure Add_Grant
     (Set    : in out Grant_Set;
      Grant  : Bounded_Grant;
      Status : out Auth_Status)
   is
   begin
      if not Is_Valid_Grant (Grant) then
         Status := Auth_Invalid_Grant;
         return;
      end if;

      for I in 1 .. Set.Count loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              not Grants_Equal (Set.Items (K), Grant));
         if Grants_Equal (Set.Items (I), Grant) then
            Status := Auth_OK;
            return;
         end if;
      end loop;

      if Set.Count = Max_Grants then
         Status := Auth_Grant_Overflow;
         return;
      end if;

      Set.Count := Set.Count + 1;
      Set.Items (Set.Count) := Grant;
      Status := Auth_OK;
   end Add_Grant;

   function Singleton_Grant_Set (Grant : Bounded_Grant) return Grant_Set is
      Result : Grant_Set := Empty_Grant_Set;
   begin
      Result.Count     := 1;
      Result.Items (1) := Grant;
      return Result;
   end Singleton_Grant_Set;

end App_Auth.Types;
