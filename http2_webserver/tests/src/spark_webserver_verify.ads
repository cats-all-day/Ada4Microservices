--  SPARK_Mode => On verification harness instantiating
--  HTTP2_Webserver.Bookends.Lifecycle around HTTP2_Router.Pipeline.Runner
--  to prove global outer-bookend invocation and three-phase route pipeline
--  ordering together.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with PG_Wire.Types;
with App_Auth.Types;            use App_Auth.Types;
with App_Auth.Principal;        use App_Auth.Principal;
with App_Auth.Principal.Session_Provider;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Auth;
with HTTP2_Router.Pipeline;     use HTTP2_Router.Pipeline;
with HTTP2_Router.Pipeline.Runner;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Bookends;  use HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Bookends.Lifecycle;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Workflow.Auth_Gate;
with HTTP2_Webserver.Server;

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

   --  Concrete SPARK Gold verification instantiation of
   --  HTTP2_Webserver.Workflow.Auth_Gate.
   Verify_Session_Lookup_Tag : constant Interfaces.Unsigned_32 := 77;
   Verify_Protected_DB_Tag   : constant Interfaces.Unsigned_32 := 88;

   type Verify_Gate_Context is record
      Reject_Before   : Boolean := False;
      Has_Cookie      : Boolean := False;
      Encode_Fail     : Boolean := False;
      Session_OK      : Boolean := False;
      Before_Ran      : Boolean := False;
      Lookup_Prepared : Boolean := False;
      Reply_Resolved  : Boolean := False;
      Authorized      : Boolean := False;
      Dispatched      : Boolean := False;
   end record;

   function Gate_Context_Valid (Ctx : Verify_Gate_Context) return Boolean is
     (if Ctx.Dispatched then Ctx.Authorized);

   function Gate_Is_Authorized (Ctx : Verify_Gate_Context) return Boolean is
     (Ctx.Authorized);

   procedure Gate_Before_Auth
     (Ctx             : in out Verify_Gate_Context;
      Should_Continue : out Boolean;
      Err_Status      : out HTTP_Status_Code;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural)
     with Pre  => Gate_Context_Valid (Ctx),
          Post => Gate_Context_Valid (Ctx);

   procedure Gate_Prepare_Lookup
     (Ctx           : in out Verify_Gate_Context;
      Headers       : HTTP2.HPACK.Field_List;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len  : out PG_Wire.Types.Byte_Count;
      Needs_Lookup  : out Boolean;
      Encode_Failed : out Boolean)
     with Pre  => Gate_Context_Valid (Ctx),
          Post => Gate_Context_Valid (Ctx);

   procedure Gate_Resolve_Reply
     (Ctx               : in out Verify_Gate_Context;
      PG_Bytes          : PG_Wire.Types.Octet_Array;
      Has_Valid_Session : out Boolean)
     with Pre  => Gate_Context_Valid (Ctx),
          Post => Gate_Context_Valid (Ctx);

   procedure Gate_Authorize
     (Ctx               : in out Verify_Gate_Context;
      Has_Valid_Session : Boolean;
      Head_Only         : Boolean;
      Authorized        : out Boolean;
      Err_Status        : out HTTP_Status_Code;
      Err_Headers       : out HTTP2.HPACK.Field_List;
      Err_Body          : out HTTP2.Types.Octet_Array;
      Err_Body_Len      : out Natural)
     with Pre  => Gate_Context_Valid (Ctx),
          Post => Gate_Context_Valid (Ctx)
                  and then (if Authorized then Ctx.Authorized);

   procedure Gate_Dispatch
     (Ctx       : in out Verify_Gate_Context;
      Head_Only : Boolean;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Gate_Context_Valid (Ctx),
          Post => Gate_Context_Valid (Ctx)
                  and then Ctx.Authorized = Ctx'Old.Authorized
                  and then HTTP2_Webserver.Workflow."="
                    (Next.Kind, HTTP2_Webserver.Workflow.Action_Query_DB);

   package Verified_Auth_Gate is new HTTP2_Webserver.Workflow.Auth_Gate
     (Workflow_Context       => Verify_Gate_Context,
      Session_Lookup_Tag     => Verify_Session_Lookup_Tag,
      Context_Valid          => Gate_Context_Valid,
      Is_Authorized          => Gate_Is_Authorized,
      Run_Before_Auth        => Gate_Before_Auth,
      Prepare_Session_Lookup => Gate_Prepare_Lookup,
      Resolve_Session_Reply  => Gate_Resolve_Reply,
      Authorize_Request      => Gate_Authorize,
      Dispatch_Authorized    => Gate_Dispatch);

   use type Verified_Auth_Gate.Gate_Outcome;

   procedure Verify_Gate_Flow
     (Ctx       : in out Verify_Gate_Context;
      Headers   : HTTP2.HPACK.Field_List;
      Head_Only : Boolean;
      Outcome   : out Verified_Auth_Gate.Gate_Outcome;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Gate_Context_Valid (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post =>
            Gate_Context_Valid (Ctx)
            and then
              (if Outcome =
                    Verified_Auth_Gate.Gate_Pending_Session_Lookup
               then
                 HTTP2_Webserver.Workflow."="
                   (Next.Kind, HTTP2_Webserver.Workflow.Action_Query_DB)
                 and then Interfaces."="
                   (Next.Query_Tag, Verify_Session_Lookup_Tag)
               elsif Outcome /= Verified_Auth_Gate.Gate_Authorized then
                 HTTP2_Webserver.Workflow."="
                   (Next.Kind, HTTP2_Webserver.Workflow.Action_Respond));

   --  Concrete SPARK Gold verification instantiation of
   --  HTTP2_Webserver.Server so every subprogram and VC in the generic
   --  HTTP/2 server event loop is formally proved by GNATprove.
   type Verify_Stream_Context is record
      Step_Count : Natural := 0;
   end record;

   Empty_Verify_Stream_Context : constant Verify_Stream_Context :=
     (Step_Count => 0);

   procedure Verify_Server_On_Response_Emit
     (Resp : Bookend_Response_Info);

   procedure Verify_Server_On_Request
     (Match           : Match_Result;
      Head            : Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Verify_Stream_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure Verify_Server_On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Verify_Stream_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   procedure Verify_Server_On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Verify_Stream_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   procedure Verify_Server_On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Verify_Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   procedure Verify_Server_On_Request_Chunk
     (Match        : Match_Result;
      Head         : Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Verify_Stream_Context;
      Abort_Stream : out Boolean);

   package Verified_Server is new HTTP2_Webserver.Server
     (Stream_Context           => Verify_Stream_Context,
      Empty_Context            => Empty_Verify_Stream_Context,
      Enable_Inbound_Streaming => True,
      On_Response_Emit         => Verify_Server_On_Response_Emit,
      On_Request               => Verify_Server_On_Request,
      On_DB_Reply              => Verify_Server_On_DB_Reply,
      On_HTTP_Reply            => Verify_Server_On_HTTP_Reply,
      On_Stream_Chunk          => Verify_Server_On_Stream_Chunk,
      On_Request_Chunk         => Verify_Server_On_Request_Chunk);

end Spark_Webserver_Verify;
