--  Backend-agnostic generic rate-limiter facade. Swap Memory_Table for a
--  future external store adapter (e.g., Valkey or PostgreSQL) behind the same
--  Execute_Check decision contract without changing callers.

with Interfaces;
with Rate_Limiter.Types; use Rate_Limiter.Types;

generic
   type Backend_State is limited private;
   with function State_Valid (State : Backend_State) return Boolean
     with Ghost;
   with procedure Execute_Check
     (State    : in out Backend_State;
      Request  : Check_Request;
      Decision : out Rate_Decision);
package Rate_Limiter.Limiter
  with Pure, SPARK_Mode => On
is
   procedure Evaluate
     (State       : in out Backend_State;
      Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
     with Pre  => State_Valid (State),
          Post => State_Valid (State)
                  and then Decision_Consistent (Decision);

   procedure Evaluate_String_Key
     (State       : in out Backend_State;
      Key_Text    : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
     with Pre  => State_Valid (State),
          Post => State_Valid (State)
                  and then Decision_Consistent (Decision);

   procedure Evaluate_Composite_Key
     (State       : in out Backend_State;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision;
      Cost        : Natural := 1)
     with Pre  => State_Valid (State),
          Post => State_Valid (State)
                  and then Decision_Consistent (Decision);

end Rate_Limiter.Limiter;
