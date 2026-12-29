--  Pure SPARK Gold workflow reducer for vault_api:
--    1. Mutable discriminated variant Stream_Context keyed by Workflow_Kind
--       so mutually exclusive workflow payloads share union footprint and
--       every handler only accesses its own variant fields.
--    2. Typed Vault_Workflows.Workflow_Step transitions and exhaustive
--       Step_Tag / Tag_To_Step converters.
--    3. Reusable HTTP2_Webserver.Workflow.Auth_Gate auth-before-workflow
--       wrapper and pure Emit_* action builders.
--    4. Formally proved workflow invariants: auth gating before protected
--       DB/HTTP/Tx actions, transaction rollback on failed queries, and
--       response header/body bounds.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP_Client.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with HTTP2_Router.Pipeline;
with PG_Wire.Types;
with PG_Data.Schema;
with App_Auth.Types;
with App_Session_Management.Types;
with App_Session_Management.Tokens;
with App_Session_Management.Lifecycle;
with One_Time_Code.Types;
with One_Time_Code.Challenges;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Workflow;
with Vault_Handlers;
with Vault_Workflows;

package Vault_Reducer
  with SPARK_Mode => On
is
   use Vault_Workflows;
   use type Interfaces.Unsigned_32;
   use type HTTP2_Webserver.Workflow.Action_Kind;

   type Upstream_Config is record
      Mailpit_Host    : HTTP2_Webserver.Config.Config_String :=
        HTTP2_Webserver.Config.Make_Config_String ("mailpit");
      Mailpit_Port    : HTTP_Client.Types.Port_Number := 8_025;
      Enrichment_Host : HTTP2_Webserver.Config.Config_String :=
        HTTP2_Webserver.Config.Make_Config_String ("vault_enrichment");
      Enrichment_Port : HTTP_Client.Types.Port_Number := 8_080;
   end record;

   Default_Upstream_Config : constant Upstream_Config := (others => <>);

   type Entropy_Bundle is record
      Has_OTP_Entropy     : Boolean := False;
      Id_Entropy          : One_Time_Code.Types.Id_Entropy_Bytes :=
        [others => 0];
      Secret_Entropy      : One_Time_Code.Types.Secret_Entropy_Bytes :=
        [others => 0];
      Has_Session_Entropy : Boolean := False;
      Session_Entropy     : App_Session_Management.Tokens.Entropy_Bytes :=
        [others => 0];
   end record;

   Empty_Entropy : constant Entropy_Bundle := (others => <>);

   type Auth_Session_State is record
      Session_Token     : App_Session_Management.Types.Bounded_Token :=
        App_Session_Management.Types.Empty_Token;
      Session_Rec       : App_Session_Management.Lifecycle.Session_Record :=
        App_Session_Management.Lifecycle.Empty_Session;
      Principal_Subject : App_Auth.Types.Bounded_Subject :=
        App_Auth.Types.Empty_Subject;
      Principal_Grants  : App_Auth.Types.Grant_Set :=
        App_Auth.Types.Empty_Grant_Set;
      Pipeline_Trace    : HTTP2_Router.Pipeline.Execution_Trace;
   end record;

   --  Mutable discriminated Stream_Context keyed by Workflow_Kind.
   type Vault_Context (Kind : Workflow_Kind := Workflow_None) is record
      Step          : Workflow_Step := Step_Idle;
      Match         : HTTP2_Router.Dispatch.Match_Result;
      Head          : HTTP2_Router.Types.Request_Head :=
        HTTP2_Router.Types.Empty_Request_Head;
      Now           : App_Session_Management.Types.Timestamp_Seconds := 0;
      Auth_Verified : Boolean := False;
      case Kind is
         when Workflow_None =>
            null;
         when Workflow_Schema_Validate =>
            Schema_Batch : PG_Data.Schema.Schema_Batch_Validator;
         when Workflow_OTP_Request =>
            OTP_Req_Email     : Vault_Handlers.Email_Strings.Bounded_String :=
              Vault_Handlers.Email_Strings.Empty_String;
            OTP_Req_Raw_Code  : One_Time_Code.Types.Bounded_Secret :=
              One_Time_Code.Types.Empty_Secret;
            OTP_Req_Challenge : One_Time_Code.Challenges.Challenge_Record :=
              One_Time_Code.Challenges.Empty_Challenge;
         when Workflow_OTP_Verify =>
            OTP_Ver_Email     : Vault_Handlers.Email_Strings.Bounded_String :=
              Vault_Handlers.Email_Strings.Empty_String;
            OTP_Ver_Code      : Vault_Handlers.Code_Strings.Bounded_String :=
              Vault_Handlers.Code_Strings.Empty_String;
            OTP_Ver_Challenge : One_Time_Code.Challenges.Challenge_Record :=
              One_Time_Code.Challenges.Empty_Challenge;
            OTP_Ver_Status    : One_Time_Code.Types.OTP_Status :=
              One_Time_Code.Types.Status_OK;
            OTP_Session_Token : App_Session_Management.Types.Bounded_Token :=
              App_Session_Management.Types.Empty_Token;
            OTP_Session_Rec   :
              App_Session_Management.Lifecycle.Session_Record :=
                App_Session_Management.Lifecycle.Empty_Session;
         when Workflow_Me =>
            Me_Auth : Auth_Session_State;
         when Workflow_Logout =>
            Logout_Auth : Auth_Session_State;
         when Workflow_Admin_Audit =>
            Admin_Auth : Auth_Session_State;
         when Workflow_Create_Item =>
            Create_Auth : Auth_Session_State;
            Item_Req    : Vault_Handlers.Create_Item_DTO :=
              Vault_Handlers.Default_Create_Item;
            Enrich_Res  : Vault_Handlers.Enrich_Result_DTO :=
              Vault_Handlers.Default_Enrich_Result;
         when Workflow_Get_Item =>
            Get_Auth : Auth_Session_State;
         when Workflow_List_Items =>
            List_Auth      : Auth_Session_State;
            Query_Min_Risk : Interfaces.Integer_32 := 0;
            Query_Limit    : Interfaces.Integer_64 := 20;
         when Workflow_Batch_Items =>
            Batch_Auth      : Auth_Session_State;
            Batch_Req       : Vault_Handlers.Batch_Items_DTO :=
              Vault_Handlers.Default_Batch_Items;
            Batch_First_ID  : Interfaces.Integer_64 := 0;
            Batch_Second_ID : Interfaces.Integer_64 := 0;
            Batch_In_Tx     : Boolean := False;
      end case;
   end record;

   Empty_Vault_Context : constant Vault_Context :=
     (Kind => Workflow_None, others => <>);

   function Context_Invariant (Ctx : Vault_Context) return Boolean is
     ((if Is_Protected_Step (Ctx.Step) then Ctx.Auth_Verified)
      and then
        (if Ctx.Kind = Workflow_None then
           Ctx.Step = Step_Idle or else Ctx.Step = Step_Done)
      and then
        (if Ctx.Kind = Workflow_Schema_Validate
           and then Ctx.Step = Step_Schema_Validate
         then
           PG_Data.Schema.Batch_Valid (Ctx.Schema_Batch)
           and then not Ctx.Schema_Batch.Completed)
      and then
        (if Ctx.Kind = Workflow_OTP_Verify
           and then Ctx.Step = Step_Session_Insert
         then
           App_Session_Management.Lifecycle.Session_Invariant
             (Ctx.OTP_Session_Rec))
      and then
        (if Ctx.Step in Step_Tx_Insert_1 | Step_Tx_Insert_2
                      | Step_Tx_Commit | Step_Tx_Rollback
         then
           Ctx.Kind = Workflow_Batch_Items
           and then Ctx.Auth_Verified
           and then Ctx.Batch_In_Tx));

   type Reducer_Event (Kind : Workflow_Event_Kind := Event_Request) is record
      case Kind is
         when Event_None =>
            null;
         when Event_Request =>
            Match           : HTTP2_Router.Dispatch.Match_Result;
            Head            : HTTP2_Router.Types.Request_Head :=
              HTTP2_Router.Types.Empty_Request_Head;
            Body_Overflowed : Boolean := False;
            Now             :
              App_Session_Management.Types.Timestamp_Seconds := 0;
            Req_Entropy     : Entropy_Bundle := Empty_Entropy;
         when Event_DB_Reply =>
            Query_Tag  : Interfaces.Unsigned_32 := 0;
            DB_Res     : HTTP2_Webserver.Workflow.DB_Outcome;
            DB_Head    : Boolean := False;
            DB_Entropy : Entropy_Bundle := Empty_Entropy;
         when Event_HTTP_Reply =>
            Request_Tag : Interfaces.Unsigned_32 := 0;
            HTTP_Res    : HTTP2_Webserver.Workflow.HTTP_Outcome;
            HTTP_Head   : Boolean := False;
      end case;
   end record;

   procedure Step
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      PG_Bytes    : PG_Wire.Types.Octet_Array;
      Ctx         : in out Vault_Context;
      Next        : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
     with Pre  =>
            not Ctx'Constrained
            and then Context_Invariant (Ctx)
            and then Resp_Body'Length >=
                       HTTP2_Webserver.App.Max_JSON_Resp_Bytes
            and then PG_Query'Length >=
                       HTTP2_Webserver.Config.Max_DB_Query_Bytes
            and then Out_Body'Length >=
                       HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes,
          Post =>
            Context_Invariant (Ctx)
            and then
              (if Ctx.Kind /= Workflow_None
                 and then Workflow_Requires_Auth (Ctx.Kind)
                 and then not Ctx.Auth_Verified
               then
                 Next.Kind = HTTP2_Webserver.Workflow.Action_Respond
                 or else
                   (Next.Kind = HTTP2_Webserver.Workflow.Action_Query_DB
                    and then Next.Query_Tag = Step_Tag (Step_Session_Lookup)))
            and then
              (if Next.Kind in HTTP2_Webserver.Workflow.Tx_Action_Kind then
                 Ctx.Auth_Verified)
            and then
              (if Event.Kind = Event_DB_Reply
                 and then Ctx'Old.Kind = Workflow_Batch_Items
                 and then Ctx'Old.Step in Step_Tx_Insert_1 | Step_Tx_Insert_2
                 and then Event.Query_Tag = Step_Tag (Ctx'Old.Step)
                 and then Event.DB_Res.Succeeded
                 and then Event.DB_Res.Tx_Failed
               then
                 Next.Kind = HTTP2_Webserver.Workflow.Action_Tx_Rollback
                 and then Next.Query_Tag = Step_Tag (Step_Tx_Rollback)
                 and then Ctx.Step = Step_Tx_Rollback)
            and then
              (if Next.Kind = HTTP2_Webserver.Workflow.Action_Respond then
                 Next.Resp_Body_Len <= Resp_Body'Length
                 and then Next.Resp_Headers.Count <=
                            HTTP2.HPACK.Max_Header_Fields);

end Vault_Reducer;
