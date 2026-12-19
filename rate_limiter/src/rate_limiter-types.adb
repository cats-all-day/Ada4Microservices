--  Implementation of Rate_Limiter.Types.

package body Rate_Limiter.Types
  with SPARK_Mode => On
is
   procedure Lemma_Hash_Prefix_Congruent
     (Left  : Rate_Key;
      Right : Rate_Key;
      Len   : Key_Length_Type)
     with Ghost,
          Pre  => Len <= Left.Length
                  and then Len <= Right.Length
                  and then (for all I in 1 .. Len =>
                              Left.Data (I) = Right.Data (I)),
          Post => Hash_Prefix (Left, Len) = Hash_Prefix (Right, Len),
          Subprogram_Variant => (Decreases => Len);

   function Make_Key (S : String) return Rate_Key is
      Res : Rate_Key := Empty_Key;
   begin
      for I in 0 .. S'Length - 1 loop
         Res.Data (1 + I) := Octet (Character'Pos (S (S'First + I)));
      end loop;
      Res.Length := S'Length;
      return Res;
   end Make_Key;

   function Make_Key_Octets (Data : Octet_Array) return Rate_Key is
      Res : Rate_Key := Empty_Key;
   begin
      for I in 0 .. Data'Length - 1 loop
         Res.Data (1 + I) := Data (Data'First + I);
      end loop;
      Res.Length := Data'Length;
      return Res;
   end Make_Key_Octets;

   procedure Make_Composite_Key
     (Scope   : String;
      Subject : String;
      Key     : out Rate_Key;
      OK      : out Boolean)
   is
      S_Len : constant Natural := Scope'Length;
      B_Len : constant Natural := Subject'Length;
   begin
      Key := Empty_Key;
      OK  := False;

      if S_Len = 0 or else B_Len = 0 then
         return;
      end if;
      if S_Len > Max_Key_Length - 1 then
         return;
      end if;
      if B_Len > Max_Key_Length - 1 - S_Len then
         return;
      end if;

      for I in 0 .. S_Len - 1 loop
         Key.Data (1 + I) := Octet (Character'Pos (Scope (Scope'First + I)));
      end loop;
      Key.Data (1 + S_Len) := Octet (Character'Pos (':'));
      for I in 0 .. B_Len - 1 loop
         Key.Data (2 + S_Len + I) :=
           Octet (Character'Pos (Subject (Subject'First + I)));
      end loop;
      Key.Length := S_Len + 1 + B_Len;
      OK         := True;
   end Make_Composite_Key;

   procedure Lemma_Hash_Prefix_Congruent
     (Left  : Rate_Key;
      Right : Rate_Key;
      Len   : Key_Length_Type)
   is
   begin
      if Len > 0 then
         Lemma_Hash_Prefix_Congruent (Left, Right, Len - 1);
      end if;
   end Lemma_Hash_Prefix_Congruent;

   function Hash_Key (K : Rate_Key) return Interfaces.Unsigned_64 is
      H : Interfaces.Unsigned_64 := FNV_Offset_Basis;
   begin
      for I in 1 .. K.Length loop
         H := H xor Interfaces.Unsigned_64 (K.Data (I));
         H := H * FNV_Prime;
         pragma Loop_Invariant (H = Hash_Prefix (K, I));
      end loop;
      return H;
   end Hash_Key;

   procedure Lemma_Hash_Congruent (Left, Right : Rate_Key) is
   begin
      Lemma_Hash_Prefix_Congruent (Left, Right, Left.Length);
   end Lemma_Hash_Congruent;

   procedure Validate_Request
     (Req    : Check_Request;
      Status : out Decision_Status)
   is
   begin
      if not Key_Valid (Req.Key) then
         Status := Status_Invalid_Key;
      elsif not Policy_Valid (Req.Rule) then
         Status := Status_Invalid_Policy;
      elsif Req.Cost = 0 then
         Status := Status_Invalid_Cost;
      elsif Req.Cost > Max_Cost then
         Status := Status_Overflow;
      elsif Req.Now_Seconds < 0 then
         Status := Status_Invalid_Timestamp;
      elsif Req.Now_Seconds > Max_Timestamp_Seconds then
         Status := Status_Overflow;
      else
         Status := Status_OK;
      end if;
   end Validate_Request;

   procedure Compute_Window_Bounds
     (Now_Seconds    : Interfaces.Integer_64;
      Window_Seconds : Positive;
      Window_Start   : out Interfaces.Integer_64;
      Reset_At       : out Interfaces.Integer_64)
   is
      W : constant Interfaces.Integer_64 :=
        Interfaces.Integer_64 (Window_Seconds);
      Q : constant Interfaces.Integer_64 := Now_Seconds / W;
   begin
      Window_Start := Q * W;
      Reset_At     := Window_Start + W;
   end Compute_Window_Bounds;

   procedure Evaluate_Quota
     (Current_Used : Natural;
      Rule         : Rate_Policy;
      Cost         : Positive;
      Now_Seconds  : Interfaces.Integer_64;
      Reset_At     : Interfaces.Integer_64;
      Evicted      : Boolean;
      New_Used     : out Natural;
      Decision     : out Rate_Decision)
   is
      Sum        : constant Long_Long_Integer :=
        Long_Long_Integer (Current_Used) + Long_Long_Integer (Cost);
      Limit_LL   : constant Long_Long_Integer :=
        Long_Long_Integer (Rule.Limit);
      Diff       : constant Interfaces.Integer_64 := Reset_At - Now_Seconds;
      Retry_Diff : constant Interfaces.Integer_64 :=
        Interfaces.Integer_64'Min
          (Interfaces.Integer_64 (Rule.Window_Seconds), Diff);
   begin
      if Sum <= Limit_LL then
         New_Used := Natural (Sum);
         Decision :=
           (Outcome             => Outcome_Allowed,
            Status              => Status_OK,
            Limit               => Rule.Limit,
            Used                => New_Used,
            Remaining           => Rule.Limit - New_Used,
            Reset_At_Seconds    => Reset_At,
            Retry_After_Seconds => 0,
            Evicted_Existing    => Evicted);
      else
         New_Used := Current_Used;
         Decision :=
           (Outcome             => Outcome_Throttled,
            Status              => Status_Throttled,
            Limit               => Rule.Limit,
            Used                => Current_Used,
            Remaining           =>
              (if Current_Used >= Rule.Limit then 0
               else Rule.Limit - Current_Used),
            Reset_At_Seconds    => Reset_At,
            Retry_After_Seconds => Natural (Retry_Diff),
            Evicted_Existing    => Evicted);
      end if;
   end Evaluate_Quota;

end Rate_Limiter.Types;
