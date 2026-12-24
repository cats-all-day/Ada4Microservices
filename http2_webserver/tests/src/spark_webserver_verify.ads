--  SPARK_Mode => On verification harness instantiating
--  HTTP2_Webserver.Bookends.Lifecycle around HTTP2_Router.Pipeline.Runner
--  to prove global outer-bookend invocation and three-phase route pipeline
--  ordering together.

with Interfaces;
with App_Auth.Types;            use App_Auth.Types;
with App_Auth.Principal;        use App_Auth.Principal;
with App_Auth.Principal.Session_Provider;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Auth;
with HTTP2_Router.Pipeline;     use HTTP2_Router.Pipeline;
with HTTP2_Router.Pipeline.Runner;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Webserver.Bookends;  use HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Bookends.Lifecycle;

package Spark_Webserver_Verify
  with SPARK_Mode => On
is
   Step_Before_Edge   : constant Middleware_Step_ID := 1;
   Step_After_Audit   : constant Middleware_Step_ID := 2;

   Max_Events : constant := 16;
   subtype Event_Count is Natural range 0 .. Max_Events;
   subtype Event_Index is Positive range 1 .. Max_Events;

   type Lifecycle_Event is
     (Evt_None,
      Evt_Bookend_Enter,
      Evt_Before_Auth,
      Evt_Auth_Lookup,
      Evt_After_Auth,
      Evt_Handler,
      Evt_Bookend_Exit);

   type Event_Array is array (Event_Index) of Lifecycle_Event;

   type Verified_Server_State is record
      Short_Circuit_Enter : Boolean               := False;
      Enter_Status        : HTTP_Status_Code      :=
        Status_503_Service_Unavailable;
      Authenticated_User  : Boolean               := False;
      Reject_Before       : Boolean               := False;
      Reject_After        : Boolean               := False;
      Matched_Route       : Route_Pipeline        := Default_Route_Pipeline;
      Last_Pipeline_Trace : Execution_Trace       :=
        (Stopped_Phase        => Phase_None,
         Before_Steps_Ran     => 0,
         Auth_Lookup_Ran      => False,
         During_Auth_Ran      => False,
         During_Auth_Decision =>
           (Kind        => HTTP2_Router.Auth.Decision_Forbidden,
            HTTP_Status => Status_403_Forbidden,
            Status      => Auth_Forbidden),
         After_Steps_Ran      => 0,
         Handler_Ran          => False,
         Final_Status         => Status_500_Internal_Server_Error,
         Completed            => False);
      Last_Resp           : Bookend_Response_Info := Empty_Bookend_Response;
      Last_Authenticated  : Boolean               := False;
      Events              : Event_Array           := [others => Evt_None];
      Num_Events          : Event_Count           := 0;
   end record;

   procedure Run_Before_Step
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Verified_Server_State;
      Decision : out Step_Decision);

   use type Interfaces.Integer_64;

   subtype Verify_Timestamp is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;

   type Verify_Session is record
      Subject    : Bounded_Subject  := (Data => [others => 0], Length => 0);
      Expires_At : Verify_Timestamp := 0;
      Revoked    : Boolean          := False;
   end record;

   function Is_Verify_Session_Active
     (Session : Verify_Session;
      Now     : Verify_Timestamp) return Boolean
   is (Is_Valid_Subject (Session.Subject)
       and then not Session.Revoked
       and then Now < Session.Expires_At);

   procedure Extract_Verify_Subject
     (Session : Verify_Session;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
     with Post =>
       (if OK then Is_Valid_Subject (Subject) else Subject.Length = 0);

   procedure Lookup_Verify_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
     with Post => (if Found then Is_Valid_Grant_Set (Grants));

   package Verify_Session_Auth is new App_Auth.Principal.Session_Provider
     (Session_Type      => Verify_Session,
      Timestamp_Type    => Verify_Timestamp,
      Is_Session_Active => Is_Verify_Session_Active,
      Extract_Subject   => Extract_Verify_Subject,
      Lookup_Grants     => Lookup_Verify_Grants);

   procedure Auth_Request
     (Ctx       : in out Verified_Server_State;
      Principal : out Authenticated_Principal);

   procedure Run_After_Step
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Verified_Server_State;
      Decision  : out Step_Decision);

   procedure Run_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Verified_Server_State;
      HTTP_Status : out HTTP_Status_Code);

   package Route_Runner is new HTTP2_Router.Pipeline.Runner
     (Request_Context      => Verified_Server_State,
      Run_Before_Auth_Step => Run_Before_Step,
      Authenticate_Request => Auth_Request,
      Run_After_Auth_Step  => Run_After_Step,
      Invoke_Handler       => Run_Handler);

   procedure Bookend_Enter
     (State    : in out Verified_Server_State;
      Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision);

   procedure Run_Full_Pipeline
     (State       : in out Verified_Server_State;
      Req         : Bookend_Request_Info;
      HTTP_Status : out HTTP_Status_Code;
      Bytes_Sent  : out Interfaces.Unsigned_64);

   procedure Bookend_Exit
     (State : in out Verified_Server_State;
      Resp  : Bookend_Response_Info);

   package Full_Lifecycle is new HTTP2_Webserver.Bookends.Lifecycle
     (State_Type       => Verified_Server_State,
      On_Request_Enter => Bookend_Enter,
      Run_Pipeline     => Run_Full_Pipeline,
      On_Response_Emit => Bookend_Exit);

   procedure Execute_With_Bookends
     (State : in out Verified_Server_State;
      Match : Match_Result;
      Req   : Bookend_Request_Info;
      Trace : out Bookend_Lifecycle_Trace)
     with Pre  => Match.Outcome = Match_OK,
          Post => Bookend_Lifecycle_Valid (Trace);

end Spark_Webserver_Verify;
