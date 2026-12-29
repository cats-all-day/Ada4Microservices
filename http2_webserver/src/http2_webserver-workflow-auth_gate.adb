--  Implementation of HTTP2_Webserver.Workflow.Auth_Gate.

package body HTTP2_Webserver.Workflow.Auth_Gate
  with SPARK_Mode => On
is
   procedure Begin_Auth
     (Ctx       : in out Workflow_Context;
      Headers   : HTTP2.HPACK.Field_List;
      Head_Only : Boolean;
      Outcome   : out Gate_Outcome;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Cont          : Boolean;
      Needs_Lookup  : Boolean;
      Encode_Failed : Boolean;
      Authorized    : Boolean;
      Q_Len         : PG_Wire.Types.Byte_Count;
      Err_Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers   : HTTP2.HPACK.Field_List;
      Err_Body_Len  : Natural;
      Safe_Len      : Natural;
   begin
      Run_Before_Auth
        (Ctx, Cont, Err_Status, Err_Headers, Resp_Body, Err_Body_Len);
      if not Cont then
         Safe_Len := Natural'Min (Err_Body_Len, Resp_Body'Length);
         Emit_JSON_Response (Err_Status, Err_Headers, Safe_Len, Next);
         Outcome := Gate_Rejected_Before_Auth;
         return;
      end if;

      Prepare_Session_Lookup
        (Ctx, Headers, PG_Query, Q_Len, Needs_Lookup, Encode_Failed);
      if Encode_Failed then
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_encode_failed", Head_Only, Next, Resp_Body);
         Outcome := Gate_Encode_Error;
         return;
      end if;

      if Needs_Lookup then
         Emit_DB_Query (Session_Lookup_Tag, Q_Len, Next);
         Outcome := Gate_Pending_Session_Lookup;
         return;
      end if;

      Authorize_Request
        (Ctx, False, Head_Only, Authorized,
         Err_Status, Err_Headers, Resp_Body, Err_Body_Len);
      if not Authorized then
         Safe_Len := Natural'Min (Err_Body_Len, Resp_Body'Length);
         Emit_JSON_Response (Err_Status, Err_Headers, Safe_Len, Next);
         Outcome := Gate_Rejected_Auth;
         return;
      end if;

      Dispatch_Authorized
        (Ctx, Head_Only, Next, Resp_Body, PG_Query, Out_Body);
      Outcome := Gate_Authorized;
   end Begin_Auth;

   procedure Complete_Session_Lookup
     (Ctx       : in out Workflow_Context;
      DB_Res    : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Outcome   : out Gate_Outcome;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Has_Valid    : Boolean;
      Authorized   : Boolean;
      Err_Status   : HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers  : HTTP2.HPACK.Field_List;
      Err_Body_Len : Natural;
      Safe_Len     : Natural;
   begin
      if not DB_Res.Succeeded then
         Emit_Error_Response
           (DB_Res.HTTP_Status,
            DB_Res.Error_Code (1 .. DB_Res.Error_Len),
            Head_Only, Next, Resp_Body);
         Outcome := Gate_DB_Error;
         return;
      end if;

      Resolve_Session_Reply (Ctx, PG_Bytes, Has_Valid);
      Authorize_Request
        (Ctx, Has_Valid, Head_Only, Authorized,
         Err_Status, Err_Headers, Resp_Body, Err_Body_Len);
      if not Authorized then
         Safe_Len := Natural'Min (Err_Body_Len, Resp_Body'Length);
         Emit_JSON_Response (Err_Status, Err_Headers, Safe_Len, Next);
         Outcome := Gate_Rejected_Auth;
         return;
      end if;

      Dispatch_Authorized
        (Ctx, Head_Only, Next, Resp_Body, PG_Query, Out_Body);
      Outcome := Gate_Authorized;
   end Complete_Session_Lookup;

end HTTP2_Webserver.Workflow.Auth_Gate;
