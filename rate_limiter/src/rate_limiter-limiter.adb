--  Implementation of Rate_Limiter.Limiter.

package body Rate_Limiter.Limiter
  with SPARK_Mode => On
is
   procedure Evaluate
     (State       : in out Backend_State;
      Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
   is
      Req : constant Check_Request :=
        Make_Request (Key, Rule, Now_Seconds, Cost);
   begin
      Execute_Check (State, Req, Decision);
   end Evaluate;

   procedure Evaluate_String_Key
     (State       : in out Backend_State;
      Key_Text    : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
   is
      Key : Rate_Key;
   begin
      if Key_Text'Length = 0 or else Key_Text'Length > Max_Key_Length then
         Decision := Error_Decision (Status_Invalid_Key);
         return;
      end if;

      Key := Make_Key (Key_Text);
      Evaluate (State, Key, Rule, Now_Seconds, Decision, Cost);
   end Evaluate_String_Key;

   procedure Evaluate_Composite_Key
     (State       : in out Backend_State;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
   is
      Key : Rate_Key;
      OK  : Boolean;
   begin
      Make_Composite_Key (Scope, Subject, Key, OK);
      if not OK then
         Decision := Error_Decision (Status_Invalid_Key);
         return;
      end if;

      Evaluate (State, Key, Rule, Now_Seconds, Decision, Cost);
   end Evaluate_Composite_Key;

end Rate_Limiter.Limiter;
