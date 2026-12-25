--  Implementation of App_Session_Management.Types.

package body App_Session_Management.Types
  with SPARK_Mode => On
is

   procedure Checked_Add_Seconds
     (Base      : Timestamp_Seconds;
      Delta_Sec : Duration_Seconds;
      Result    : out Timestamp_Seconds;
      Status    : out Session_Status)
   is
   begin
      if Delta_Sec > Timestamp_Seconds'Last - Base then
         Result := 0;
         Status := Status_Timestamp_Overflow;
      else
         Result := Base + Delta_Sec;
         Status := Status_OK;
      end if;
   end Checked_Add_Seconds;

   function Make_Token (S : String) return Bounded_Token is
      Res : Bounded_Token := Empty_Token;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Token;

   function Make_Subject (S : String) return Bounded_Subject is
      Res : Bounded_Subject := Empty_Subject;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Subject;

   function Make_Metadata (S : String) return Bounded_Metadata is
      Res : Bounded_Metadata := Empty_Metadata;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Metadata;

   function Make_Cookie_Name (S : String) return Bounded_Cookie_Name is
      Res : Bounded_Cookie_Name := Empty_Cookie_Name;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Cookie_Name;

   function Make_Cookie_Path (S : String) return Bounded_Cookie_Path is
      Res : Bounded_Cookie_Path := Empty_Cookie_Path;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Cookie_Path;

   function Make_Cookie_Domain (S : String) return Bounded_Cookie_Domain is
      Res : Bounded_Cookie_Domain := Empty_Cookie_Domain;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           Crypto.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                Crypto.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Cookie_Domain;

   procedure Copy_Crypto_To_HTTP2
     (Src : Crypto.Types.Octet_Array;
      Dst : out HTTP2.Types.Octet_Array;
      Len : Natural)
   is
   begin
      Dst := [others => 0];
      for I in 0 .. Len - 1 loop
         Dst (Dst'First + I) := Src (Src'First + I);
         pragma Loop_Invariant
           (for all K in 0 .. I =>
              Dst (Dst'First + K) = Src (Src'First + K));
      end loop;
   end Copy_Crypto_To_HTTP2;

   procedure Copy_HTTP2_To_Crypto
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Crypto.Types.Octet_Array;
      Len : Natural)
   is
   begin
      Dst := [others => 0];
      for I in 0 .. Len - 1 loop
         Dst (Dst'First + I) := Src (Src'First + I);
         pragma Loop_Invariant
           (for all K in 0 .. I =>
              Dst (Dst'First + K) = Src (Src'First + K));
      end loop;
   end Copy_HTTP2_To_Crypto;

end App_Session_Management.Types;
