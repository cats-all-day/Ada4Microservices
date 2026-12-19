--  Pure SPARK Gold types, opaque keys, policies, requests, flat decisions,
--  and shared fixed-window math helpers for Rate_Limiter backends.

with Interfaces;

package Rate_Limiter.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;

   Max_Key_Length        : constant := 256;
   Max_Limit_Quota       : constant := 1_000_000_000;
   Max_Window_Seconds    : constant := 31_536_000;
   Max_Cost              : constant := 1_000_000_000;
   Max_Timestamp_Seconds : constant Interfaces.Integer_64 :=
     Interfaces.Integer_64'Last / 2;

   subtype Octet is Interfaces.Unsigned_8;
   type Octet_Array is array (Positive range <>) of Octet;

   subtype Key_Length_Type is Natural range 0 .. Max_Key_Length;
   subtype Key_Index_Type is Positive range 1 .. Max_Key_Length;

   type Rate_Key is record
      Data   : Octet_Array (Key_Index_Type) := [others => 0];
      Length : Key_Length_Type              := 0;
   end record;

   Empty_Key : constant Rate_Key :=
     (Data => [others => 0], Length => 0);

   function Key_Valid (K : Rate_Key) return Boolean is
     (K.Length > 0);

   function Keys_Equal (Left, Right : Rate_Key) return Boolean is
     (Left.Length = Right.Length
      and then
        (for all I in 1 .. Left.Length =>
           Left.Data (I) = Right.Data (I)));

   function Make_Key (S : String) return Rate_Key
     with Pre  => S'Length <= Max_Key_Length,
          Post => Make_Key'Result.Length = S'Length;

   function Make_Key_Octets (Data : Octet_Array) return Rate_Key
     with Pre  => Data'Length <= Max_Key_Length,
          Post => Make_Key_Octets'Result.Length = Data'Length;

   procedure Make_Composite_Key
     (Scope   : String;
      Subject : String;
      Key     : out Rate_Key;
      OK      : out Boolean)
     with Post =>
       (if OK then
          Key_Valid (Key)
          and then Scope'Length > 0
          and then Subject'Length > 0
          and then Scope'Length <= Max_Key_Length - 1
          and then Subject'Length <= Max_Key_Length - 1 - Scope'Length
          and then Key.Length = Scope'Length + 1 + Subject'Length
        else
          Key.Length = 0);

   FNV_Offset_Basis : constant Interfaces.Unsigned_64 :=
     16#CBF2_9CE4_8422_2325#;
   FNV_Prime        : constant Interfaces.Unsigned_64 :=
     16#0000_0100_0000_01B3#;

   function Hash_Prefix
     (K   : Rate_Key;
      Len : Key_Length_Type) return Interfaces.Unsigned_64
   is (if Len = 0 then
         FNV_Offset_Basis
       else
         (Hash_Prefix (K, Len - 1) xor Interfaces.Unsigned_64 (K.Data (Len)))
         * FNV_Prime)
     with Ghost,
          Subprogram_Variant => (Decreases => Len);

   --  Pure FNV-1a 64-bit hash over K.Data (1 .. K.Length).
   function Hash_Key (K : Rate_Key) return Interfaces.Unsigned_64
     with Post => Hash_Key'Result = Hash_Prefix (K, K.Length);

   procedure Lemma_Hash_Congruent (Left, Right : Rate_Key)
     with Ghost,
          Pre  => Keys_Equal (Left, Right),
          Post => Hash_Key (Left) = Hash_Key (Right);

   type Rate_Policy is record
      Limit          : Natural := 0;
      Window_Seconds : Natural := 0;
   end record;

   function Policy_Valid (P : Rate_Policy) return Boolean is
     (P.Limit in 1 .. Max_Limit_Quota
      and then P.Window_Seconds in 1 .. Max_Window_Seconds);

   function Make_Policy
     (Limit          : Positive;
      Window_Seconds : Positive) return Rate_Policy
   is ((Limit => Limit, Window_Seconds => Window_Seconds))
     with Pre  => Limit <= Max_Limit_Quota
                  and then Window_Seconds <= Max_Window_Seconds,
          Post => Policy_Valid (Make_Policy'Result);

   type Check_Request is record
      Key         : Rate_Key              := Empty_Key;
      Rule        : Rate_Policy           := (Limit => 0, Window_Seconds => 0);
      Now_Seconds : Interfaces.Integer_64 := 0;
      Cost        : Natural               := 1;
   end record;

   function Make_Request
     (Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Cost        : Natural := 1) return Check_Request
   is ((Key         => Key,
        Rule        => Rule,
        Now_Seconds => Now_Seconds,
        Cost        => Cost));

   type Decision_Outcome is
     (Outcome_Allowed,
      Outcome_Throttled,
      Outcome_Error);

   type Decision_Status is
     (Status_OK,
      Status_Throttled,
      Status_Invalid_Key,
      Status_Invalid_Policy,
      Status_Invalid_Cost,
      Status_Invalid_Timestamp,
      Status_Overflow,
      Status_Backend_Error);

   type Rate_Decision is record
      Outcome             : Decision_Outcome      := Outcome_Error;
      Status              : Decision_Status       := Status_Backend_Error;
      Limit               : Natural               := 0;
      Used                : Natural               := 0;
      Remaining           : Natural               := 0;
      Reset_At_Seconds    : Interfaces.Integer_64 := 0;
      Retry_After_Seconds : Natural               := 0;
      Evicted_Existing    : Boolean               := False;
   end record;

   function Is_Allowed (D : Rate_Decision) return Boolean is
     (D.Outcome = Outcome_Allowed);

   function Is_Throttled (D : Rate_Decision) return Boolean is
     (D.Outcome = Outcome_Throttled);

   function Is_Error (D : Rate_Decision) return Boolean is
     (D.Outcome = Outcome_Error);

   function Decision_Consistent (D : Rate_Decision) return Boolean is
     (case D.Outcome is
        when Outcome_Allowed =>
           D.Status = Status_OK
           and then D.Limit in 1 .. Max_Limit_Quota
           and then D.Used <= D.Limit
           and then D.Remaining = D.Limit - D.Used
           and then D.Retry_After_Seconds = 0
           and then D.Reset_At_Seconds > 0,
        when Outcome_Throttled =>
           D.Status = Status_Throttled
           and then D.Limit in 1 .. Max_Limit_Quota
           and then D.Remaining =
             (if D.Used >= D.Limit then 0 else D.Limit - D.Used)
           and then D.Retry_After_Seconds in 1 .. Max_Window_Seconds
           and then D.Reset_At_Seconds > 0,
        when Outcome_Error =>
           D.Status not in Status_OK | Status_Throttled
           and then D.Remaining = 0
           and then D.Retry_After_Seconds = 0);

   function Error_Decision (Status : Decision_Status) return Rate_Decision
   is ((Outcome             => Outcome_Error,
        Status              => Status,
        Limit               => 0,
        Used                => 0,
        Remaining           => 0,
        Reset_At_Seconds    => 0,
        Retry_After_Seconds => 0,
        Evicted_Existing    => False))
     with Pre  => Status not in Status_OK | Status_Throttled,
          Post => Decision_Consistent (Error_Decision'Result)
                  and then Is_Error (Error_Decision'Result)
                  and then Error_Decision'Result.Status = Status;

   procedure Validate_Request
     (Req    : Check_Request;
      Status : out Decision_Status)
     with Contract_Cases =>
       (not Key_Valid (Req.Key) =>
          Status = Status_Invalid_Key,
        Key_Valid (Req.Key) and then not Policy_Valid (Req.Rule) =>
          Status = Status_Invalid_Policy,
        Key_Valid (Req.Key)
          and then Policy_Valid (Req.Rule)
          and then Req.Cost = 0 =>
          Status = Status_Invalid_Cost,
        Key_Valid (Req.Key)
          and then Policy_Valid (Req.Rule)
          and then Req.Cost > Max_Cost =>
          Status = Status_Overflow,
        Key_Valid (Req.Key)
          and then Policy_Valid (Req.Rule)
          and then (Req.Cost in 1 .. Max_Cost)
          and then Req.Now_Seconds < 0 =>
          Status = Status_Invalid_Timestamp,
        Key_Valid (Req.Key)
          and then Policy_Valid (Req.Rule)
          and then (Req.Cost in 1 .. Max_Cost)
          and then Req.Now_Seconds > Max_Timestamp_Seconds =>
          Status = Status_Overflow,
        others =>
          Status = Status_OK);

   procedure Compute_Window_Bounds
     (Now_Seconds    : Interfaces.Integer_64;
      Window_Seconds : Positive;
      Window_Start   : out Interfaces.Integer_64;
      Reset_At       : out Interfaces.Integer_64)
     with Pre  => Now_Seconds in 0 .. Max_Timestamp_Seconds
                  and then Window_Seconds <= Max_Window_Seconds,
          Post => Window_Start >= 0
                  and then Window_Start <= Now_Seconds
                  and then Reset_At =
                    Window_Start + Interfaces.Integer_64 (Window_Seconds)
                  and then Now_Seconds < Reset_At
                  and then Reset_At - Now_Seconds in
                    1 .. Interfaces.Integer_64 (Window_Seconds);

   procedure Evaluate_Quota
     (Current_Used : Natural;
      Rule         : Rate_Policy;
      Cost         : Positive;
      Now_Seconds  : Interfaces.Integer_64;
      Reset_At     : Interfaces.Integer_64;
      Evicted      : Boolean;
      New_Used     : out Natural;
      Decision     : out Rate_Decision)
     with Pre  => Policy_Valid (Rule)
                  and then Current_Used <= Max_Limit_Quota
                  and then Cost <= Max_Cost
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds
                  and then Reset_At > Now_Seconds,
          Post => Decision_Consistent (Decision)
                  and then New_Used <= Max_Limit_Quota
                  and then Decision.Outcome in
                    Outcome_Allowed | Outcome_Throttled;

end Rate_Limiter.Types;
