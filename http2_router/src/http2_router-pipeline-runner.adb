--  Implementation of HTTP2_Router.Pipeline.Runner.

with App_Auth.Types;    use App_Auth.Types;
with HTTP2_Router.Auth; use HTTP2_Router.Auth;

package body HTTP2_Router.Pipeline.Runner
  with SPARK_Mode => On
is
   procedure Execute_Before_Auth
     (Pipeline        : Route_Pipeline;
      Ctx             : in out Request_Context;
      Trace           : out Execution_Trace;
      Should_Continue : out Boolean)
   is
      Step_Dec : Step_Decision;
   begin
      Should_Continue := True;
      Trace :=
        (Stopped_Phase        => Phase_None,
         Before_Steps_Ran     => 0,
         Auth_Lookup_Ran      => False,
         During_Auth_Ran      => False,
         During_Auth_Decision =>
           (Kind        => Decision_Forbidden,
            HTTP_Status => Status_403_Forbidden,
            Status      => Auth_Forbidden),
         After_Steps_Ran      => 0,
         Handler_Ran          => False,
         Final_Status         => Status_500_Internal_Server_Error,
         Completed            => False);

      for I in 1 .. Pipeline.Before_Auth.Count loop
         pragma Loop_Invariant (Trace.Before_Steps_Ran = I - 1);
         pragma Loop_Invariant (Trace.Stopped_Phase = Phase_None);
         pragma Loop_Invariant (not Trace.Auth_Lookup_Ran);
         pragma Loop_Invariant (not Trace.During_Auth_Ran);
         pragma Loop_Invariant (Trace.After_Steps_Ran = 0);
         pragma Loop_Invariant (not Trace.Handler_Ran);
         pragma Loop_Invariant (not Trace.Completed);

         Run_Before_Auth_Step (Pipeline.Before_Auth.Steps (I), Ctx, Step_Dec);
         Trace.Before_Steps_Ran := I;

         if Step_Dec.Action /= Step_Continue then
            Trace.Stopped_Phase := Phase_Before_Auth;
            Trace.Final_Status  := Step_Dec.HTTP_Status;
            Should_Continue     := False;
            return;
         end if;
      end loop;
   end Execute_Before_Auth;

   procedure Resume_From_Auth
     (Pipeline  : Route_Pipeline;
      Handler   : Natural;
      Ctx       : in out Request_Context;
      Principal : out Authenticated_Principal;
      Trace     : in out Execution_Trace)
   is
      Step_Dec       : Step_Decision;
      Auth_Dec       : Auth_Decision;
      Handler_Status : HTTP_Status_Code;
   begin
      Principal := Unauthenticated_Principal;

      --  Phase 2: during_auth (always explicit and fail-closed).
      if not Is_Explicitly_Public (Pipeline.During_Auth) then
         Authenticate_Request (Ctx, Principal);
         Trace.Auth_Lookup_Ran := True;
      end if;

      Evaluate_Route_Auth (Pipeline.During_Auth, Principal, Auth_Dec);
      Trace.During_Auth_Ran      := True;
      Trace.During_Auth_Decision := Auth_Dec;

      if Auth_Dec.Kind /= Decision_Allow then
         Trace.Stopped_Phase := Phase_During_Auth;
         Trace.Final_Status  := Auth_Dec.HTTP_Status;
         return;
      end if;

      --  Phase 3: after_auth (may be empty; runs only after during_auth).
      for I in 1 .. Pipeline.After_Auth.Count loop
         pragma Loop_Invariant
           (Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count);
         pragma Loop_Invariant
           (if Trace.Auth_Lookup_Ran then
              not Is_Explicitly_Public (Pipeline.During_Auth));
         pragma Loop_Invariant (Trace.During_Auth_Ran);
         pragma Loop_Invariant
           (Trace.During_Auth_Decision.Kind = Decision_Allow);
         pragma Loop_Invariant
           (Is_Explicitly_Public (Pipeline.During_Auth)
            or else Is_Authenticated (Principal));
         pragma Loop_Invariant (Trace.After_Steps_Ran = I - 1);
         pragma Loop_Invariant (not Trace.Handler_Ran);
         pragma Loop_Invariant (not Trace.Completed);

         Run_After_Auth_Step
           (Pipeline.After_Auth.Steps (I), Principal, Ctx, Step_Dec);
         Trace.After_Steps_Ran := I;

         if Step_Dec.Action /= Step_Continue then
            Trace.Stopped_Phase := Phase_After_Auth;
            Trace.Final_Status  := Step_Dec.HTTP_Status;
            return;
         end if;
      end loop;

      --  Handler: runs only after all three phases succeed.
      Invoke_Handler (Handler, Principal, Ctx, Handler_Status);
      Trace.Handler_Ran   := True;
      Trace.Stopped_Phase := Phase_Handler;
      Trace.Final_Status  := Handler_Status;
      Trace.Completed     := True;
   end Resume_From_Auth;

   procedure Execute
     (Pipeline  : Route_Pipeline;
      Handler   : Natural;
      Ctx       : in out Request_Context;
      Principal : out Authenticated_Principal;
      Trace     : out Execution_Trace)
   is
      Cont : Boolean;
   begin
      Principal := Unauthenticated_Principal;
      Execute_Before_Auth (Pipeline, Ctx, Trace, Cont);
      if Cont then
         Resume_From_Auth (Pipeline, Handler, Ctx, Principal, Trace);
      end if;
   end Execute;

end HTTP2_Router.Pipeline.Runner;
