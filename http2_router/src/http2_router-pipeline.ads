--  Statically bounded, compile-time fixed-order three-phase route pipeline:
--    1. before_auth (may be empty): anonymous edge checks before identity
--       lookup.
--    2. during_auth (explicit, fail-closed): evaluates Route_Auth_Policy
--       against App_Auth.Principal.Authenticated_Principal.
--    3. after_auth  (may be empty): identity-aware checks executed only after
--       during_auth permits the request.

with App_Auth.Types;     use App_Auth.Types;
with App_Auth.Principal; use App_Auth.Principal;
with HTTP2_Router.Types; use HTTP2_Router.Types;
with HTTP2_Router.Auth;  use HTTP2_Router.Auth;

package HTTP2_Router.Pipeline
  with Pure, SPARK_Mode => On
is
   Max_Before_Auth_Steps  : constant := 8;
   Max_After_Auth_Steps   : constant := 8;
   Max_Middleware_Step_ID : constant := 64;

   subtype Middleware_Step_ID is Positive range 1 .. Max_Middleware_Step_ID;

   subtype Before_Auth_Count is Natural range 0 .. Max_Before_Auth_Steps;
   subtype Before_Auth_Index is Positive range 1 .. Max_Before_Auth_Steps;
   type Before_Auth_Step_Array is
     array (Before_Auth_Index) of Middleware_Step_ID;

   type Before_Auth_Chain is record
      Steps : Before_Auth_Step_Array := [others => 1];
      Count : Before_Auth_Count      := 0;
   end record;

   Empty_Before_Auth_Chain : constant Before_Auth_Chain :=
     (Steps => [others => 1], Count => 0);

   subtype After_Auth_Count is Natural range 0 .. Max_After_Auth_Steps;
   subtype After_Auth_Index is Positive range 1 .. Max_After_Auth_Steps;
   type After_Auth_Step_Array is
     array (After_Auth_Index) of Middleware_Step_ID;

   type After_Auth_Chain is record
      Steps : After_Auth_Step_Array := [others => 1];
      Count : After_Auth_Count      := 0;
   end record;

   Empty_After_Auth_Chain : constant After_Auth_Chain :=
     (Steps => [others => 1], Count => 0);

   --  Three-phase route pipeline with fixed phase ordering and fail-closed
   --  default during_auth policy.
   type Route_Pipeline is record
      Before_Auth : Before_Auth_Chain :=
        (Steps => [others => 1], Count => 0);
      During_Auth : Route_Auth_Policy :=
        (Mode            => Auth_Deny_By_Default,
         Required_Grants =>
           (Items => [others => (Data => [others => 0], Length => 0)],
            Count => 0));
      After_Auth  : After_Auth_Chain  :=
        (Steps => [others => 1], Count => 0);
   end record;

   Default_Route_Pipeline : constant Route_Pipeline :=
     (Before_Auth => (Steps => [others => 1], Count => 0),
      During_Auth =>
        (Mode            => Auth_Deny_By_Default,
         Required_Grants =>
           (Items => [others => (Data => [others => 0], Length => 0)],
            Count => 0)),
      After_Auth  => (Steps => [others => 1], Count => 0));

   function Make_Pipeline
     (During_Auth : Route_Auth_Policy := Default_Deny_Policy;
      Before_Auth : Before_Auth_Chain := Empty_Before_Auth_Chain;
      After_Auth  : After_Auth_Chain  := Empty_After_Auth_Chain)
      return Route_Pipeline
   is ((Before_Auth => Before_Auth,
        During_Auth => During_Auth,
        After_Auth  => After_Auth));

   procedure Add_Before_Auth_Step
     (Chain : in out Before_Auth_Chain;
      Step  : Middleware_Step_ID;
      OK    : out Boolean)
     with Post =>
       (if Chain.Count'Old < Max_Before_Auth_Steps then
          OK
          and then Chain.Count = Chain.Count'Old + 1
          and then Chain.Steps (Chain.Count) = Step
        else
          not OK and then Chain = Chain'Old);

   procedure Add_After_Auth_Step
     (Chain : in out After_Auth_Chain;
      Step  : Middleware_Step_ID;
      OK    : out Boolean)
     with Post =>
       (if Chain.Count'Old < Max_After_Auth_Steps then
          OK
          and then Chain.Count = Chain.Count'Old + 1
          and then Chain.Steps (Chain.Count) = Step
        else
          not OK and then Chain = Chain'Old);

   type Pipeline_Phase is
     (Phase_None,
      Phase_Before_Auth,
      Phase_During_Auth,
      Phase_After_Auth,
      Phase_Handler);

   type Step_Action is (Step_Continue, Step_Reject);

   --  Fail-closed default: a step must explicitly set Step_Continue to allow
   --  execution to proceed to the next step or phase.
   type Step_Decision is record
      Action      : Step_Action      := Step_Reject;
      HTTP_Status : HTTP_Status_Code := Status_500_Internal_Server_Error;
   end record;

   Continue_Decision : constant Step_Decision :=
     (Action => Step_Continue, HTTP_Status => Status_200_OK);

   function Reject_Decision (Status : HTTP_Status_Code) return Step_Decision
   is ((Action => Step_Reject, HTTP_Status => Status));

   type Execution_Trace is record
      Stopped_Phase        : Pipeline_Phase   := Phase_None;
      Before_Steps_Ran     : Before_Auth_Count := 0;
      Auth_Lookup_Ran      : Boolean          := False;
      During_Auth_Ran      : Boolean          := False;
      During_Auth_Decision : Auth_Decision    :=
        (Kind        => Decision_Forbidden,
         HTTP_Status => Status_403_Forbidden,
         Status      => Auth_Forbidden);
      After_Steps_Ran      : After_Auth_Count := 0;
      Handler_Ran          : Boolean          := False;
      Final_Status         : HTTP_Status_Code :=
        Status_500_Internal_Server_Error;
      Completed            : Boolean          := False;
   end record;

   --  Formal ordering and fail-closed short-circuit invariant for every
   --  completed pipeline execution.
   function Pipeline_Ordering_Valid
     (Pipeline  : Route_Pipeline;
      Trace     : Execution_Trace;
      Principal : Authenticated_Principal) return Boolean
   is (Trace.Before_Steps_Ran <= Pipeline.Before_Auth.Count
       and then Trace.After_Steps_Ran <= Pipeline.After_Auth.Count
       and then
         (if Trace.Auth_Lookup_Ran then
            Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
            and then not Is_Explicitly_Public (Pipeline.During_Auth))
       and then
         (if Trace.During_Auth_Ran then
            Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count)
       and then
         (if Trace.After_Steps_Ran > 0 then
            Trace.During_Auth_Ran
            and then Trace.During_Auth_Decision.Kind = Decision_Allow
            and then (Is_Explicitly_Public (Pipeline.During_Auth)
                      or else Is_Authenticated (Principal)))
       and then
         (if Trace.Handler_Ran then
            Trace.During_Auth_Ran
            and then Trace.During_Auth_Decision.Kind = Decision_Allow
            and then Trace.After_Steps_Ran = Pipeline.After_Auth.Count
            and then (Is_Explicitly_Public (Pipeline.During_Auth)
                      or else Is_Authenticated (Principal)))
       and then
         (case Trace.Stopped_Phase is
            when Phase_None =>
               False,
            when Phase_Before_Auth =>
               Trace.Before_Steps_Ran > 0
               and then not Trace.Auth_Lookup_Ran
               and then not Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran
               and then not Trace.Completed,
            when Phase_During_Auth =>
               Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
               and then Trace.During_Auth_Ran
               and then Trace.During_Auth_Decision.Kind /= Decision_Allow
               and then
                 (Trace.Final_Status = Status_401_Unauthorized
                  or else Trace.Final_Status = Status_403_Forbidden)
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran
               and then not Trace.Completed,
            when Phase_After_Auth =>
               Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
               and then Trace.During_Auth_Ran
               and then Trace.During_Auth_Decision.Kind = Decision_Allow
               and then Trace.After_Steps_Ran > 0
               and then not Trace.Handler_Ran
               and then not Trace.Completed,
            when Phase_Handler =>
               Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
               and then Trace.During_Auth_Ran
               and then Trace.During_Auth_Decision.Kind = Decision_Allow
               and then Trace.After_Steps_Ran = Pipeline.After_Auth.Count
               and then Trace.Handler_Ran
               and then Trace.Completed));

end HTTP2_Router.Pipeline;
