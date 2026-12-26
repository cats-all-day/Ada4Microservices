--  Generic compile-time fixed-order three-phase route pipeline executor.
--  Enforces and proves:
--    1. before_auth steps execute in order before any identity lookup.
--    2. during_auth always evaluates Route_Auth_Policy fail-closed (public
--       routes must explicitly declare Public_Route_Policy).
--    3. after_auth steps execute in order only after during_auth allows.
--    4. Handler executes only after all three phases succeed.

with App_Auth.Principal; use App_Auth.Principal;
with HTTP2_Router.Types; use HTTP2_Router.Types;

generic
   type Request_Context is private;
   with procedure Run_Before_Auth_Step
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Request_Context;
      Decision : out Step_Decision);
   with procedure Authenticate_Request
     (Ctx       : in out Request_Context;
      Principal : out Authenticated_Principal);
   with procedure Run_After_Auth_Step
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Request_Context;
      Decision  : out Step_Decision);
   with procedure Invoke_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Request_Context;
      HTTP_Status : out HTTP_Status_Code);
package HTTP2_Router.Pipeline.Runner
  with SPARK_Mode => On
is
   --  Split-phase Step 1: executes only before_auth steps (before any async
   --  identity/DB lookup). When Should_Continue is False, Trace is terminal
   --  with Stopped_Phase = Phase_Before_Auth.
   procedure Execute_Before_Auth
     (Pipeline        : Route_Pipeline;
      Ctx             : in out Request_Context;
      Trace           : out Execution_Trace;
      Should_Continue : out Boolean)
     with Post =>
       not Trace.Auth_Lookup_Ran
       and then not Trace.During_Auth_Ran
       and then Trace.After_Steps_Ran = 0
       and then not Trace.Handler_Ran
       and then not Trace.Completed
       and then
         (if Should_Continue then
            Trace.Stopped_Phase = Phase_None
            and then Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
          else
            Trace.Stopped_Phase = Phase_Before_Auth
            and then Pipeline_Ordering_Valid
                       (Pipeline, Trace, Unauthenticated_Principal));

   --  Split-phase Step 2: resumes a pipeline whose before_auth phase passed
   --  (e.g. after an async DB/OIDC session lookup), executing during_auth,
   --  after_auth, and the route handler while proving Pipeline_Ordering_Valid.
   procedure Resume_From_Auth
     (Pipeline  : Route_Pipeline;
      Handler   : Natural;
      Ctx       : in out Request_Context;
      Principal : out Authenticated_Principal;
      Trace     : in out Execution_Trace)
     with Pre  => Trace.Stopped_Phase = Phase_None
                  and then Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count
                  and then not Trace.Auth_Lookup_Ran
                  and then not Trace.During_Auth_Ran
                  and then Trace.After_Steps_Ran = 0
                  and then not Trace.Handler_Ran
                  and then not Trace.Completed,
          Post => Pipeline_Ordering_Valid (Pipeline, Trace, Principal);

   procedure Execute
     (Pipeline  : Route_Pipeline;
      Handler   : Natural;
      Ctx       : in out Request_Context;
      Principal : out Authenticated_Principal;
      Trace     : out Execution_Trace)
     with Post => Pipeline_Ordering_Valid (Pipeline, Trace, Principal);

end HTTP2_Router.Pipeline.Runner;
