--  Implementation of Spark_Rate_Limiter_Verify.

package body Spark_Rate_Limiter_Verify
  with SPARK_Mode => On
is
   procedure Exercise_Small
     (T           : in out Small_Table.Rate_Table;
      Key_Text    : String;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      D1          : out Rate_Decision;
      D2          : out Rate_Decision;
      D3          : out Rate_Decision;
      Purged      : out Small_Table.Entry_Count)
   is
      Req : constant Check_Request :=
        Make_Request (Empty_Key, Rule, Now_Seconds, Cost => 1);
   begin
      Small_Table.Inspect (T, Req, D1);
      Small_Limiter.Evaluate_String_Key (T, Key_Text, Rule, Now_Seconds, D2);
      Small_Limiter.Evaluate_Composite_Key
        (T, Scope, Subject, Rule, Now_Seconds, D3);
      Small_Table.Purge_Expired (T, Now_Seconds, Purged);
   end Exercise_Small;

   procedure Exercise_Large
     (T           : in out Large_Table.Rate_Table;
      Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision)
   is
   begin
      Large_Limiter.Evaluate (T, Key, Rule, Now_Seconds, Decision);
   end Exercise_Large;

end Spark_Rate_Limiter_Verify;
