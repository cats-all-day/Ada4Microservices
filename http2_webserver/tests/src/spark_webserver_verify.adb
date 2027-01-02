--  Implementation of Spark_Webserver_Verify.

with HTTP2_Webserver.Logger;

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

   procedure Gate_Before_Auth
     (Ctx             : in out Verify_Gate_Context;
      Should_Continue : out Boolean;
      Err_Status      : out HTTP_Status_Code;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural)
   is
   begin
      Ctx.Before_Ran := True;
      Err_Status     := Status_400_Bad_Request;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;
      if Ctx.Reject_Before then
         Should_Continue := False;
         if Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            HTTP2_Webserver.App.Build_Service_Error_Response
              (Status_400_Bad_Request, "before_rejected", False,
               Err_Headers, Err_Body, Err_Body_Len);
         end if;
      else
         Should_Continue := True;
      end if;
   end Gate_Before_Auth;

   procedure Gate_Prepare_Lookup
     (Ctx           : in out Verify_Gate_Context;
      Headers       : HTTP2.HPACK.Field_List;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len  : out PG_Wire.Types.Byte_Count;
      Needs_Lookup  : out Boolean;
      Encode_Failed : out Boolean)
   is
      pragma Unreferenced (Headers, PG_Query);
   begin
      Ctx.Lookup_Prepared := True;
      PG_Query_Len        := 0;
      Needs_Lookup  := False;
      Encode_Failed := False;
      if Ctx.Encode_Fail then
         Encode_Failed := True;
      elsif Ctx.Has_Cookie then
         Needs_Lookup := True;
         PG_Query_Len := 4;
      end if;
   end Gate_Prepare_Lookup;

   procedure Gate_Resolve_Reply
     (Ctx               : in out Verify_Gate_Context;
      PG_Bytes          : PG_Wire.Types.Octet_Array;
      Has_Valid_Session : out Boolean)
   is
      pragma Unreferenced (PG_Bytes);
   begin
      Ctx.Reply_Resolved := True;
      Has_Valid_Session  := Ctx.Session_OK;
   end Gate_Resolve_Reply;

   procedure Gate_Authorize
     (Ctx               : in out Verify_Gate_Context;
      Has_Valid_Session : Boolean;
      Head_Only         : Boolean;
      Authorized        : out Boolean;
      Err_Status        : out HTTP_Status_Code;
      Err_Headers       : out HTTP2.HPACK.Field_List;
      Err_Body          : out HTTP2.Types.Octet_Array;
      Err_Body_Len      : out Natural)
   is
   begin
      Err_Status   := Status_401_Unauthorized;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;
      if Has_Valid_Session then
         Ctx.Authorized := True;
         Authorized     := True;
      else
         Ctx.Authorized := False;
         Ctx.Dispatched := False;
         Authorized     := False;
         if Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            HTTP2_Webserver.App.Build_Service_Error_Response
              (Status_401_Unauthorized, "unauthorized", Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
         end if;
      end if;
   end Gate_Authorize;

   procedure Gate_Dispatch
     (Ctx       : in out Verify_Gate_Context;
      Head_Only : Boolean;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Head_Only, PG_Query, Out_Body);
   begin
      Resp_Body := [others => 0];
      if Ctx.Authorized then
         Ctx.Dispatched := True;
      end if;
      HTTP2_Webserver.Workflow.Emit_DB_Query
        (Verify_Protected_DB_Tag, 8, Next);
   end Gate_Dispatch;

   procedure Verify_Gate_Flow
     (Ctx       : in out Verify_Gate_Context;
      Headers   : HTTP2.HPACK.Field_List;
      Head_Only : Boolean;
      Outcome   : out Verified_Auth_Gate.Gate_Outcome;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
   begin
      Verified_Auth_Gate.Begin_Auth
        (Ctx, Headers, Head_Only, Outcome, Next, Resp_Body,
         PG_Query, Out_Body);
   end Verify_Gate_Flow;

   procedure Verify_Server_On_Response_Emit
     (Resp : Bookend_Response_Info)
   is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "verify_response_emit",
         HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status));
   end Verify_Server_On_Response_Emit;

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
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Match, Head, Req_Headers, Req_Trace, Req_Tracestate,
         Request_Body, Body_Overflowed, PG_Query, Out_Body);
   begin
      if Ctx.Step_Count < Natural'Last then
         Ctx.Step_Count := Ctx.Step_Count + 1;
      end if;
      Next      := HTTP2_Webserver.Workflow.Default_Next_Action;
      Resp_Body := [others => 0];
   end Verify_Server_On_Request;

   procedure Verify_Server_On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Verify_Stream_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Query_Tag, Outcome, PG_Bytes, Head_Only, Ctx, PG_Query, Out_Body);
   begin
      Next      := HTTP2_Webserver.Workflow.Default_Next_Action;
      Resp_Body := [others => 0];
   end Verify_Server_On_DB_Reply;

   procedure Verify_Server_On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Verify_Stream_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Request_Tag, Outcome, Upstream_Body, Head_Only, Ctx,
         PG_Query, Out_Body);
   begin
      Next      := HTTP2_Webserver.Workflow.Default_Next_Action;
      Resp_Body := [others => 0];
   end Verify_Server_On_HTTP_Reply;

   procedure Verify_Server_On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Verify_Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean)
   is
      pragma Unreferenced (Stream_Tag, Ctx);
   begin
      Chunk_Buf := [others => 0];
      Chunk_Len := 0;
      Done      := True;
   end Verify_Server_On_Stream_Chunk;

   procedure Verify_Server_On_Request_Chunk
     (Match        : Match_Result;
      Head         : Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Verify_Stream_Context;
      Abort_Stream : out Boolean)
   is
      pragma Unreferenced (Match, Head, Req_Headers, Chunk, Is_Final, Ctx);
   begin
      Abort_Stream := False;
   end Verify_Server_On_Request_Chunk;

end Spark_Webserver_Verify;
