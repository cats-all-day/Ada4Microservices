package body DNS_Resolver.Types with
  SPARK_Mode => On
is

   function Saturating_Add
     (Base     : Timestamp_Ms;
      Delta_Ms : Unsigned_32) return Timestamp_Ms
   is
      D : constant Unsigned_64 := Unsigned_64 (Delta_Ms);
   begin
      if D <= Timestamp_Ms'Last - Base then
         return Base + D;
      else
         return Timestamp_Ms'Last;
      end if;
   end Saturating_Add;

   procedure Lemma_Valid_Hostname_Equal (A, B : String) is
      Eff_Len : constant Natural := Effective_Hostname_Length (A);
      B_Last  : constant Natural := B'First + (Eff_Len - 1);
   begin
      pragma Assert (Effective_Hostname_Length (B) = Eff_Len);
      pragma Assert (B (B'First) /= '.');
      pragma Assert (B (B_Last) /= '.');

      for I in B'First .. B_Last loop
         pragma Loop_Invariant
           (for all K in B'First .. I - 1 =>
              B (K) = '.' or else Is_Valid_Label_Char (B (K)));
         pragma Loop_Invariant
           (for all K in B'First .. I - 1 =>
              (if K < B_Last and then B (K) = '.' then B (K + 1) /= '.'));
         pragma Loop_Invariant
           (for all K in B'First .. I - 1 =>
              (if B_Last - K >= Max_Label_Length
               then (for some J in K .. K + Max_Label_Length => B (J) = '.')));

         if B_Last - I >= Max_Label_Length then
            declare
               Rel       : constant Natural := I - B'First;
               A_Idx     : constant Natural := A'First + Rel;
               Found_Dot : Boolean := False;
            begin
               pragma Assert
                 (for some J in A_Idx .. A_Idx + Max_Label_Length =>
                    A (J) = '.');
               for J in A_Idx .. A_Idx + Max_Label_Length loop
                  pragma Loop_Invariant (not Found_Dot);
                  pragma Loop_Invariant
                    (for all M in A_Idx .. J - 1 => A (M) /= '.');
                  if A (J) = '.' then
                     Found_Dot := True;
                     pragma Assert (B (I + (J - A_Idx)) = '.');
                     pragma Assert
                       (for some K in I .. I + Max_Label_Length =>
                          B (K) = '.');
                     exit;
                  end if;
                  pragma Assert (for all M in A_Idx .. J => A (M) /= '.');
               end loop;
               pragma Assert (Found_Dot);
               pragma Assert
                 (for some J in I .. I + Max_Label_Length => B (J) = '.');
            end;
         end if;
      end loop;
   end Lemma_Valid_Hostname_Equal;

   function Wire_Name_Length (Name : String) return Positive is
      Eff_Len : constant Natural := Effective_Hostname_Length (Name);
   begin
      --  Each non-trailing label contributes (1 + label_len) octets, plus
      --  1 trailing zero octet. Replacing each '.' with the next label's
      --  length octet yields Eff_Len + 2 total wire octets.
      return Eff_Len + 2;
   end Wire_Name_Length;

end DNS_Resolver.Types;
