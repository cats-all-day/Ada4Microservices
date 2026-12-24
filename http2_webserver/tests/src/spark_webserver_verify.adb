--  Implementation of Spark_Webserver_Verify.

package body Spark_Webserver_Verify
  with SPARK_Mode => On
is
   procedure Record_Event
     (State : in out Verified_Server_State;
      Evt   : Lifecycle_Event);

   procedure Record_Event
     (State : in out Verified_Server_State;
      Evt   : Lifecycle_Event)
   is
   begin
      if State.Num_Events < Max_Events then
         State.Num_Events := State.Num_Events + 1;
         State.Events (State.Num_Events) := Evt;
      end if;
   end Record_Event;

   procedure Run_Before_Step
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Verified_Server_State;
      Decision : out Step_Decision)
   is
      pragma Unreferenced (Step_ID);
   begin
      Record_Event (Ctx, Evt_Before_Auth);
      if Ctx.Reject_Before then
         Decision := Reject_Decision (Status_400_Bad_Request);
      else
         Decision := Continue_Decision;
      end if;
   end Run_Before_Step;

   procedure Extract_Verify_Subject
     (Session : Verify_Session;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
   is
   begin
      if Is_Valid_Subject (Session.Subject) then
         Subject := Session.Subject;
         OK      := True;
      else
         Subject := Empty_Subject;
         OK      := False;
      end if;
   end Extract_Verify_Subject;

   procedure Lookup_Verify_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
   is
      Alice : constant Bounded_Subject := Make_Subject ("alice");
   begin
      Grants := Empty_Grant_Set;
      Found  := Subjects_Equal (Subject, Alice);
   end Lookup_Verify_Grants;

   procedure Auth_Request
     (Ctx       : in out Verified_Server_State;
      Principal : out Authenticated_Principal)
   is
      Sess   : constant Verify_Session :=
        (Subject    => Make_Subject ("alice"),
         Expires_At => 1_700_001_000,
         Revoked    => False);
      Now    : constant Verify_Timestamp := 1_700_000_500;
      Status : Auth_Status;
   begin
      Record_Event (Ctx, Evt_Auth_Lookup);
      if Ctx.Authenticated_User then
         Verify_Session_Auth.Authenticate_Session
           (Sess, Now, Principal, Status);
         if not App_Auth.Types.Is_OK (Status) then
            Principal := Unauthenticated_Principal;
         end if;
      else
         Principal := Unauthenticated_Principal;
      end if;
   end Auth_Request;

   procedure Run_After_Step
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Verified_Server_State;
      Decision  : out Step_Decision)
   is
      pragma Unreferenced (Step_ID, Principal);
   begin
      Record_Event (Ctx, Evt_After_Auth);
      if Ctx.Reject_After then
         Decision := Reject_Decision (Status_403_Forbidden);
      else
         Decision := Continue_Decision;
      end if;
   end Run_After_Step;

   procedure Run_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Verified_Server_State;
      HTTP_Status : out HTTP_Status_Code)
   is
      pragma Unreferenced (Handler, Principal);
   begin
      Record_Event (Ctx, Evt_Handler);
      HTTP_Status := Status_200_OK;
   end Run_Handler;

   procedure Bookend_Enter
     (State    : in out Verified_Server_State;
      Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
      pragma Unreferenced (Req);
   begin
      Record_Event (State, Evt_Bookend_Enter);
      if State.Short_Circuit_Enter then
         Decision :=
           Short_Circuit_Decision (State.Enter_Status, "outer_blocked");
      else
         Decision := Pass_Through_Decision;
      end if;
   end Bookend_Enter;

   procedure Run_Full_Pipeline
     (State       : in out Verified_Server_State;
      Req         : Bookend_Request_Info;
      HTTP_Status : out HTTP_Status_Code;
      Bytes_Sent  : out Interfaces.Unsigned_64)
   is
      Pipe      : constant Route_Pipeline := State.Matched_Route;
      Principal : Authenticated_Principal;
      P_Trace   : Execution_Trace;
   begin
      Route_Runner.Execute
        (Pipeline  => Pipe,
         Handler   => Natural (Req.Handler),
         Ctx       => State,
         Principal => Principal,
         Trace     => P_Trace);
      State.Last_Pipeline_Trace := P_Trace;
      State.Last_Authenticated  := Is_Authenticated (Principal);
      HTTP_Status := P_Trace.Final_Status;
      Bytes_Sent  := (if P_Trace.Completed then 42 else 0);
   end Run_Full_Pipeline;

   procedure Bookend_Exit
     (State : in out Verified_Server_State;
      Resp  : Bookend_Response_Info)
   is
   begin
      Record_Event (State, Evt_Bookend_Exit);
      State.Last_Resp := Resp;
   end Bookend_Exit;

   procedure Execute_With_Bookends
     (State : in out Verified_Server_State;
      Match : Match_Result;
      Req   : Bookend_Request_Info;
      Trace : out Bookend_Lifecycle_Trace)
   is
   begin
      State.Matched_Route := Match.Pipeline;
      Full_Lifecycle.Execute_Request (State, Req, Trace);
   end Execute_With_Bookends;

end Spark_Webserver_Verify;
