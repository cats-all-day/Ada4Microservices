--  Implementation of TTL_Cache.Types.

package body TTL_Cache.Types
  with SPARK_Mode => On
is
   function Hash_Key (K : Cache_Key) return Interfaces.Unsigned_64 is
      H : Interfaces.Unsigned_64 := FNV_Offset_Basis;
   begin
      for I in 1 .. K.Length loop
         pragma Loop_Invariant (H = Hash_Prefix (K, I - 1));
         H := (H xor Interfaces.Unsigned_64 (K.Data (I))) * FNV_Prime;
      end loop;
      return H;
   end Hash_Key;

   procedure Lemma_Hash_Congruence (A, B : Cache_Key) is
   begin
      for I in 1 .. A.Length loop
         pragma Loop_Invariant
           (Hash_Prefix (A, I - 1) = Hash_Prefix (B, I - 1));
         pragma Assert (A.Data (I) = B.Data (I));
         pragma Assert (Hash_Prefix (A, I) = Hash_Prefix (B, I));
      end loop;
   end Lemma_Hash_Congruence;

   procedure Make_Key_From_String
     (Text : String;
      Key  : out Cache_Key;
      OK   : out Boolean)
   is
   begin
      Key := Empty_Key;
      if Text'Length = 0 or else Text'Length > Max_Key_Length then
         OK := False;
         return;
      end if;

      for I in 0 .. Text'Length - 1 loop
         pragma Loop_Invariant (Key.Length = 0);
         Key.Data (1 + I) :=
           Octet (Character'Pos (Text (Text'First + I)));
      end loop;
      Key.Length := Text'Length;
      OK := True;
   end Make_Key_From_String;

   procedure Make_Key_From_Octets
     (Bytes : Octet_Array;
      Key   : out Cache_Key;
      OK    : out Boolean)
   is
   begin
      Key := Empty_Key;
      if Bytes'Length = 0 or else Bytes'Length > Max_Key_Length then
         OK := False;
         return;
      end if;

      for I in 0 .. Bytes'Length - 1 loop
         pragma Loop_Invariant (Key.Length = 0);
         Key.Data (1 + I) := Bytes (Bytes'First + I);
      end loop;
      Key.Length := Bytes'Length;
      OK := True;
   end Make_Key_From_Octets;

end TTL_Cache.Types;
