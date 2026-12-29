--  Generic SPARK Gold auth-before-workflow wrapper eliminating per-route
--  session lookup boilerplate and formally proving fail-closed auth gating:
--  no protected workflow dispatch can run unless both Run_Before_Auth and
--  Authorize_Request succeed.

with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with PG_Wire.Types;
with HTTP2_Webserver.App;

generic
   type Workflow_Context is private;
   Session_Lookup_Tag : Interfaces.Unsigned_32;

   with function Context_Valid (Ctx : Workflow_Context) return Boolean;
   with function Is_Authorized (Ctx : Workflow_Context) return Boolean;

   with procedure Run_Before_Auth
     (Ctx             : in out Workflow_Context;
      Should_Continue : out Boolean;
      Err_Status      : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural);

   with procedure Prepare_Session_Lookup
     (Ctx           : in out Workflow_Context;
      Headers       : HTTP2.HPACK.Field_List;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len  : out PG_Wire.Types.Byte_Count;
      Needs_Lookup  : out Boolean;
      Encode_Failed : out Boolean);

   with procedure Resolve_Session_Reply
     (Ctx               : in out Workflow_Context;
      PG_Bytes          : PG_Wire.Types.Octet_Array;
      Has_Valid_Session : out Boolean);

   with procedure Authorize_Request
     (Ctx               : in out Workflow_Context;
      Has_Valid_Session : Boolean;
      Head_Only         : Boolean;
      Authorized        : out Boolean;
      Err_Status        : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers       : out HTTP2.HPACK.Field_List;
      Err_Body          : out HTTP2.Types.Octet_Array;
      Err_Body_Len      : out Natural);

   with procedure Dispatch_Authorized
     (Ctx       : in out Workflow_Context;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);
package HTTP2_Webserver.Workflow.Auth_Gate
  with SPARK_Mode => On
is
   type Gate_Outcome is
     (Gate_Rejected_Before_Auth,
      Gate_Pending_Session_Lookup,
      Gate_Encode_Error,
      Gate_DB_Error,
      Gate_Rejected_Auth,
      Gate_Authorized);

   procedure Begin_Auth
     (Ctx       : in out Workflow_Context;
      Headers   : HTTP2.HPACK.Field_List;
      Head_Only : Boolean;
      Outcome   : out Gate_Outcome;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Context_Valid (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post =>
            Context_Valid (Ctx)
            and then
              (if Outcome = Gate_Authorized then
                 Is_Authorized (Ctx)
               elsif Outcome = Gate_Pending_Session_Lookup then
                 Next.Kind = Action_Query_DB
                 and then Next.Query_Tag = Session_Lookup_Tag
               else
                 Next.Kind = Action_Respond
                 and then Next.Resp_Body_Len <= Resp_Body'Length)
            and then
              (if Next.Kind = Action_Respond then
                 Next.Resp_Body_Len <= Resp_Body'Length
                 and then Next.Resp_Headers.Count <=
                            HTTP2.HPACK.Max_Header_Fields);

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
     with Pre  => Context_Valid (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post =>
            Context_Valid (Ctx)
            and then
              (if not DB_Res.Succeeded then
                 Outcome = Gate_DB_Error
                 and then Next.Kind = Action_Respond
                 and then Next.Resp_Body_Len <= Resp_Body'Length)
            and then
              (if Outcome = Gate_Authorized then
                 Is_Authorized (Ctx)
               else
                 Next.Kind = Action_Respond
                 and then Next.Resp_Body_Len <= Resp_Body'Length)
            and then
              (if Next.Kind = Action_Respond then
                 Next.Resp_Body_Len <= Resp_Body'Length
                 and then Next.Resp_Headers.Count <=
                            HTTP2.HPACK.Max_Header_Fields);

end HTTP2_Webserver.Workflow.Auth_Gate;
