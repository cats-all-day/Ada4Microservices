--  Pure SPARK Gold workflow reducer implementation for vault_api.

with HTTP2_Router.Auth;
with HTTP2_Router.Params;
with PG_Data.Types;
with App_Auth.Principal;
with App_Session_Management.Cookies;
with App_Session_Management_PG.Store;
with One_Time_Code_PG.Store;
with HTTP2_Webserver.Workflow.Auth_Gate;
with Vault_Auth;
with Vault_Schema;

package body Vault_Reducer
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Workflow;
   use type Interfaces.Integer_64;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Pipeline.Pipeline_Phase;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type App_Session_Management.Types.Session_Status;
   use type One_Time_Code.Types.OTP_Status;

   subtype Precheck_Body_Len_Type is Natural range 0 .. 512;

   type Gate_State is record
      Ctx               : Vault_Context := Empty_Vault_Context;
      Cfg               : Upstream_Config := Default_Upstream_Config;
      Precheck_OK       : Boolean := True;
      Precheck_Status   : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_200_OK;
      Precheck_Headers  : HTTP2.HPACK.Field_List :=
        HTTP2.HPACK.Empty_Field_List;
      Precheck_Body     : HTTP2.Types.Octet_Array (1 .. 512) := [others => 0];
      Precheck_Body_Len : Precheck_Body_Len_Type := 0;
   end record;

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String;

   function Secret_To_String
     (S : One_Time_Code.Types.Bounded_Secret) return String
     with Post => Secret_To_String'Result'Length = S.Length;

   function Get_Auth_State (Ctx : Vault_Context) return Auth_Session_State
     with Pre => Workflow_Requires_Auth (Ctx.Kind);

   procedure Set_Auth_State
     (Ctx : in out Vault_Context;
      S   : Auth_Session_State)
     with Pre  => Workflow_Requires_Auth (Ctx.Kind)
                  and then Context_Invariant (Ctx),
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Ctx'Old.Kind
                  and then Ctx.Step = Ctx'Old.Step
                  and then Ctx.Auth_Verified = Ctx'Old.Auth_Verified
                  and then
                    (if Ctx.Kind = Workflow_Batch_Items then
                       Ctx.Batch_In_Tx = Ctx'Old.Batch_In_Tx);

   function Gate_Context_Valid (State : Gate_State) return Boolean is
     (Context_Invariant (State.Ctx));

   function Gate_Is_Authorized (State : Gate_State) return Boolean is
     (State.Ctx.Auth_Verified);

   procedure Gate_Run_Before_Auth
     (State           : in out Gate_State;
      Should_Continue : out Boolean;
      Err_Status      : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural)
     with Pre  => Context_Invariant (State.Ctx),
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = State.Ctx'Old.Kind
                  and then State.Ctx.Auth_Verified =
                             State.Ctx'Old.Auth_Verified
                  and then Err_Body_Len <= Err_Body'Length
                  and then Err_Headers.Count <=
                             HTTP2.HPACK.Max_Header_Fields;

   procedure Gate_Prepare_Session_Lookup
     (State         : in out Gate_State;
      Headers       : HTTP2.HPACK.Field_List;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len  : out PG_Wire.Types.Byte_Count;
      Needs_Lookup  : out Boolean;
      Encode_Failed : out Boolean)
     with Pre  => Context_Invariant (State.Ctx),
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = State.Ctx'Old.Kind
                  and then State.Ctx.Auth_Verified =
                             State.Ctx'Old.Auth_Verified;

   procedure Gate_Resolve_Session_Reply
     (State             : in out Gate_State;
      PG_Bytes          : PG_Wire.Types.Octet_Array;
      Has_Valid_Session : out Boolean)
     with Pre  => Context_Invariant (State.Ctx),
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = State.Ctx'Old.Kind
                  and then State.Ctx.Auth_Verified =
                             State.Ctx'Old.Auth_Verified;

   procedure Gate_Authorize_Request
     (State             : in out Gate_State;
      Has_Valid_Session : Boolean;
      Head_Only         : Boolean;
      Authorized        : out Boolean;
      Err_Status        : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers       : out HTTP2.HPACK.Field_List;
      Err_Body          : out HTTP2.Types.Octet_Array;
      Err_Body_Len      : out Natural)
     with Pre  => Context_Invariant (State.Ctx),
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = State.Ctx'Old.Kind
                  and then
                    (if Authorized then State.Ctx.Auth_Verified
                     else not State.Ctx.Auth_Verified
                          and then State.Ctx.Step = Step_Done)
                  and then Err_Body_Len <= Err_Body'Length
                  and then Err_Headers.Count <=
                             HTTP2.HPACK.Max_Header_Fields;

   procedure Dispatch_Auth_List_Items
     (State     : in out Gate_State;
      Auth_St   : Auth_Session_State;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => State.Ctx.Kind = Workflow_List_Items
                  and then State.Ctx.Auth_Verified
                  and then Context_Invariant (State.Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = Workflow_List_Items
                  and then State.Ctx.Auth_Verified
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Gate_Dispatch_Authorized
     (State     : in out Gate_State;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Context_Invariant (State.Ctx),
          Post => Context_Invariant (State.Ctx)
                  and then State.Ctx.Kind = State.Ctx'Old.Kind
                  and then State.Ctx.Auth_Verified =
                             State.Ctx'Old.Auth_Verified
                  and then
                    (if State.Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (State.Ctx.Kind)
                       and then not State.Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond)
                  and then
                    (if Next.Kind in Tx_Action_Kind then
                       State.Ctx.Auth_Verified)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   package Vault_Auth_Gate is new HTTP2_Webserver.Workflow.Auth_Gate
     (Workflow_Context       => Gate_State,
      Session_Lookup_Tag     => Step_Tag (Step_Session_Lookup),
      Context_Valid          => Gate_Context_Valid,
      Is_Authorized          => Gate_Is_Authorized,
      Run_Before_Auth        => Gate_Run_Before_Auth,
      Prepare_Session_Lookup => Gate_Prepare_Session_Lookup,
      Resolve_Session_Reply  => Gate_Resolve_Session_Reply,
      Authorize_Request      => Gate_Authorize_Request,
      Dispatch_Authorized    => Gate_Dispatch_Authorized);

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String
   is
      Res : String (1 .. S.Length) := [others => ' '];
   begin
      for I in 1 .. S.Length loop
         Res (I) := Character'Val (S.Data (I));
      end loop;
      return Res;
   end Subject_To_String;

   function Secret_To_String
     (S : One_Time_Code.Types.Bounded_Secret) return String
   is
      Res : String (1 .. S.Length) := [others => ' '];
   begin
      for I in 1 .. S.Length loop
         Res (I) := Character'Val (S.Data (I));
      end loop;
      return Res;
   end Secret_To_String;

   function Get_Auth_State (Ctx : Vault_Context) return Auth_Session_State is
   begin
      case Ctx.Kind is
         when Workflow_Me =>
            return Ctx.Me_Auth;
         when Workflow_Logout =>
            return Ctx.Logout_Auth;
         when Workflow_Admin_Audit =>
            return Ctx.Admin_Auth;
         when Workflow_Create_Item =>
            return Ctx.Create_Auth;
         when Workflow_Get_Item =>
            return Ctx.Get_Auth;
         when Workflow_List_Items =>
            return Ctx.List_Auth;
         when Workflow_Batch_Items =>
            return Ctx.Batch_Auth;
         when Workflow_None | Workflow_Schema_Validate
            | Workflow_OTP_Request | Workflow_OTP_Verify =>
            declare
               Empty : Auth_Session_State;
            begin
               return Empty;
            end;
      end case;
   end Get_Auth_State;

   procedure Set_Auth_State
     (Ctx : in out Vault_Context;
      S   : Auth_Session_State)
   is
   begin
      case Ctx.Kind is
         when Workflow_Me =>
            Ctx.Me_Auth := S;
         when Workflow_Logout =>
            Ctx.Logout_Auth := S;
         when Workflow_Admin_Audit =>
            Ctx.Admin_Auth := S;
         when Workflow_Create_Item =>
            Ctx.Create_Auth := S;
         when Workflow_Get_Item =>
            Ctx.Get_Auth := S;
         when Workflow_List_Items =>
            Ctx.List_Auth := S;
         when Workflow_Batch_Items =>
            Ctx.Batch_Auth := S;
         when Workflow_None | Workflow_Schema_Validate
            | Workflow_OTP_Request | Workflow_OTP_Verify =>
            null;
      end case;
   end Set_Auth_State;

   procedure Gate_Run_Before_Auth
     (State           : in out Gate_State;
      Should_Continue : out Boolean;
      Err_Status      : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural)
   is
      Pipe_Ctx : Vault_Auth.Pipeline_Context :=
        Vault_Auth.Empty_Pipeline_Context;
      Auth_St  : Auth_Session_State;
      Copy_Len : Natural;
   begin
      Err_Status   := State.Precheck_Status;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      if not Workflow_Requires_Auth (State.Ctx.Kind) then
         Should_Continue := False;
         return;
      end if;

      Auth_St                   := Get_Auth_State (State.Ctx);
      Pipe_Ctx.Item_Precheck_OK := State.Precheck_OK;
      Pipe_Ctx.Precheck_Status  := State.Precheck_Status;
      Vault_Auth.Demo_Pipeline.Execute_Before_Auth
        (Pipeline        => State.Ctx.Match.Pipeline,
         Ctx             => Pipe_Ctx,
         Trace           => Auth_St.Pipeline_Trace,
         Should_Continue => Should_Continue);
      pragma Unreferenced (Pipe_Ctx);
      Set_Auth_State (State.Ctx, Auth_St);

      if not Should_Continue then
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Step := Step_Done;
         Err_Status     := State.Precheck_Status;
         Err_Headers    := State.Precheck_Headers;
         Copy_Len       :=
           Natural'Min (State.Precheck_Body_Len, Err_Body'Length);
         Err_Body_Len   := Copy_Len;
         if Copy_Len > 0 then
            for I in 1 .. Copy_Len loop
               pragma Loop_Invariant (I in 1 .. Copy_Len);
               Err_Body (Err_Body'First + I - 1) := State.Precheck_Body (I);
            end loop;
         end if;
      end if;
   end Gate_Run_Before_Auth;

   procedure Gate_Prepare_Session_Lookup
     (State         : in out Gate_State;
      Headers       : HTTP2.HPACK.Field_List;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len  : out PG_Wire.Types.Byte_Count;
      Needs_Lookup  : out Boolean;
      Encode_Failed : out Boolean)
   is
      Cookie_Cfg : constant App_Session_Management.Cookies.Cookie_Config :=
        Vault_Auth.Demo_Cookie_Config;
      Auth_St    : Auth_Session_State;
      C_Stat     : App_Session_Management.Types.Session_Status;
      Hash       : App_Session_Management.Types.Token_Hash;
      D_Stat     : PG_Data.Types.Data_Status;
   begin
      PG_Query_Len  := 0;
      Needs_Lookup  := False;
      Encode_Failed := False;

      if not Workflow_Requires_Auth (State.Ctx.Kind) then
         return;
      end if;

      Auth_St := Get_Auth_State (State.Ctx);
      App_Session_Management.Cookies.Extract_Session_Cookie_From_Headers
        (Fields      => Headers,
         Target_Name => Cookie_Cfg.Name,
         Token       => Auth_St.Session_Token,
         Status      => C_Stat);
      Set_Auth_State (State.Ctx, Auth_St);

      if C_Stat /= App_Session_Management.Types.Status_OK
        or else not App_Session_Management.Tokens.Is_Valid_Token
                      (Auth_St.Session_Token)
      then
         return;
      end if;

      App_Session_Management.Tokens.Hash_Token
        (Auth_St.Session_Token, Hash, C_Stat);
      if C_Stat /= App_Session_Management.Types.Status_OK then
         return;
      end if;

      App_Session_Management_PG.Store.PG_Session_Repository.Encode_Find_By_Id
        (Hash, PG_Query, PG_Query_Len, D_Stat);
      if D_Stat /= PG_Data.Types.Data_OK then
         Encode_Failed := True;
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Step := Step_Done;
         pragma Assert (not Is_Protected_Step (State.Ctx.Step));
         return;
      end if;

      if State.Ctx.Kind = Workflow_Batch_Items then
         State.Ctx.Batch_In_Tx := False;
      end if;
      State.Ctx.Step := Step_Session_Lookup;
      pragma Assert (not Is_Protected_Step (State.Ctx.Step));
      Needs_Lookup   := True;
   end Gate_Prepare_Session_Lookup;

   procedure Gate_Resolve_Session_Reply
     (State             : in out Gate_State;
      PG_Bytes          : PG_Wire.Types.Octet_Array;
      Has_Valid_Session : out Boolean)
   is
      Auth_St  : Auth_Session_State;
      Res      : App_Session_Management_PG.Store.PG_Session_Repository.
                   Entity_Result;
      Consumed : PG_Wire.Types.Byte_Count;
      Updated  : App_Session_Management.Lifecycle.Session_Record;
      Persist  : Boolean;
      Val_Stat : App_Session_Management.Types.Session_Status;
   begin
      Has_Valid_Session := False;
      if not Workflow_Requires_Auth (State.Ctx.Kind) then
         return;
      end if;

      Auth_St := Get_Auth_State (State.Ctx);
      App_Session_Management_PG.Store.PG_Session_Repository.
        Decode_Find_By_Id_Response (PG_Bytes, Res, Consumed);
      pragma Unreferenced (Consumed);
      if Res.Outcome = PG_Data.Types.Outcome_OK then
         App_Session_Management.Lifecycle.Validate_Session
           (Session         => Res.Entity,
            Presented_Token => Auth_St.Session_Token,
            Now             => State.Ctx.Now,
            Policy          => Vault_Auth.Demo_Session_Policy,
            Updated         => Updated,
            Needs_Persist   => Persist,
            Status          => Val_Stat);
         pragma Unreferenced (Persist);
         if Val_Stat = App_Session_Management.Types.Status_OK then
            Has_Valid_Session   := True;
            Auth_St.Session_Rec := Updated;
            Set_Auth_State (State.Ctx, Auth_St);
         end if;
      end if;
   end Gate_Resolve_Session_Reply;

   procedure Gate_Authorize_Request
     (State             : in out Gate_State;
      Has_Valid_Session : Boolean;
      Head_Only         : Boolean;
      Authorized        : out Boolean;
      Err_Status        : out HTTP2_Router.Types.HTTP_Status_Code;
      Err_Headers       : out HTTP2.HPACK.Field_List;
      Err_Body          : out HTTP2.Types.Octet_Array;
      Err_Body_Len      : out Natural)
   is
      Auth_St   : Auth_Session_State;
      Pipe_Ctx  : Vault_Auth.Pipeline_Context :=
        Vault_Auth.Empty_Pipeline_Context;
      Principal : App_Auth.Principal.Authenticated_Principal;
      Trace     : HTTP2_Router.Pipeline.Execution_Trace;
   begin
      Authorized   := False;
      Err_Status   := HTTP2_Router.Types.Status_401_Unauthorized;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      if not Workflow_Requires_Auth (State.Ctx.Kind) then
         State.Ctx.Auth_Verified := False;
         State.Ctx.Step          := Step_Done;
         return;
      end if;

      Auth_St                    := Get_Auth_State (State.Ctx);
      Pipe_Ctx.Has_Valid_Session := Has_Valid_Session;
      Pipe_Ctx.Session           := Auth_St.Session_Rec;
      Pipe_Ctx.Now               := State.Ctx.Now;
      Pipe_Ctx.Item_Precheck_OK  := State.Precheck_OK;
      Pipe_Ctx.Precheck_Status   := State.Precheck_Status;

      Trace := Auth_St.Pipeline_Trace;
      if Trace.Stopped_Phase /= HTTP2_Router.Pipeline.Phase_None
        or else Trace.Before_Steps_Ran /=
                  State.Ctx.Match.Pipeline.Before_Auth.Count
        or else Trace.Auth_Lookup_Ran
        or else Trace.During_Auth_Ran
        or else Trace.After_Steps_Ran /= 0
        or else Trace.Handler_Ran
        or else Trace.Completed
      then
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Auth_Verified := False;
         State.Ctx.Step          := Step_Done;
         if Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP2_Router.Types.Status_401_Unauthorized,
               "pipeline_state_invalid", Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
         end if;
         return;
      end if;

      Vault_Auth.Demo_Pipeline.Resume_From_Auth
        (Pipeline  => State.Ctx.Match.Pipeline,
         Handler   => State.Ctx.Match.Handler,
         Ctx       => Pipe_Ctx,
         Principal => Principal,
         Trace     => Trace);

      Auth_St.Pipeline_Trace    := Trace;
      Auth_St.Principal_Subject := Pipe_Ctx.Principal_Subject;
      Auth_St.Principal_Grants  := Pipe_Ctx.Principal_Grants;
      Set_Auth_State (State.Ctx, Auth_St);

      if Trace.Stopped_Phase = HTTP2_Router.Pipeline.Phase_During_Auth then
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Auth_Verified := False;
         State.Ctx.Step          := Step_Done;
         Err_Status              := Trace.During_Auth_Decision.HTTP_Status;
         if Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            HTTP2_Router.Auth.Build_Auth_Error_Response
              (Decision => Trace.During_Auth_Decision,
               Method   => State.Ctx.Head.Method,
               Headers  => Err_Headers,
               Body_Buf => Err_Body,
               Body_Len => Err_Body_Len);
         end if;
         return;
      end if;

      if not Trace.Completed
        or else not App_Auth.Principal.Is_Authenticated (Principal)
      then
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Auth_Verified := False;
         State.Ctx.Step          := Step_Done;
         Err_Status              :=
           (if not Trace.Completed then Trace.Final_Status
            else HTTP2_Router.Types.Status_401_Unauthorized);
         if Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            HTTP2_Webserver.App.Build_Service_Error_Response
              (Err_Status, "pipeline_rejected", Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
         end if;
         return;
      end if;

      State.Ctx.Auth_Verified := True;
      Authorized              := True;
   end Gate_Authorize_Request;

   procedure Dispatch_Auth_List_Items
     (State     : in out Gate_State;
      Auth_St   : Auth_Session_State;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      QP     : HTTP2_Router.Params.Query_Params;
      Trunc  : Boolean;
      Val_64 : Interfaces.Integer_64;
      Found  : Boolean;
      Valid  : Boolean;
      D_Stat : PG_Data.Types.Data_Status;
      Q_Len  : PG_Wire.Types.Byte_Count;
   begin
      Resp_Body                := [others => 0];
      State.Ctx.Query_Min_Risk := 0;
      State.Ctx.Query_Limit    := 20;
      HTTP2_Router.Params.Parse_Request_Query (State.Ctx.Head, QP, Trunc);
      pragma Unreferenced (Trunc);
      HTTP2_Router.Params.Find_Query_Int64
        (QP, "min_risk", Val_64, Found, Valid);
      if Found then
         if not Valid or else Val_64 < 0 or else Val_64 > 1_000 then
            State.Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_400_Bad_Request,
               "invalid_min_risk", Head_Only, Next, Resp_Body);
            return;
         end if;
         State.Ctx.Query_Min_Risk := Interfaces.Integer_32 (Val_64);
      end if;
      HTTP2_Router.Params.Find_Query_Int64
        (QP, "limit", Val_64, Found, Valid);
      if Found then
         if not Valid or else Val_64 < 1 or else Val_64 > 100 then
            State.Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_400_Bad_Request,
               "invalid_limit", Head_Only, Next, Resp_Body);
            return;
         end if;
         State.Ctx.Query_Limit := Val_64;
      end if;
      Vault_Schema.Encode_Count_Items_Filtered
        (Subject_To_String (Auth_St.Principal_Subject),
         State.Ctx.Query_Min_Risk, PG_Query, Q_Len, D_Stat);
      if D_Stat /= PG_Data.Types.Data_OK then
         State.Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_encode_failed", Head_Only, Next, Resp_Body);
         return;
      end if;
      State.Ctx.Step := Step_Items_List;
      Emit_DB_Query (Step_Tag (Step_Items_List), Q_Len, Next);
   end Dispatch_Auth_List_Items;

   procedure Gate_Dispatch_Authorized
     (State     : in out Gate_State;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Auth_St  : Auth_Session_State;
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Revoked  : App_Session_Management.Lifecycle.Session_Record;
      Rev_Stat : App_Session_Management.Types.Session_Status;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
      Out_Req  : HTTP_Client.Types.Request_Spec;
      Out_Len  : Natural;
      OK       : Boolean;
   begin
      Resp_Body := [others => 0];

      if not State.Ctx.Auth_Verified
        or else not Workflow_Requires_Auth (State.Ctx.Kind)
        or else Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes
        or else PG_Query'Length < HTTP2_Webserver.Config.Max_DB_Query_Bytes
        or else Out_Body'Length <
                  HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
      then
         if State.Ctx.Kind = Workflow_Batch_Items then
            State.Ctx.Batch_In_Tx := False;
         end if;
         State.Ctx.Step := Step_Done;
         if Resp_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "dispatch_precondition_failed", Head_Only, Next, Resp_Body);
         else
            Emit_JSON_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               HTTP2.HPACK.Empty_Field_List, 0, Next);
         end if;
         return;
      end if;

      pragma Assert (State.Ctx.Auth_Verified);
      Auth_St := Get_Auth_State (State.Ctx);

      case State.Ctx.Kind is
         when Workflow_Me =>
            State.Ctx.Step := Step_Done;
            Vault_Handlers.Write_Me_Response
              (Auth_St.Principal_Subject, Auth_St.Principal_Grants,
               State.Ctx.Head.Query, Head_Only,
               Hdrs, Resp_Body, Body_Len, Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);

         when Workflow_Logout =>
            App_Session_Management.Lifecycle.Revoke_Session
              (Auth_St.Session_Rec, State.Ctx.Now, Revoked, Rev_Stat);
            if Rev_Stat /= App_Session_Management.Types.Status_OK then
               State.Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_revoke_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            App_Session_Management_PG.Store.PG_Session_Repository.Encode_Update
              (Revoked.Token_Hash, Revoked, PG_Query, Q_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               State.Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            State.Ctx.Step := Step_Session_Revoke;
            Emit_DB_Query (Step_Tag (Step_Session_Revoke), Q_Len, Next);

         when Workflow_Admin_Audit =>
            Vault_Schema.Encode_Count_Vault_Items (PG_Query, Q_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               State.Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            State.Ctx.Step := Step_Admin_Count;
            Emit_DB_Query (Step_Tag (Step_Admin_Count), Q_Len, Next);

         when Workflow_Create_Item =>
            Vault_Handlers.Build_Enrichment_Request
              (Enrich_Host  =>
                 HTTP2_Webserver.Config.To_String (State.Cfg.Enrichment_Host),
               Enrich_Port  => State.Cfg.Enrichment_Port,
               Subject      => Auth_St.Principal_Subject,
               Item         => State.Ctx.Item_Req,
               Out_Req      => Out_Req,
               Out_Body     => Out_Body,
               Out_Body_Len => Out_Len,
               OK           => OK);
            if not OK then
               State.Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "enrich_request_build_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            State.Ctx.Step := Step_Enrich_HTTP;
            Emit_HTTP_JSON
              (Request_Tag  => Step_Tag (Step_Enrich_HTTP),
               Out_Req      => Out_Req,
               Out_Body_Len => Out_Len,
               Proto_Pref   => Force_HTTP_2,
               Timeout_Ms   => 3_000,
               Next         => Next);

         when Workflow_Get_Item =>
            declare
               Item_ID : Interfaces.Integer_64;
               Found   : Boolean;
               Valid   : Boolean;
            begin
               HTTP2_Router.Params.Parse_Path_Param_Int64
                 (State.Ctx.Match.Params, "id", Item_ID, Found, Valid);
               if not Found or else not Valid or else Item_ID <= 0 then
                  State.Ctx.Step := Step_Done;
                  Emit_Error_Response
                    (HTTP2_Router.Types.Status_400_Bad_Request,
                     "invalid_item_id", Head_Only, Next, Resp_Body);
                  return;
               end if;
               Vault_Schema.Encode_Find_Vault_Item_By_ID
                 (Item_ID, PG_Query, Q_Len, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  State.Ctx.Step := Step_Done;
                  Emit_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only, Next, Resp_Body);
                  return;
               end if;
               State.Ctx.Step := Step_Item_Get;
               Emit_DB_Query (Step_Tag (Step_Item_Get), Q_Len, Next);
            end;

         when Workflow_List_Items =>
            Dispatch_Auth_List_Items
              (State, Auth_St, Head_Only, Next, Resp_Body, PG_Query);

         when Workflow_Batch_Items =>
            State.Ctx.Batch_In_Tx := False;
            State.Ctx.Step        := Step_Tx_Begin;
            Emit_Tx_Step
              (Action_Tx_Begin, Step_Tag (Step_Tx_Begin), 0, Next);

         when Workflow_None | Workflow_Schema_Validate
            | Workflow_OTP_Request | Workflow_OTP_Verify =>
            State.Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_404_Not_Found,
               "not_found", Head_Only, Next, Resp_Body);
      end case;
   end Gate_Dispatch_Authorized;

   procedure Handle_Req_Schema
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_Request
                  and then not Ctx'Constrained
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_Schema_Validate
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_Req_Schema
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      D_Stat : PG_Data.Types.Data_Status;
      Q_Len  : PG_Wire.Types.Byte_Count;
   begin
      Resp_Body := [others => 0];
      Ctx :=
        (Kind          => Workflow_Schema_Validate,
         Step          => Step_Idle,
         Match         => Event.Match,
         Head          => Event.Head,
         Now           => Event.Now,
         Auth_Verified => False,
         others        => <>);
      PG_Data.Schema.Start_Batch
        (Ctx.Schema_Batch, Vault_Schema.Build_Demo_Expected_Schema);
      PG_Data.Schema.Encode_Current_Table
        (Ctx.Schema_Batch, PG_Query, Q_Len, D_Stat);
      if D_Stat = PG_Data.Types.Data_OK then
         Ctx.Step := Step_Schema_Validate;
         Emit_DB_Query (Step_Tag (Step_Schema_Validate), Q_Len, Next);
      else
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "schema_encode_failed", Head_Only, Next, Resp_Body);
      end if;
   end Handle_Req_Schema;

   procedure Handle_Req_OTP_Request
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_Request
                  and then not Ctx'Constrained
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Request
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_Req_OTP_Request
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      DTO      : Vault_Handlers.OTP_Request_DTO;
      Subj     : One_Time_Code.Types.Bounded_Subject;
      OTP_Stat : One_Time_Code.Types.OTP_Status;
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
      OK       : Boolean;
   begin
      Ctx :=
        (Kind          => Workflow_OTP_Request,
         Step          => Step_Idle,
         Match         => Event.Match,
         Head          => Event.Head,
         Now           => Event.Now,
         Auth_Verified => False,
         others        => <>);
      Vault_Handlers.Parse_OTP_Request
        (Event.Head, In_Bytes, Event.Body_Overflowed, DTO, OK,
         Hdrs, Resp_Body, Body_Len, Status);
      if not OK then
         Ctx.Step := Step_Done;
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         return;
      end if;
      if not Event.Req_Entropy.Has_OTP_Entropy then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "entropy_failed", Head_Only, Next, Resp_Body);
         return;
      end if;
      Subj := One_Time_Code.Types.Make_Subject
        (Vault_Handlers.Email_Strings.To_String (DTO.Email));
      One_Time_Code.Challenges.Create_Challenge
        (Id_Entropy     => Event.Req_Entropy.Id_Entropy,
         Secret_Entropy => Event.Req_Entropy.Secret_Entropy,
         Subject        => Subj,
         Kind           => One_Time_Code.Types.Kind_Numeric_OTP,
         Now            => Ctx.Now,
         Policy         => Vault_Auth.Demo_OTP_Policy,
         Challenge      => Ctx.OTP_Req_Challenge,
         Raw_Secret     => Ctx.OTP_Req_Raw_Code,
         Status         => OTP_Stat);
      if OTP_Stat /= One_Time_Code.Types.Status_OK then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "otp_create_failed", Head_Only, Next, Resp_Body);
         return;
      end if;
      Ctx.OTP_Req_Email := DTO.Email;
      One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Insert
        (Ctx.OTP_Req_Challenge, PG_Query, Q_Len, D_Stat);
      if D_Stat /= PG_Data.Types.Data_OK then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_encode_failed", Head_Only, Next, Resp_Body);
         return;
      end if;
      Ctx.Step := Step_OTP_Insert;
      Emit_DB_Query (Step_Tag (Step_OTP_Insert), Q_Len, Next);
   end Handle_Req_OTP_Request;

   procedure Handle_Req_OTP_Verify
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_Request
                  and then not Ctx'Constrained
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Verify
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_Req_OTP_Verify
     (Event     : Reducer_Event;
      Head_Only : Boolean;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      DTO      : Vault_Handlers.OTP_Verify_DTO;
      Subj     : One_Time_Code.Types.Bounded_Subject;
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
      OK       : Boolean;
   begin
      Ctx :=
        (Kind          => Workflow_OTP_Verify,
         Step          => Step_Idle,
         Match         => Event.Match,
         Head          => Event.Head,
         Now           => Event.Now,
         Auth_Verified => False,
         others        => <>);
      Vault_Handlers.Parse_OTP_Verify
        (Event.Head, In_Bytes, Event.Body_Overflowed, DTO, OK,
         Hdrs, Resp_Body, Body_Len, Status);
      if not OK then
         Ctx.Step := Step_Done;
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         return;
      end if;
      Ctx.OTP_Ver_Email := DTO.Email;
      Ctx.OTP_Ver_Code  := DTO.Code;
      Subj := One_Time_Code.Types.Make_Subject
        (Vault_Handlers.Email_Strings.To_String (DTO.Email));
      if not One_Time_Code.Types.Is_Valid_Subject (Subj) then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_400_Bad_Request,
            "invalid_email", Head_Only, Next, Resp_Body);
         return;
      end if;
      One_Time_Code_PG.Store.Encode_Find_Latest_By_Subject
        (Subj, PG_Query, Q_Len, D_Stat);
      if D_Stat /= PG_Data.Types.Data_OK then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_encode_failed", Head_Only, Next, Resp_Body);
         return;
      end if;
      Ctx.Step := Step_OTP_Lookup;
      Emit_DB_Query (Step_Tag (Step_OTP_Lookup), Q_Len, Next);
   end Handle_Req_OTP_Verify;

   procedure Init_Auth_Gate_State
     (Cfg      : Upstream_Config;
      Event    : Reducer_Event;
      In_Bytes : HTTP2.Types.Octet_Array;
      GS       : out Gate_State;
      Matched  : out Boolean)
     with Pre  => Event.Kind = Event_Request,
          Post => Context_Invariant (GS.Ctx)
                  and then
                    (if Matched then
                       Workflow_Requires_Auth (GS.Ctx.Kind)
                       and then not GS.Ctx.Auth_Verified);

   procedure Init_Auth_Gate_State
     (Cfg      : Upstream_Config;
      Event    : Reducer_Event;
      In_Bytes : HTTP2.Types.Octet_Array;
      GS       : out Gate_State;
      Matched  : out Boolean)
   is
      Err_Buf : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Webserver.App.Max_JSON_Resp_Bytes);
      Err_Len : Natural;
      OK      : Boolean;
   begin
      GS      := (Cfg => Cfg, others => <>);
      Matched := True;

      if Event.Match.Handler = Vault_Handlers.Handler_Me then
         GS.Ctx :=
           (Kind          => Workflow_Me,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
      elsif Event.Match.Handler = Vault_Handlers.Handler_Logout then
         GS.Ctx :=
           (Kind          => Workflow_Logout,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
      elsif Event.Match.Handler = Vault_Handlers.Handler_Admin_Audit then
         GS.Ctx :=
           (Kind          => Workflow_Admin_Audit,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
      elsif Event.Match.Handler = Vault_Handlers.Handler_Create_Item then
         GS.Ctx :=
           (Kind          => Workflow_Create_Item,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
         Vault_Handlers.Parse_Create_Item
           (Event.Head, In_Bytes, Event.Body_Overflowed, GS.Ctx.Item_Req,
            OK, GS.Precheck_Headers, Err_Buf, Err_Len, GS.Precheck_Status);
         GS.Precheck_OK := OK;
         if not OK then
            GS.Precheck_Body_Len :=
              Natural'Min (Err_Len, GS.Precheck_Body'Length);
            if GS.Precheck_Body_Len > 0 then
               for I in 1 .. GS.Precheck_Body_Len loop
                  pragma Loop_Invariant (I in 1 .. GS.Precheck_Body_Len);
                  GS.Precheck_Body (I) := Err_Buf (I);
               end loop;
            end if;
         end if;
      elsif Event.Match.Handler = Vault_Handlers.Handler_Get_Item then
         GS.Ctx :=
           (Kind          => Workflow_Get_Item,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
      elsif Event.Match.Handler = Vault_Handlers.Handler_List_Items then
         GS.Ctx :=
           (Kind          => Workflow_List_Items,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
      elsif Event.Match.Handler = Vault_Handlers.Handler_Batch_Items then
         GS.Ctx :=
           (Kind          => Workflow_Batch_Items,
            Step          => Step_Idle,
            Match         => Event.Match,
            Head          => Event.Head,
            Now           => Event.Now,
            Auth_Verified => False,
            others        => <>);
         Vault_Handlers.Parse_Batch_Items
           (Event.Head, In_Bytes, Event.Body_Overflowed, GS.Ctx.Batch_Req,
            OK, GS.Precheck_Headers, Err_Buf, Err_Len, GS.Precheck_Status);
         GS.Precheck_OK := OK;
         if not OK then
            GS.Precheck_Body_Len :=
              Natural'Min (Err_Len, GS.Precheck_Body'Length);
            if GS.Precheck_Body_Len > 0 then
               for I in 1 .. GS.Precheck_Body_Len loop
                  pragma Loop_Invariant (I in 1 .. GS.Precheck_Body_Len);
                  GS.Precheck_Body (I) := Err_Buf (I);
               end loop;
            end if;
         end if;
      else
         Matched := False;
      end if;
   end Init_Auth_Gate_State;

   procedure Handle_Req_Auth
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Head_Only   : Boolean;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      Ctx         : out Vault_Context;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_Request
                  and then not Ctx'Constrained
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes
                  and then Out_Body'Length >=
                             HTTP2_Webserver.Config.
                               Max_Outbound_HTTP_Body_Bytes,
          Post => Context_Invariant (Ctx)
                  and then
                    (if Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (Ctx.Kind)
                       and then not Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond
                       or else
                         (Next.Kind = Action_Query_DB
                          and then Next.Query_Tag =
                                     Step_Tag (Step_Session_Lookup)))
                  and then
                    (if Next.Kind in Tx_Action_Kind then Ctx.Auth_Verified)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_Req_Auth
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Head_Only   : Boolean;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      Ctx         : out Vault_Context;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
   is
      GS      : Gate_State;
      Matched : Boolean;
      Outcome : Vault_Auth_Gate.Gate_Outcome;
   begin
      pragma Assert (not Is_Protected_Step (Step_Done));
      Init_Auth_Gate_State (Cfg, Event, In_Bytes, GS, Matched);
      if not Matched then
         Ctx      := Empty_Vault_Context;
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_404_Not_Found,
            "not_found", Head_Only, Next, Resp_Body);
         return;
      end if;

      Vault_Auth_Gate.Begin_Auth
        (Ctx       => GS,
         Headers   => Req_Headers,
         Head_Only => Head_Only,
         Outcome   => Outcome,
         Next      => Next,
         Resp_Body => Resp_Body,
         PG_Query  => PG_Query,
         Out_Body  => Out_Body);
      pragma Unreferenced (Outcome);
      Ctx := GS.Ctx;
   end Handle_Req_Auth;

   procedure Step_Request
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      Ctx         : out Vault_Context;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_Request
                  and then not Ctx'Constrained
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes
                  and then Out_Body'Length >=
                             HTTP2_Webserver.Config.
                               Max_Outbound_HTTP_Body_Bytes,
          Post => Context_Invariant (Ctx)
                  and then
                    (if Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (Ctx.Kind)
                       and then not Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond
                       or else
                         (Next.Kind = Action_Query_DB
                          and then Next.Query_Tag =
                                     Step_Tag (Step_Session_Lookup)))
                  and then
                    (if Next.Kind in Tx_Action_Kind then Ctx.Auth_Verified)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Step_Request
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      Ctx         : out Vault_Context;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
   is
      Head_Only : constant Boolean :=
        (Event.Head.Method = HTTP2_Router.Types.Method_HEAD);
   begin
      if Event.Match.Handler = Vault_Handlers.Handler_Schema_Validate then
         Handle_Req_Schema
           (Event, Head_Only, Ctx, Next, Resp_Body, PG_Query);
      elsif Event.Match.Handler = Vault_Handlers.Handler_OTP_Request then
         Handle_Req_OTP_Request
           (Event, Head_Only, In_Bytes, Ctx, Next, Resp_Body, PG_Query);
      elsif Event.Match.Handler = Vault_Handlers.Handler_OTP_Verify then
         Handle_Req_OTP_Verify
           (Event, Head_Only, In_Bytes, Ctx, Next, Resp_Body, PG_Query);
      else
         Handle_Req_Auth
           (Cfg, Event, Head_Only, Req_Headers, In_Bytes,
            Ctx, Next, Resp_Body, PG_Query, Out_Body);
      end if;
   end Step_Request;

   procedure Step_Batch_DB_Reply
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array;
      PG_Query   : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then Event.DB_Res.Succeeded
                  and then Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_Batch_Items
                  and then Ctx.Auth_Verified
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_Batch_Items
                  and then Ctx.Auth_Verified
                  and then
                    (if Ctx'Old.Step in Step_Tx_Insert_1 | Step_Tx_Insert_2
                       and then Reply_Step = Ctx'Old.Step
                       and then Event.DB_Res.Tx_Failed
                     then
                       Next.Kind = Action_Tx_Rollback
                       and then Next.Query_Tag = Step_Tag (Step_Tx_Rollback)
                       and then Ctx.Step = Step_Tx_Rollback)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Step_Batch_DB_Reply
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array;
      PG_Query   : in out PG_Wire.Types.Octet_Array)
   is
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Resp_Body := [others => 0];

      case Reply_Step is
         when Step_Tx_Begin =>
            if not Event.DB_Res.In_Transaction
              or else Event.DB_Res.Tx_Failed
            then
               Ctx.Batch_In_Tx := False;
               Ctx.Step        := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "tx_begin_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Ctx.Batch_In_Tx := True;
            Vault_Schema.Encode_Insert_Vault_Item
              (Owner          =>
                 Subject_To_String (Ctx.Batch_Auth.Principal_Subject),
               Title          =>
                 Vault_Handlers.Title_Strings.To_String
                   (Ctx.Batch_Req.First_Title),
               Body_Text      => "batch-item-1",
               Enrichment_Tag => "batch-tx",
               Risk_Score     => 10,
               Output         => PG_Query,
               Last           => Q_Len,
               Status         => D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Ctx.Step := Step_Tx_Rollback;
               Emit_Tx_Step
                 (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
               return;
            end if;
            Ctx.Step := Step_Tx_Insert_1;
            Emit_Tx_Step
              (Action_Tx_Query, Step_Tag (Step_Tx_Insert_1), Q_Len, Next);

         when Step_Tx_Insert_1 =>
            declare
               Res      : Vault_Schema.Int64_Single_Query.Single_Result;
               Consumed : PG_Wire.Types.Byte_Count;
            begin
               if Event.DB_Res.Tx_Failed then
                  Ctx.Batch_In_Tx := True;
                  Ctx.Step        := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
                  return;
               end if;
               Vault_Schema.Int64_Single_Query.Decode_Response
                 (PG_Bytes, Res, Consumed, Expect_Describe => True);
               pragma Unreferenced (Consumed);
               if Res.Outcome /= PG_Data.Types.Outcome_OK then
                  Ctx.Batch_In_Tx := True;
                  Ctx.Step        := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
                  return;
               end if;
               Ctx.Batch_First_ID := Res.Item;
               Vault_Schema.Encode_Insert_Vault_Item
                 (Owner          =>
                    Subject_To_String (Ctx.Batch_Auth.Principal_Subject),
                  Title          =>
                    Vault_Handlers.Title_Strings.To_String
                      (Ctx.Batch_Req.Second_Title),
                  Body_Text      => "batch-item-2",
                  Enrichment_Tag => "batch-tx",
                  Risk_Score     => 20,
                  Output         => PG_Query,
                  Last           => Q_Len,
                  Status         => D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Ctx.Batch_In_Tx := True;
                  Ctx.Step        := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
                  return;
               end if;
               Ctx.Batch_In_Tx := True;
               Ctx.Step        := Step_Tx_Insert_2;
               Emit_Tx_Step
                 (Action_Tx_Query, Step_Tag (Step_Tx_Insert_2), Q_Len, Next);
            end;

         when Step_Tx_Insert_2 =>
            declare
               Res      : Vault_Schema.Int64_Single_Query.Single_Result;
               Consumed : PG_Wire.Types.Byte_Count;
            begin
               if Event.DB_Res.Tx_Failed then
                  Ctx.Batch_In_Tx := True;
                  Ctx.Step        := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
                  return;
               end if;
               Vault_Schema.Int64_Single_Query.Decode_Response
                 (PG_Bytes, Res, Consumed, Expect_Describe => True);
               pragma Unreferenced (Consumed);
               if Res.Outcome /= PG_Data.Types.Outcome_OK then
                  Ctx.Batch_In_Tx := True;
                  Ctx.Step        := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
                  return;
               end if;
               Ctx.Batch_Second_ID := Res.Item;
               Ctx.Batch_In_Tx     := True;
               if Ctx.Batch_Req.Simulate_Rollback then
                  Ctx.Step := Step_Tx_Rollback;
                  Emit_Tx_Step
                    (Action_Tx_Rollback, Step_Tag (Step_Tx_Rollback), 0, Next);
               else
                  Ctx.Step := Step_Tx_Commit;
                  Emit_Tx_Step
                    (Action_Tx_Commit, Step_Tag (Step_Tx_Commit), 0, Next);
               end if;
            end;

         when Step_Tx_Commit =>
            Ctx.Batch_In_Tx := False;
            Ctx.Step        := Step_Done;
            Vault_Handlers.Write_Batch_Items_Response
              (Committed   => True,
               First_ID    => Ctx.Batch_First_ID,
               Second_ID   => Ctx.Batch_Second_ID,
               Head_Only   => Event.DB_Head,
               Headers     => Hdrs,
               Body_Buf    => Resp_Body,
               Body_Len    => Body_Len,
               HTTP_Status => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);

         when Step_Tx_Rollback =>
            Ctx.Batch_In_Tx := False;
            Ctx.Step        := Step_Done;
            Vault_Handlers.Write_Batch_Items_Response
              (Committed   => False,
               First_ID    => Ctx.Batch_First_ID,
               Second_ID   => Ctx.Batch_Second_ID,
               Head_Only   => Event.DB_Head,
               Headers     => Hdrs,
               Body_Buf    => Resp_Body,
               Body_Len    => Body_Len,
               HTTP_Status => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);

         when others =>
            Ctx.Batch_In_Tx := False;
            Ctx.Step        := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "unexpected_tx_step", Event.DB_Head, Next, Resp_Body);
      end case;
   end Step_Batch_DB_Reply;

   procedure Handle_DB_OTP_Verify
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array;
      PG_Query   : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Verify
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Verify
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_DB_OTP_Verify
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array;
      PG_Query   : in out PG_Wire.Types.Octet_Array)
   is
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Resp_Body := [others => 0];

      if Reply_Step = Step_OTP_Lookup then
         declare
            Res       : One_Time_Code_PG.Store.PG_OTP_Single_Query.
                          Single_Result;
            Consumed  : PG_Wire.Types.Byte_Count;
            Presented : One_Time_Code.Types.Bounded_Secret :=
              One_Time_Code.Types.Make_Secret
                (Vault_Handlers.Code_Strings.To_String (Ctx.OTP_Ver_Code));
            Updated   : One_Time_Code.Challenges.Challenge_Record;
            Persist   : Boolean;
            V_Stat    : One_Time_Code.Types.OTP_Status;
         begin
            One_Time_Code_PG.Store.PG_OTP_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            pragma Unreferenced (Consumed);
            if Res.Outcome = PG_Data.Types.Outcome_Not_Found then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_not_found", Event.DB_Head, Next, Resp_Body);
               return;
            elsif Res.Outcome /= PG_Data.Types.Outcome_OK then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "otp_lookup_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;

            One_Time_Code.Challenges.Verify_Challenge_And_Zeroize
              (Challenge        => Res.Item,
               Presented_Secret => Presented,
               Now              => Ctx.Now,
               Updated          => Updated,
               Needs_Persist    => Persist,
               Status           => V_Stat);
            pragma Unreferenced (Presented);

            Ctx.OTP_Ver_Challenge := Updated;
            Ctx.OTP_Ver_Status    := V_Stat;

            if V_Stat = One_Time_Code.Types.Status_OK then
               One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Update
                 (Updated.Id, Updated, PG_Query, Q_Len, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Ctx.Step := Step_Done;
                  Emit_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Event.DB_Head, Next, Resp_Body);
                  return;
               end if;
               Ctx.Step := Step_OTP_Update_OK;
               Emit_DB_Query (Step_Tag (Step_OTP_Update_OK), Q_Len, Next);
            elsif Persist then
               One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Update
                 (Updated.Id, Updated, PG_Query, Q_Len, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Ctx.Step := Step_Done;
                  Emit_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Event.DB_Head, Next, Resp_Body);
                  return;
               end if;
               Ctx.Step := Step_OTP_Update_Fail;
               Emit_DB_Query (Step_Tag (Step_OTP_Update_Fail), Q_Len, Next);
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Consumed then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_consumed", Event.DB_Head, Next, Resp_Body);
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Locked then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_locked", Event.DB_Head, Next, Resp_Body);
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Expired then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_expired", Event.DB_Head, Next, Resp_Body);
            else
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_invalid_code", Event.DB_Head, Next, Resp_Body);
            end if;
         end;

      elsif Reply_Step = Step_OTP_Update_Fail then
         Ctx.Step := Step_Done;
         if Ctx.OTP_Ver_Status = One_Time_Code.Types.Status_Challenge_Locked
         then
            Emit_Error_Response
              (HTTP2_Router.Types.Status_401_Unauthorized,
               "otp_locked", Event.DB_Head, Next, Resp_Body);
         else
            Emit_Error_Response
              (HTTP2_Router.Types.Status_401_Unauthorized,
               "otp_mismatch", Event.DB_Head, Next, Resp_Body);
         end if;

      elsif Reply_Step = Step_OTP_Update_OK then
         declare
            Subj   : constant App_Session_Management.Types.Bounded_Subject :=
              App_Session_Management.Types.Make_Subject
                (Vault_Handlers.Email_Strings.To_String (Ctx.OTP_Ver_Email));
            S_Stat : App_Session_Management.Types.Session_Status;
         begin
            if not Event.DB_Entropy.Has_Session_Entropy then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "entropy_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            App_Session_Management.Lifecycle.Create_Session
              (Entropy      => Event.DB_Entropy.Session_Entropy,
               Subject      => Subj,
               Has_Metadata => False,
               Metadata     => App_Session_Management.Types.Empty_Metadata,
               Now          => Ctx.Now,
               Policy       => Vault_Auth.Demo_Session_Policy,
               Session      => Ctx.OTP_Session_Rec,
               Raw_Token    => Ctx.OTP_Session_Token,
               Status       => S_Stat);
            if S_Stat /= App_Session_Management.Types.Status_OK then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_create_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            App_Session_Management_PG.Store.PG_Session_Repository.Encode_Insert
              (Ctx.OTP_Session_Rec, PG_Query, Q_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Ctx.Step := Step_Done;
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Ctx.Step := Step_Session_Insert;
            Emit_DB_Query (Step_Tag (Step_Session_Insert), Q_Len, Next);
         end;

      elsif Reply_Step = Step_Session_Insert
        and then Ctx.Step = Step_Session_Insert
      then
         declare
            Ins_Res  : App_Session_Management_PG.Store.PG_Session_Repository.
                         Entity_Result;
            Consumed : PG_Wire.Types.Byte_Count;
            Set_Hdr  : App_Session_Management.Types.Bounded_Set_Cookie;
            C_Stat   : App_Session_Management.Types.Session_Status;
            TTL      : constant App_Session_Management.Types.Duration_Seconds
              := App_Session_Management.Lifecycle.Remaining_TTL
                   (Ctx.OTP_Session_Rec, Ctx.Now);
         begin
            Ctx.Step := Step_Done;
            App_Session_Management_PG.Store.PG_Session_Repository.
              Decode_Insert_Response (PG_Bytes, Ins_Res, Consumed);
            pragma Unreferenced (Consumed);
            if Ins_Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_insert_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            App_Session_Management.Cookies.Format_Set_Cookie
              (Config  => Vault_Auth.Demo_Cookie_Config,
               Token   => Ctx.OTP_Session_Token,
               Max_Age => TTL,
               Header  => Set_Hdr,
               Status  => C_Stat);
            if C_Stat /= App_Session_Management.Types.Status_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "cookie_format_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Session_Auth_Response
              (Ctx.OTP_Ver_Email, Set_Hdr, Event.DB_Head,
               Hdrs, Resp_Body, Body_Len, Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      else
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "otp_state_mismatch", Event.DB_Head, Next, Resp_Body);
      end if;
   end Handle_DB_OTP_Verify;

   procedure Handle_DB_Auth_Simple_Reply
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then Context_Invariant (Ctx)
                  and then Ctx.Auth_Verified
                  and then Ctx.Kind in Workflow_Logout | Workflow_Create_Item
                                     | Workflow_Admin_Audit | Workflow_Get_Item
                                     | Workflow_List_Items
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Ctx'Old.Kind
                  and then Ctx.Auth_Verified
                  and then Next.Kind = Action_Respond
                  and then Next.Resp_Body_Len <= Resp_Body'Length
                  and then Next.Resp_Headers.Count <=
                             HTTP2.HPACK.Max_Header_Fields;

   procedure Handle_DB_Auth_Simple_Reply
     (Reply_Step : Workflow_Step;
      Event      : Reducer_Event;
      PG_Bytes   : PG_Wire.Types.Octet_Array;
      Ctx        : in out Vault_Context;
      Next       : out Next_Action;
      Resp_Body  : out HTTP2.Types.Octet_Array)
   is
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Ctx.Step := Step_Done;

      if Reply_Step = Step_Session_Revoke
        and then Ctx.Kind = Workflow_Logout
      then
         declare
            Upd_Res  : App_Session_Management_PG.Store.PG_Session_Repository.
                         Entity_Result;
            Consumed : PG_Wire.Types.Byte_Count;
            Set_Hdr  : App_Session_Management.Types.Bounded_Set_Cookie;
            C_Stat   : App_Session_Management.Types.Session_Status;
         begin
            App_Session_Management_PG.Store.PG_Session_Repository.
              Decode_Update_Response (PG_Bytes, Upd_Res, Consumed);
            pragma Unreferenced (Consumed);
            if Upd_Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_revoke_db_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            App_Session_Management.Cookies.Format_Expired_Set_Cookie
              (Vault_Auth.Demo_Cookie_Config, Set_Hdr, C_Stat);
            if C_Stat /= App_Session_Management.Types.Status_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "cookie_format_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Logout_Response
              (Set_Hdr, Event.DB_Head, Hdrs, Resp_Body, Body_Len, Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      elsif Reply_Step = Step_Item_Insert
        and then Ctx.Kind = Workflow_Create_Item
      then
         declare
            Res      : Vault_Schema.Int64_Single_Query.Single_Result;
            Consumed : PG_Wire.Types.Byte_Count;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            pragma Unreferenced (Consumed);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "item_insert_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Item_Created_Response
              (Item_ID     => Res.Item,
               Subject     => Ctx.Create_Auth.Principal_Subject,
               Item        => Ctx.Item_Req,
               Enriched    => Ctx.Enrich_Res,
               Trace       => Ctx.Create_Auth.Pipeline_Trace,
               Head_Only   => Event.DB_Head,
               Headers     => Hdrs,
               Body_Buf    => Resp_Body,
               Body_Len    => Body_Len,
               HTTP_Status => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      elsif Reply_Step = Step_Admin_Count
        and then Ctx.Kind = Workflow_Admin_Audit
      then
         declare
            Res      : Vault_Schema.Int64_Single_Query.Single_Result;
            Consumed : PG_Wire.Types.Byte_Count;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            pragma Unreferenced (Consumed);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "admin_count_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Admin_Audit_Response
              (Subject     => Ctx.Admin_Auth.Principal_Subject,
               Total_Items => Res.Item,
               Head_Only   => Event.DB_Head,
               Headers     => Hdrs,
               Body_Buf    => Resp_Body,
               Body_Len    => Body_Len,
               HTTP_Status => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      elsif Reply_Step = Step_Item_Get
        and then Ctx.Kind = Workflow_Get_Item
      then
         declare
            Res      : Vault_Schema.Vault_Item_Single_Query.Single_Result;
            Consumed : PG_Wire.Types.Byte_Count;
         begin
            Vault_Schema.Vault_Item_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            pragma Unreferenced (Consumed);
            if Res.Outcome = PG_Data.Types.Outcome_Not_Found then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_404_Not_Found,
                  "item_not_found", Event.DB_Head, Next, Resp_Body);
               return;
            elsif Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "item_get_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Item_Found_Response
              (Row         => Res.Item,
               Head_Only   => Event.DB_Head,
               Headers     => Hdrs,
               Body_Buf    => Resp_Body,
               Body_Len    => Body_Len,
               HTTP_Status => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      elsif Reply_Step = Step_Items_List
        and then Ctx.Kind = Workflow_List_Items
      then
         declare
            Res      : Vault_Schema.Int64_Single_Query.Single_Result;
            Consumed : PG_Wire.Types.Byte_Count;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            pragma Unreferenced (Consumed);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Emit_Error_Response
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "items_list_failed", Event.DB_Head, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Items_Query_Response
              (Min_Risk       => Ctx.Query_Min_Risk,
               Limit_Val      => Ctx.Query_Limit,
               Matching_Count => Res.Item,
               Head_Only      => Event.DB_Head,
               Headers        => Hdrs,
               Body_Buf       => Resp_Body,
               Body_Len       => Body_Len,
               HTTP_Status    => Status);
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end;

      else
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "workflow_state_mismatch", Event.DB_Head, Next, Resp_Body);
      end if;
   end Handle_DB_Auth_Simple_Reply;

   procedure Handle_DB_Schema_Validate
     (Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_Schema_Validate
                  and then Ctx.Step = Step_Schema_Validate
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_Schema_Validate
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_DB_Schema_Validate
     (Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      S_Res    : PG_Data.Schema.Schema_Validation_Result;
      Consumed : PG_Wire.Types.Byte_Count;
      D_Stat   : PG_Data.Types.Data_Status;
      Q_Len    : PG_Wire.Types.Byte_Count;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Resp_Body := [others => 0];
      PG_Data.Schema.Process_Current_Response
        (Ctx.Schema_Batch, PG_Bytes, S_Res, Consumed);
      pragma Unreferenced (S_Res, Consumed);
      if not Ctx.Schema_Batch.Completed then
         PG_Data.Schema.Encode_Current_Table
           (Ctx.Schema_Batch, PG_Query, Q_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Ctx.Step := Step_Schema_Validate;
            Emit_DB_Query (Step_Tag (Step_Schema_Validate), Q_Len, Next);
         else
            Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "schema_encode_failed", Event.DB_Head, Next, Resp_Body);
         end if;
      else
         Ctx.Step := Step_Done;
         Vault_Handlers.Write_Schema_Valid_Response
           (Ctx.Schema_Batch.All_Valid, Ctx.Schema_Batch.Validated,
            Event.DB_Head, Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      end if;
   end Handle_DB_Schema_Validate;

   procedure Handle_DB_OTP_Insert
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Request
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then Out_Body'Length >=
                             HTTP2_Webserver.Config.
                               Max_Outbound_HTTP_Body_Bytes,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Workflow_OTP_Request
                  and then Next.Kind not in Tx_Action_Kind
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_DB_OTP_Insert
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Ins_Res  : One_Time_Code_PG.Store.PG_OTP_Repository.Entity_Result;
      Consumed : PG_Wire.Types.Byte_Count;
      Out_Req  : HTTP_Client.Types.Request_Spec;
      Out_Len  : Natural;
      OK       : Boolean;
   begin
      Resp_Body := [others => 0];
      One_Time_Code_PG.Store.PG_OTP_Repository.Decode_Insert_Response
        (PG_Bytes, Ins_Res, Consumed);
      pragma Unreferenced (Consumed);
      if Ins_Res.Outcome /= PG_Data.Types.Outcome_OK then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "otp_insert_failed", Event.DB_Head, Next, Resp_Body);
         return;
      end if;
      Vault_Handlers.Build_Mailpit_Request
        (Mailpit_Host =>
           HTTP2_Webserver.Config.To_String (Cfg.Mailpit_Host),
         Mailpit_Port => Cfg.Mailpit_Port,
         Recipient    => Ctx.OTP_Req_Email,
         OTP_Code     => Secret_To_String (Ctx.OTP_Req_Raw_Code),
         Out_Req      => Out_Req,
         Out_Body     => Out_Body,
         Out_Body_Len => Out_Len,
         OK           => OK);
      if not OK then
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "mailpit_build_failed", Event.DB_Head, Next, Resp_Body);
         return;
      end if;
      Ctx.Step := Step_Mailpit_HTTP;
      Emit_HTTP_JSON
        (Request_Tag  => Step_Tag (Step_Mailpit_HTTP),
         Out_Req      => Out_Req,
         Out_Body_Len => Out_Len,
         Proto_Pref   => Force_HTTP_1_1,
         Timeout_Ms   => 5_000,
         Next         => Next);
   end Handle_DB_OTP_Insert;

   procedure Handle_DB_Session_Lookup
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then not Ctx'Constrained
                  and then Context_Invariant (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes
                  and then Out_Body'Length >=
                             HTTP2_Webserver.Config.
                               Max_Outbound_HTTP_Body_Bytes,
          Post => Context_Invariant (Ctx)
                  and then
                    (if Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (Ctx.Kind)
                       and then not Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond)
                  and then
                    (if Next.Kind in Tx_Action_Kind then Ctx.Auth_Verified)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Handle_DB_Session_Lookup
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      GS      : Gate_State;
      Outcome : Vault_Auth_Gate.Gate_Outcome;
   begin
      GS.Ctx := Ctx;
      GS.Cfg := Cfg;
      Vault_Auth_Gate.Complete_Session_Lookup
        (Ctx       => GS,
         DB_Res    => Event.DB_Res,
         PG_Bytes  => PG_Bytes,
         Head_Only => Event.DB_Head,
         Outcome   => Outcome,
         Next      => Next,
         Resp_Body => Resp_Body,
         PG_Query  => PG_Query,
         Out_Body  => Out_Body);
      pragma Unreferenced (Outcome);
      Ctx := GS.Ctx;
   end Handle_DB_Session_Lookup;

   procedure Abort_With_Error
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array)
     with Pre  => Resp_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then Code'Length <= 64,
          Post => Context_Invariant (Ctx)
                  and then Ctx.Kind = Ctx'Old.Kind
                  and then Ctx.Step = Step_Done
                  and then Next.Kind = Action_Respond
                  and then Next.Resp_Body_Len <= Resp_Body'Length
                  and then Next.Resp_Headers.Count <=
                             HTTP2.HPACK.Max_Header_Fields;

   procedure Abort_With_Error
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array)
   is
   begin
      pragma Assert (not Is_Protected_Step (Step_Done));
      if Ctx.Kind = Workflow_Batch_Items then
         Ctx.Batch_In_Tx := False;
      end if;
      Ctx.Step := Step_Done;
      Emit_Error_Response (Status, Code, Head_Only, Next, Resp_Body);
   end Abort_With_Error;

   procedure Step_DB_Reply
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
     with Pre  => Event.Kind = Event_DB_Reply
                  and then not Ctx'Constrained
                  and then Context_Invariant (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes
                  and then Out_Body'Length >=
                             HTTP2_Webserver.Config.
                               Max_Outbound_HTTP_Body_Bytes,
          Post => Context_Invariant (Ctx)
                  and then
                    (if Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (Ctx.Kind)
                       and then not Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond
                       or else
                         (Next.Kind = Action_Query_DB
                          and then Next.Query_Tag =
                                     Step_Tag (Step_Session_Lookup)))
                  and then
                    (if Next.Kind in Tx_Action_Kind then Ctx.Auth_Verified)
                  and then
                    (if Ctx'Old.Kind = Workflow_Batch_Items
                       and then Ctx'Old.Step in
                                  Step_Tx_Insert_1 | Step_Tx_Insert_2
                       and then Event.Query_Tag = Step_Tag (Ctx'Old.Step)
                       and then Event.DB_Res.Succeeded
                       and then Event.DB_Res.Tx_Failed
                     then
                       Next.Kind = Action_Tx_Rollback
                       and then Next.Query_Tag = Step_Tag (Step_Tx_Rollback)
                       and then Ctx.Step = Step_Tx_Rollback)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Step_DB_Reply
     (Cfg       : Upstream_Config;
      Event     : Reducer_Event;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Reply_Step : Workflow_Step;
      Tag_Valid  : Boolean;
   begin
      Tag_To_Step (Event.Query_Tag, Reply_Step, Tag_Valid);

      if not Event.DB_Res.Succeeded then
         Abort_With_Error
           (Event.DB_Res.HTTP_Status,
            Event.DB_Res.Error_Code (1 .. Event.DB_Res.Error_Len),
            Event.DB_Head, Ctx, Next, Resp_Body);
         return;
      end if;

      if not Tag_Valid
        or else not Step_Expects_Event (Reply_Step, Event_DB_Reply)
      then
         Abort_With_Error
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_query_tag", Event.DB_Head, Ctx, Next, Resp_Body);
         return;
      end if;

      if Reply_Step = Step_Session_Lookup then
         Handle_DB_Session_Lookup
           (Cfg, Event, PG_Bytes, Ctx, Next, Resp_Body, PG_Query, Out_Body);
         return;
      end if;

      if Is_Protected_Step (Reply_Step) and then not Ctx.Auth_Verified then
         Abort_With_Error
           (HTTP2_Router.Types.Status_401_Unauthorized,
            "unauthenticated_step", Event.DB_Head, Ctx, Next, Resp_Body);
         return;
      end if;

      if Reply_Step = Step_Schema_Validate
        and then Ctx.Kind = Workflow_Schema_Validate
        and then Ctx.Step = Step_Schema_Validate
      then
         Handle_DB_Schema_Validate
           (Event, PG_Bytes, Ctx, Next, Resp_Body, PG_Query);

      elsif Reply_Step = Step_OTP_Insert
        and then Ctx.Kind = Workflow_OTP_Request
      then
         Handle_DB_OTP_Insert
           (Cfg, Event, PG_Bytes, Ctx, Next, Resp_Body, Out_Body);

      elsif Ctx.Kind = Workflow_OTP_Verify then
         Handle_DB_OTP_Verify
           (Reply_Step, Event, PG_Bytes, Ctx, Next, Resp_Body, PG_Query);

      elsif Ctx.Kind in Workflow_Logout | Workflow_Create_Item
                      | Workflow_Admin_Audit | Workflow_Get_Item
                      | Workflow_List_Items
        and then Ctx.Auth_Verified
      then
         Handle_DB_Auth_Simple_Reply
           (Reply_Step, Event, PG_Bytes, Ctx, Next, Resp_Body);

      elsif Ctx.Kind = Workflow_Batch_Items
        and then Ctx.Auth_Verified
        and then Reply_Step in Step_Tx_Begin | Step_Tx_Insert_1
                             | Step_Tx_Insert_2 | Step_Tx_Commit
                             | Step_Tx_Rollback
      then
         Step_Batch_DB_Reply
           (Reply_Step, Event, PG_Bytes, Ctx, Next, Resp_Body, PG_Query);

      else
         Abort_With_Error
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "workflow_state_mismatch", Event.DB_Head, Ctx, Next, Resp_Body);
      end if;
   end Step_DB_Reply;

   procedure Step_HTTP_Reply
     (Event     : Reducer_Event;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
     with Pre  => Event.Kind = Event_HTTP_Reply
                  and then Context_Invariant (Ctx)
                  and then Resp_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then PG_Query'Length >=
                             HTTP2_Webserver.Config.Max_DB_Query_Bytes,
          Post => Context_Invariant (Ctx)
                  and then
                    (if Ctx.Kind /= Workflow_None
                       and then Workflow_Requires_Auth (Ctx.Kind)
                       and then not Ctx.Auth_Verified
                     then
                       Next.Kind = Action_Respond)
                  and then
                    (if Next.Kind in Tx_Action_Kind then Ctx.Auth_Verified)
                  and then
                    (if Next.Kind = Action_Respond then
                       Next.Resp_Body_Len <= Resp_Body'Length
                       and then Next.Resp_Headers.Count <=
                                  HTTP2.HPACK.Max_Header_Fields);

   procedure Step_HTTP_Reply
     (Event     : Reducer_Event;
      In_Bytes  : HTTP2.Types.Octet_Array;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array)
   is
      Reply_Step : Workflow_Step;
      Tag_Valid  : Boolean;
      D_Stat     : PG_Data.Types.Data_Status;
      Q_Len      : PG_Wire.Types.Byte_Count;
      Hdrs       : HTTP2.HPACK.Field_List;
      Body_Len   : Natural;
      Status     : HTTP2_Router.Types.HTTP_Status_Code;
      OK         : Boolean;
   begin
      pragma Assert (not Is_Protected_Step (Step_Done));
      Resp_Body := [others => 0];

      Tag_To_Step (Event.Request_Tag, Reply_Step, Tag_Valid);
      if not Tag_Valid
        or else not Step_Expects_Event (Reply_Step, Event_HTTP_Reply)
      then
         if Ctx.Kind = Workflow_Batch_Items then
            Ctx.Batch_In_Tx := False;
         end if;
         Ctx.Step := Step_Done;
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_http_tag", Event.HTTP_Head, Next, Resp_Body);
         return;
      end if;

      if Reply_Step = Step_Mailpit_HTTP
        and then Ctx.Kind = Workflow_OTP_Request
      then
         Ctx.Step := Step_Done;
         if not Event.HTTP_Res.Succeeded then
            Emit_Error_Response
              (HTTP2_Router.Types.Status_503_Service_Unavailable,
               "mailpit_unavailable", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         if Event.HTTP_Res.Resp_Head.Status_Code < 200
           or else Event.HTTP_Res.Resp_Head.Status_Code >= 300
         then
            Emit_Error_Response
              (502, "mailpit_rejected", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         Vault_Handlers.Write_OTP_Sent_Response
           (Ctx.OTP_Req_Email, Event.HTTP_Head,
            Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);

      elsif Reply_Step = Step_Enrich_HTTP
        and then Ctx.Kind = Workflow_Create_Item
        and then Ctx.Auth_Verified
      then
         if not Event.HTTP_Res.Succeeded then
            Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_503_Service_Unavailable,
               "upstream_unavailable", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         if Event.HTTP_Res.Resp_Head.Status_Code /= 200 then
            Ctx.Step := Step_Done;
            Emit_Error_Response
              (502, "upstream_error", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         Vault_Handlers.Parse_Enrich_Result (In_Bytes, Ctx.Enrich_Res, OK);
         if not OK
           or else Ctx.Enrich_Res.Risk_Score <
                     Interfaces.Integer_64 (Interfaces.Integer_32'First)
           or else Ctx.Enrich_Res.Risk_Score >
                     Interfaces.Integer_64 (Interfaces.Integer_32'Last)
         then
            Ctx.Step := Step_Done;
            Emit_Error_Response
              (502, "upstream_bad_response", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         Vault_Schema.Encode_Insert_Vault_Item
           (Owner          =>
              Subject_To_String (Ctx.Create_Auth.Principal_Subject),
            Title          =>
              Vault_Handlers.Title_Strings.To_String (Ctx.Item_Req.Title),
            Body_Text      =>
              Vault_Handlers.Body_Strings.To_String (Ctx.Item_Req.Body_Text),
            Enrichment_Tag =>
              Vault_Handlers.Tag_Strings.To_String
                (Ctx.Enrich_Res.Enrichment_Tag),
            Risk_Score     =>
              Interfaces.Integer_32 (Ctx.Enrich_Res.Risk_Score),
            Output         => PG_Query,
            Last           => Q_Len,
            Status         => D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Ctx.Step := Step_Done;
            pragma Assert (not Is_Protected_Step (Ctx.Step));
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Event.HTTP_Head, Next, Resp_Body);
            return;
         end if;
         pragma Assert (Ctx.Auth_Verified);
         Ctx.Step := Step_Item_Insert;
         Emit_DB_Query (Step_Tag (Step_Item_Insert), Q_Len, Next);

      else
         if Ctx.Kind = Workflow_Batch_Items then
            Ctx.Batch_In_Tx := False;
         end if;
         Ctx.Step := Step_Done;
         pragma Assert (not Is_Protected_Step (Ctx.Step));
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "http_state_mismatch", Event.HTTP_Head, Next, Resp_Body);
      end if;
   end Step_HTTP_Reply;

   procedure Step
     (Cfg         : Upstream_Config;
      Event       : Reducer_Event;
      Req_Headers : HTTP2.HPACK.Field_List;
      In_Bytes    : HTTP2.Types.Octet_Array;
      PG_Bytes    : PG_Wire.Types.Octet_Array;
      Ctx         : in out Vault_Context;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array;
      PG_Query    : in out PG_Wire.Types.Octet_Array;
      Out_Body    : in out HTTP2.Types.Octet_Array)
   is
   begin
      case Event.Kind is
         when Event_Request =>
            Step_Request
              (Cfg, Event, Req_Headers, In_Bytes,
               Ctx, Next, Resp_Body, PG_Query, Out_Body);
         when Event_DB_Reply =>
            Step_DB_Reply
              (Cfg, Event, PG_Bytes,
               Ctx, Next, Resp_Body, PG_Query, Out_Body);
         when Event_HTTP_Reply =>
            Step_HTTP_Reply
              (Event, In_Bytes, Ctx, Next, Resp_Body, PG_Query);
         when Event_None =>
            if Ctx.Kind = Workflow_Batch_Items then
               Ctx.Batch_In_Tx := False;
            end if;
            Ctx.Step := Step_Done;
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "empty_event", False, Next, Resp_Body);
      end case;
   end Step;

end Vault_Reducer;
