--  Core key, timestamp, TTL, hashing, and status types for TTL_Cache.

with Interfaces;

package TTL_Cache.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;

   subtype Octet is Interfaces.Unsigned_8;
   type Octet_Array is array (Positive range <>) of Octet;

   Max_Key_Length : constant Positive := 256;
   subtype Key_Length is Natural range 0 .. Max_Key_Length;
   subtype Key_Index is Positive range 1 .. Max_Key_Length;
   subtype Key_Buffer is Octet_Array (Key_Index);

   --  Upper bounds chosen to prevent signed 64-bit overflow when computing
   --  Expires_At := Now_Seconds + TTL_Seconds.
   Max_Timestamp_Seconds : constant Interfaces.Integer_64 := 4_102_444_800;
   Max_TTL_Seconds       : constant Positive              := 31_536_000;

   subtype Valid_Timestamp is
     Interfaces.Integer_64 range 0 .. Max_Timestamp_Seconds;
   subtype Valid_TTL is Positive range 1 .. Max_TTL_Seconds;

   type Cache_Key is record
      Data   : Key_Buffer := [others => 0];
      Length : Key_Length := 0;
   end record;

   Empty_Key : constant Cache_Key :=
     (Data => [others => 0], Length => 0);

   function Key_Valid (K : Cache_Key) return Boolean is
     (K.Length in 1 .. Max_Key_Length);

   function Keys_Equal (A, B : Cache_Key) return Boolean is
     (A.Length = B.Length
      and then (for all I in 1 .. A.Length => A.Data (I) = B.Data (I)));

   FNV_Offset_Basis : constant Interfaces.Unsigned_64 :=
     16#CBF2_9CE4_8422_2325#;
   FNV_Prime        : constant Interfaces.Unsigned_64 :=
     16#0000_0100_0000_01B3#;

   function Hash_Prefix
     (K   : Cache_Key;
      Len : Key_Length) return Interfaces.Unsigned_64
   is (if Len = 0 then
         FNV_Offset_Basis
       else
         (Hash_Prefix (K, Len - 1) xor Interfaces.Unsigned_64 (K.Data (Len)))
         * FNV_Prime)
     with Ghost,
          Subprogram_Variant => (Decreases => Len);

   --  Pure FNV-1a 64-bit hash over K.Data (1 .. K.Length).
   function Hash_Key (K : Cache_Key) return Interfaces.Unsigned_64
     with Post => Hash_Key'Result = Hash_Prefix (K, K.Length);

   procedure Lemma_Hash_Congruence (A, B : Cache_Key)
     with Ghost,
          Pre  => Keys_Equal (A, B),
          Post => Hash_Key (A) = Hash_Key (B);

   procedure Make_Key_From_String
     (Text : String;
      Key  : out Cache_Key;
      OK   : out Boolean)
     with Post => (if OK then
                     Key_Valid (Key) and then Key.Length = Text'Length
                   else
                     Key.Length = 0);

   procedure Make_Key_From_Octets
     (Bytes : Octet_Array;
      Key   : out Cache_Key;
      OK    : out Boolean)
     with Post => (if OK then
                     Key_Valid (Key) and then Key.Length = Bytes'Length
                   else
                     Key.Length = 0);

   type Lookup_Status is
     (Lookup_Hit,
      Lookup_Miss_Not_Found,
      Lookup_Miss_Expired,
      Lookup_Invalid_Input);

   type Put_Status is
     (Put_Stored_New,
      Put_Updated_Existing,
      Put_Evicted_Expired,
      Put_Evicted_LRU,
      Put_Invalid_Input);

end TTL_Cache.Types;
