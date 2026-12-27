--  Implementation of Vault_Callbacks (SPARK_Mode => Off).

with Ada.Environment_Variables;
with HTTP_Client.Types;
with HTTP2_Router.Auth;
with HTTP2_Router.Params;
with PG_Data.Types;
with App_Auth.Principal;
with App_Session_Management.Tokens;
with App_Session_Management.Cookies;
with App_Session_Management_PG.Store;
with One_Time_Code_PG.Store;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.POSIX;
with Vault_Auth;
with Vault_Schema;

package body Vault_Callbacks
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_64;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Pipeline.Pipeline_Phase;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type App_Session_Management.Types.Session_Status;
   use type One_Time_Code.Types.OTP_Status;

   Tag_Schema_Validate : constant Interfaces.Unsigned_32 := 1;
   Tag_OTP_Insert      : constant Interfaces.Unsigned_32 := 2;
   Tag_OTP_Lookup      : constant Interfaces.Unsigned_32 := 3;
   Tag_OTP_Update_Fail : constant Interfaces.Unsigned_32 := 4;
   Tag_OTP_Update_OK   : constant Interfaces.Unsigned_32 := 5;
   Tag_Session_Insert  : constant Interfaces.Unsigned_32 := 6;
   Tag_Session_Lookup  : constant Interfaces.Unsigned_32 := 7;
   Tag_Session_Revoke  : constant Interfaces.Unsigned_32 := 8;
   Tag_Item_Insert     : constant Interfaces.Unsigned_32 := 9;
   Tag_Admin_Count     : constant Interfaces.Unsigned_32 := 10;
   Tag_Item_Get        : constant Interfaces.Unsigned_32 := 11;
   Tag_Items_List      : constant Interfaces.Unsigned_32 := 12;
   Tag_Tx_Begin        : constant Interfaces.Unsigned_32 := 13;
   Tag_Tx_Insert_1     : constant Interfaces.Unsigned_32 := 14;
   Tag_Tx_Insert_2     : constant Interfaces.Unsigned_32 := 15;
   Tag_Tx_Commit       : constant Interfaces.Unsigned_32 := 16;
   Tag_Tx_Rollback     : constant Interfaces.Unsigned_32 := 17;

   HTTP_Tag_Mailpit    : constant Interfaces.Unsigned_32 := 101;
   HTTP_Tag_Enrichment : constant Interfaces.Unsigned_32 := 102;

   Mailpit_Host_Buf    : HTTP2_Webserver.Config.Config_String :=
     HTTP2_Webserver.Config.Make_Config_String ("mailpit");
   Mailpit_Port_Val    : HTTP_Client.Types.Port_Number := 8_025;
   Enrichment_Host_Buf : HTTP2_Webserver.Config.Config_String :=
     HTTP2_Webserver.Config.Make_Config_String ("vault_enrichment");
   Enrichment_Port_Val : HTTP_Client.Types.Port_Number := 8_080;

   procedure Configure_Upstreams is
      Port_Val : HTTP2_Webserver.Config.Port_Number;
      OK       : Boolean;
   begin
      if Ada.Environment_Variables.Exists ("MAILPIT_HOST") then
         declare
            V : constant String :=
              Ada.Environment_Variables.Value ("MAILPIT_HOST");
         begin
            if V'Length in 1 .. HTTP2_Webserver.Config.Max_Config_Text then
               Mailpit_Host_Buf :=
                 HTTP2_Webserver.Config.Make_Config_String (V);
            end if;
         end;
      end if;
      if Ada.Environment_Variables.Exists ("MAILPIT_PORT") then
         HTTP2_Webserver.Config.Parse_Port
           (Ada.Environment_Variables.Value ("MAILPIT_PORT"), Port_Val, OK);
         if OK then
            Mailpit_Port_Val := Port_Val;
         end if;
      end if;
      if Ada.Environment_Variables.Exists ("ENRICHMENT_HOST") then
         declare
            V : constant String :=
              Ada.Environment_Variables.Value ("ENRICHMENT_HOST");
         begin
            if V'Length in 1 .. HTTP2_Webserver.Config.Max_Config_Text then
               Enrichment_Host_Buf :=
                 HTTP2_Webserver.Config.Make_Config_String (V);
            end if;
         end;
      end if;
      if Ada.Environment_Variables.Exists ("ENRICHMENT_PORT") then
         HTTP2_Webserver.Config.Parse_Port
           (Ada.Environment_Variables.Value ("ENRICHMENT_PORT"), Port_Val, OK);
         if OK then
            Enrichment_Port_Val := Port_Val;
         end if;
      end if;
   end Configure_Upstreams;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String
   is
      S : String (1 .. P.Length);
   begin
      for I in 1 .. P.Length loop
         S (I) := Character'Val (P.Data (I));
      end loop;
      return S;
   end Path_To_String;

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String;

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String
   is
      Res : String (1 .. S.Length);
   begin
      for I in 1 .. S.Length loop
         Res (I) := Character'Val (S.Data (I));
      end loop;
      return Res;
   end Subject_To_String;

   function Secret_To_String
     (S : One_Time_Code.Types.Bounded_Secret) return String;

   function Secret_To_String
     (S : One_Time_Code.Types.Bounded_Secret) return String
   is
      Res : String (1 .. S.Length);
   begin
      for I in 1 .. S.Length loop
         Res (I) := Character'Val (S.Data (I));
      end loop;
      return Res;
   end Secret_To_String;

   procedure On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
      Path_Str : constant String := Path_To_String (Req.Path);
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "vault_bookend_enter",
         Path_Str);
      if Path_Str = Vault_Handlers.Path_Bookend_Blocked then
         Decision :=
           Short_Circuit_Decision
             (HTTP2_Router.Types.Status_403_Forbidden, "bookend_blocked");
      else
         Decision := Pass_Through_Decision;
      end if;
   end On_Request_Enter;

   procedure On_Response_Emit (Resp : Bookend_Response_Info) is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "vault_bookend_exit",
         Path_To_String (Resp.Path)
         & " status="
         & HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status)
         & (if Resp.Short_Circuited then " short_circuited=true"
            else " short_circuited=false"));
   end On_Response_Emit;

   procedure Fail_JSON
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Next      : in out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array);

   procedure Fail_JSON
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Next      : in out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array)
   is
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := Status;
      Resp_Body        := [others => 0];
      HTTP2_Webserver.App.Build_Service_Error_Response
        (Status, Code, Head_Only,
         Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
   end Fail_JSON;

   procedure Execute_Pipeline_And_Dispatch
     (Has_Valid_Session : Boolean;
      Session_Rec       : App_Session_Management.Lifecycle.Session_Record;
      Head_Only         : Boolean;
      Ctx               : in out Vault_Context;
      Next              : out Next_Action;
      Resp_Body         : out HTTP2.Types.Octet_Array;
      PG_Query          : in out PG_Wire.Types.Octet_Array;
      Out_Body          : in out HTTP2.Types.Octet_Array);

   procedure Execute_Pipeline_And_Dispatch
     (Has_Valid_Session : Boolean;
      Session_Rec       : App_Session_Management.Lifecycle.Session_Record;
      Head_Only         : Boolean;
      Ctx               : in out Vault_Context;
      Next              : out Next_Action;
      Resp_Body         : out HTTP2.Types.Octet_Array;
      PG_Query          : in out PG_Wire.Types.Octet_Array;
      Out_Body          : in out HTTP2.Types.Octet_Array)
   is
      Pipe_Ctx  : Vault_Auth.Pipeline_Context :=
        Vault_Auth.Empty_Pipeline_Context;
      Principal : App_Auth.Principal.Authenticated_Principal;
      Trace     : HTTP2_Router.Pipeline.Execution_Trace;
      D_Stat    : PG_Data.Types.Data_Status;
      Revoked   : App_Session_Management.Lifecycle.Session_Record;
      Rev_Stat  : App_Session_Management.Types.Session_Status;
      OK        : Boolean;
   begin
      Next      := Default_Next_Action;
      Next.Kind := Action_Respond;
      Resp_Body := [others => 0];

      Pipe_Ctx.Has_Valid_Session := Has_Valid_Session;
      Pipe_Ctx.Session           := Session_Rec;
      Pipe_Ctx.Now               := Ctx.Now;
      Pipe_Ctx.Item_Precheck_OK  := Ctx.Item_Precheck_OK;
      Pipe_Ctx.Precheck_Status   := Ctx.Precheck_Status;

      Trace := Ctx.Pipeline_Trace;
      Vault_Auth.Demo_Pipeline.Resume_From_Auth
        (Pipeline  => Ctx.Match.Pipeline,
         Handler   => Ctx.Match.Handler,
         Ctx       => Pipe_Ctx,
         Principal => Principal,
         Trace     => Trace);

      Ctx.Pipeline_Trace    := Trace;
      Ctx.Principal_Subject := Pipe_Ctx.Principal_Subject;
      Ctx.Principal_Grants  := Pipe_Ctx.Principal_Grants;

      if Trace.Stopped_Phase = HTTP2_Router.Pipeline.Phase_During_Auth then
         Next.HTTP_Status := Trace.During_Auth_Decision.HTTP_Status;
         HTTP2_Router.Auth.Build_Auth_Error_Response
           (Decision => Trace.During_Auth_Decision,
            Method   => Ctx.Head.Method,
            Headers  => Next.Resp_Headers,
            Body_Buf => Resp_Body,
            Body_Len => Next.Resp_Body_Len);
         return;
      end if;

      if not Trace.Completed then
         Fail_JSON
           (Trace.Final_Status, "pipeline_rejected",
            Head_Only, Next, Resp_Body);
         return;
      end if;

      if Ctx.Match.Handler = Vault_Handlers.Handler_Me then
         Vault_Handlers.Write_Me_Response
           (Ctx.Principal_Subject, Ctx.Principal_Grants, Ctx.Head.Query,
            Head_Only, Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_Logout then
         App_Session_Management.Lifecycle.Revoke_Session
           (Session_Rec, Ctx.Now, Revoked, Rev_Stat);
         if Rev_Stat /= App_Session_Management.Types.Status_OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "session_revoke_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         App_Session_Management_PG.Store.PG_Session_Repository.Encode_Update
           (Revoked.Token_Hash, Revoked, PG_Query, Next.PG_Query_Len, D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Next.Kind      := Action_Query_DB;
         Next.Query_Tag := Tag_Session_Revoke;
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_Admin_Audit then
         Vault_Schema.Encode_Count_Vault_Items
           (PG_Query, Next.PG_Query_Len, D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Next.Kind      := Action_Query_DB;
         Next.Query_Tag := Tag_Admin_Count;
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_Create_Item then
         Vault_Handlers.Build_Enrichment_Request
           (Enrich_Host  =>
              HTTP2_Webserver.Config.To_String (Enrichment_Host_Buf),
            Enrich_Port  => Enrichment_Port_Val,
            Subject      => Ctx.Principal_Subject,
            Item         => Ctx.Item_Req,
            Out_Req      => Next.Out_Req,
            Out_Body     => Out_Body,
            Out_Body_Len => Next.Out_Body_Len,
            OK           => OK);
         if not OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "enrich_request_build_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Next.Kind        := Action_Call_HTTP;
         Next.Proto_Pref  := Force_HTTP_2;
         Next.Timeout_Ms  := 3_000;
         Next.Request_Tag := HTTP_Tag_Enrichment;
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_Get_Item then
         declare
            Item_ID : Interfaces.Integer_64;
            Found   : Boolean;
            Valid   : Boolean;
         begin
            HTTP2_Router.Params.Parse_Path_Param_Int64
              (Ctx.Match.Params, "id", Item_ID, Found, Valid);
            if not Found or else not Valid or else Item_ID <= 0 then
               Fail_JSON
                 (HTTP2_Router.Types.Status_400_Bad_Request,
                  "invalid_item_id", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Schema.Encode_Find_Vault_Item_By_ID
              (Item_ID, PG_Query, Next.PG_Query_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_Item_Get;
         end;
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_List_Items then
         declare
            QP        : HTTP2_Router.Params.Query_Params;
            Trunc     : Boolean;
            Val_64    : Interfaces.Integer_64;
            Found     : Boolean;
            Valid     : Boolean;
         begin
            Ctx.Query_Min_Risk := 0;
            Ctx.Query_Limit    := 20;
            HTTP2_Router.Params.Parse_Request_Query (Ctx.Head, QP, Trunc);
            pragma Unreferenced (Trunc);
            HTTP2_Router.Params.Find_Query_Int64
              (QP, "min_risk", Val_64, Found, Valid);
            if Found then
               if not Valid or else Val_64 < 0 or else Val_64 > 1_000 then
                  Fail_JSON
                    (HTTP2_Router.Types.Status_400_Bad_Request,
                     "invalid_min_risk", Head_Only, Next, Resp_Body);
                  return;
               end if;
               Ctx.Query_Min_Risk := Interfaces.Integer_32 (Val_64);
            end if;
            HTTP2_Router.Params.Find_Query_Int64
              (QP, "limit", Val_64, Found, Valid);
            if Found then
               if not Valid or else Val_64 < 1 or else Val_64 > 100 then
                  Fail_JSON
                    (HTTP2_Router.Types.Status_400_Bad_Request,
                     "invalid_limit", Head_Only, Next, Resp_Body);
                  return;
               end if;
               Ctx.Query_Limit := Val_64;
            end if;
            Vault_Schema.Encode_Count_Items_Filtered
              (Subject_To_String (Ctx.Principal_Subject),
               Ctx.Query_Min_Risk, PG_Query, Next.PG_Query_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_Items_List;
         end;
      elsif Ctx.Match.Handler = Vault_Handlers.Handler_Batch_Items then
         Next.Kind      := Action_Tx_Begin;
         Next.Query_Tag := Tag_Tx_Begin;
      else
         Fail_JSON
           (HTTP2_Router.Types.Status_404_Not_Found,
            "not_found", Head_Only, Next, Resp_Body);
      end if;
   end Execute_Pipeline_And_Dispatch;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Vault_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Now_Raw   : constant Interfaces.Integer_64 :=
        HTTP2_Webserver.POSIX.Current_Unix_Seconds;
      D_Stat    : PG_Data.Types.Data_Status;
      OK        : Boolean;
   begin
      Ctx       := Empty_Vault_Context;
      Ctx.Match := Match;
      Ctx.Head  := Head;
      Ctx.Now   := (if Now_Raw >= 0 then Now_Raw else 0);
      Next      := Default_Next_Action;
      Next.Kind := Action_Respond;
      Resp_Body := [others => 0];

      if Match.Handler = Vault_Handlers.Handler_Schema_Validate then
         PG_Data.Schema.Start_Batch
           (Ctx.Schema_Batch, Vault_Schema.Build_Demo_Expected_Schema);
         PG_Data.Schema.Encode_Current_Table
           (Ctx.Schema_Batch, PG_Query, Next.PG_Query_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_Schema_Validate;
         else
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "schema_encode_failed", Head_Only, Next, Resp_Body);
         end if;
         return;
      end if;

      if Match.Handler = Vault_Handlers.Handler_OTP_Request then
         declare
            DTO       : Vault_Handlers.OTP_Request_DTO;
            Id_Rnd    : PG_Wire.Types.Octet_Array (1 .. 16) := [others => 0];
            Sec_Rnd   : PG_Wire.Types.Octet_Array (1 .. 32) := [others => 0];
            Id_Ent    : One_Time_Code.Types.Id_Entropy_Bytes := [others => 0];
            Sec_Ent   : One_Time_Code.Types.Secret_Entropy_Bytes :=
              [others => 0];
            Subj      : One_Time_Code.Types.Bounded_Subject;
            OTP_Stat  : One_Time_Code.Types.OTP_Status;
            Rnd_OK_1  : Boolean;
            Rnd_OK_2  : Boolean;
         begin
            Vault_Handlers.Parse_OTP_Request
              (Head, Request_Body, Body_Overflowed, DTO, OK,
               Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
               Next.HTTP_Status);
            if not OK then
               return;
            end if;

            HTTP2_Webserver.POSIX.Read_Random_Bytes (Id_Rnd, Rnd_OK_1);
            HTTP2_Webserver.POSIX.Read_Random_Bytes (Sec_Rnd, Rnd_OK_2);
            if not Rnd_OK_1 or else not Rnd_OK_2 then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "entropy_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            for I in Id_Ent'Range loop
               Id_Ent (I) := Id_Rnd (I);
            end loop;
            for I in Sec_Ent'Range loop
               Sec_Ent (I) := Sec_Rnd (I);
            end loop;

            Subj := One_Time_Code.Types.Make_Subject
              (Vault_Handlers.Email_Strings.To_String (DTO.Email));
            One_Time_Code.Challenges.Create_Challenge
              (Id_Entropy     => Id_Ent,
               Secret_Entropy => Sec_Ent,
               Subject        => Subj,
               Kind           => One_Time_Code.Types.Kind_Numeric_OTP,
               Now            => Ctx.Now,
               Policy         => Vault_Auth.Demo_OTP_Policy,
               Challenge      => Ctx.OTP_Challenge,
               Raw_Secret     => Ctx.OTP_Raw_Code,
               Status         => OTP_Stat);
            if OTP_Stat /= One_Time_Code.Types.Status_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "otp_create_failed", Head_Only, Next, Resp_Body);
               return;
            end if;

            Ctx.OTP_Email := DTO.Email;
            One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Insert
              (Ctx.OTP_Challenge, PG_Query, Next.PG_Query_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_OTP_Insert;
         end;
         return;
      end if;

      if Match.Handler = Vault_Handlers.Handler_OTP_Verify then
         declare
            DTO  : Vault_Handlers.OTP_Verify_DTO;
            Subj : One_Time_Code.Types.Bounded_Subject;
         begin
            Vault_Handlers.Parse_OTP_Verify
              (Head, Request_Body, Body_Overflowed, DTO, OK,
               Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
               Next.HTTP_Status);
            if not OK then
               return;
            end if;

            Ctx.OTP_Email      := DTO.Email;
            Ctx.OTP_Code_Input := DTO.Code;
            Subj := One_Time_Code.Types.Make_Subject
              (Vault_Handlers.Email_Strings.To_String (DTO.Email));
            One_Time_Code_PG.Store.Encode_Find_Latest_By_Subject
              (Subj, PG_Query, Next.PG_Query_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_OTP_Lookup;
         end;
         return;
      end if;

      --  Authenticated / pipelined endpoints: run split-phase before_auth
      --  BEFORE any session lookup or DB query.
      if Match.Handler = Vault_Handlers.Handler_Create_Item then
         declare
            Err_Buf : HTTP2.Types.Octet_Array
              (1 .. HTTP2_Webserver.App.Max_JSON_Resp_Bytes) := [others => 0];
            Err_Len : Natural := 0;
         begin
            Vault_Handlers.Parse_Create_Item
              (Head, Request_Body, Body_Overflowed, Ctx.Item_Req, OK,
               Ctx.Precheck_Headers, Err_Buf, Err_Len, Ctx.Precheck_Status);
            Ctx.Item_Precheck_OK := OK;
            if not OK then
               Ctx.Precheck_Body_Len :=
                 Natural'Min (Err_Len, Ctx.Precheck_Body'Length);
               if Ctx.Precheck_Body_Len > 0 then
                  Ctx.Precheck_Body (1 .. Ctx.Precheck_Body_Len) :=
                    Err_Buf (1 .. Ctx.Precheck_Body_Len);
               end if;
            end if;
         end;
      elsif Match.Handler = Vault_Handlers.Handler_Batch_Items then
         declare
            Err_Buf : HTTP2.Types.Octet_Array
              (1 .. HTTP2_Webserver.App.Max_JSON_Resp_Bytes) := [others => 0];
            Err_Len : Natural := 0;
         begin
            Vault_Handlers.Parse_Batch_Items
              (Head, Request_Body, Body_Overflowed, Ctx.Batch_Req, OK,
               Ctx.Precheck_Headers, Err_Buf, Err_Len, Ctx.Precheck_Status);
            Ctx.Item_Precheck_OK := OK;
            if not OK then
               Ctx.Precheck_Body_Len :=
                 Natural'Min (Err_Len, Ctx.Precheck_Body'Length);
               if Ctx.Precheck_Body_Len > 0 then
                  Ctx.Precheck_Body (1 .. Ctx.Precheck_Body_Len) :=
                    Err_Buf (1 .. Ctx.Precheck_Body_Len);
               end if;
            end if;
         end;
      end if;

      declare
         Pipe_Ctx : Vault_Auth.Pipeline_Context :=
           Vault_Auth.Empty_Pipeline_Context;
         Cont     : Boolean;
      begin
         Pipe_Ctx.Item_Precheck_OK := Ctx.Item_Precheck_OK;
         Pipe_Ctx.Precheck_Status  := Ctx.Precheck_Status;
         Vault_Auth.Demo_Pipeline.Execute_Before_Auth
           (Pipeline        => Ctx.Match.Pipeline,
            Ctx             => Pipe_Ctx,
            Trace           => Ctx.Pipeline_Trace,
            Should_Continue => Cont);
         if not Cont then
            Next.HTTP_Status   := Ctx.Precheck_Status;
            Next.Resp_Headers  := Ctx.Precheck_Headers;
            Next.Resp_Body_Len := Ctx.Precheck_Body_Len;
            if Ctx.Precheck_Body_Len > 0 then
               Resp_Body (1 .. Ctx.Precheck_Body_Len) :=
                 Ctx.Precheck_Body (1 .. Ctx.Precheck_Body_Len);
            end if;
            return;
         end if;
      end;

      --  Extract session cookie via App_Session_Management.Cookies.
      declare
         Req_Fields : HTTP2.HPACK.Field_List;
         Cookie_Cfg : constant App_Session_Management.Cookies.Cookie_Config :=
           Vault_Auth.Demo_Cookie_Config;
         C_Stat     : App_Session_Management.Types.Session_Status;
         Hash       : App_Session_Management.Types.Token_Hash;
      begin
         Vault_Server.Get_Current_Request_Headers (Req_Fields);
         App_Session_Management.Cookies.Extract_Session_Cookie_From_Headers
           (Fields      => Req_Fields,
            Target_Name => Cookie_Cfg.Name,
            Token       => Ctx.Session_Token,
            Status      => C_Stat);

         if C_Stat /= App_Session_Management.Types.Status_OK
           or else not App_Session_Management.Tokens.Is_Valid_Token
                         (Ctx.Session_Token)
         then
            Execute_Pipeline_And_Dispatch
              (Has_Valid_Session => False,
               Session_Rec       =>
                 App_Session_Management.Lifecycle.Empty_Session,
               Head_Only         => Head_Only,
               Ctx               => Ctx,
               Next              => Next,
               Resp_Body         => Resp_Body,
               PG_Query          => PG_Query,
               Out_Body          => Out_Body);
            return;
         end if;

         App_Session_Management.Tokens.Hash_Token
           (Ctx.Session_Token, Hash, C_Stat);
         if C_Stat /= App_Session_Management.Types.Status_OK then
            Execute_Pipeline_And_Dispatch
              (Has_Valid_Session => False,
               Session_Rec       =>
                 App_Session_Management.Lifecycle.Empty_Session,
               Head_Only         => Head_Only,
               Ctx               => Ctx,
               Next              => Next,
               Resp_Body         => Resp_Body,
               PG_Query          => PG_Query,
               Out_Body          => Out_Body);
            return;
         end if;
         App_Session_Management_PG.Store.PG_Session_Repository.
           Encode_Find_By_Id (Hash, PG_Query, Next.PG_Query_Len, D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Next.Kind      := Action_Query_DB;
         Next.Query_Tag := Tag_Session_Lookup;
      end;
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      D_Stat   : PG_Data.Types.Data_Status;
      Consumed : PG_Wire.Types.Byte_Count;
   begin
      Next      := Default_Next_Action;
      Next.Kind := Action_Respond;
      Resp_Body := [others => 0];

      if not Outcome.Succeeded then
         Fail_JSON
           (Outcome.HTTP_Status,
            Outcome.Error_Code (1 .. Outcome.Error_Len),
            Head_Only, Next, Resp_Body);
         return;
      end if;

      if Query_Tag = Tag_Schema_Validate then
         declare
            S_Res : PG_Data.Schema.Schema_Validation_Result;
         begin
            PG_Data.Schema.Process_Current_Response
              (Ctx.Schema_Batch, PG_Bytes, S_Res, Consumed);
            if not Ctx.Schema_Batch.Completed then
               PG_Data.Schema.Encode_Current_Table
                 (Ctx.Schema_Batch, PG_Query, Next.PG_Query_Len, D_Stat);
               if D_Stat = PG_Data.Types.Data_OK then
                  Next.Kind      := Action_Query_DB;
                  Next.Query_Tag := Tag_Schema_Validate;
               else
                  Fail_JSON
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "schema_encode_failed", Head_Only, Next, Resp_Body);
               end if;
            else
               Vault_Handlers.Write_Schema_Valid_Response
                 (Ctx.Schema_Batch.All_Valid,
                  Ctx.Schema_Batch.Validated,
                  Head_Only,
                  Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
                  Next.HTTP_Status);
            end if;
         end;

      elsif Query_Tag = Tag_OTP_Insert then
         declare
            Ins_Res : One_Time_Code_PG.Store.PG_OTP_Repository.Entity_Result;
            OK      : Boolean;
         begin
            One_Time_Code_PG.Store.PG_OTP_Repository.Decode_Insert_Response
              (PG_Bytes, Ins_Res, Consumed);
            if Ins_Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "otp_insert_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Build_Mailpit_Request
              (Mailpit_Host =>
                 HTTP2_Webserver.Config.To_String (Mailpit_Host_Buf),
               Mailpit_Port => Mailpit_Port_Val,
               Recipient    => Ctx.OTP_Email,
               OTP_Code     => Secret_To_String (Ctx.OTP_Raw_Code),
               Out_Req      => Next.Out_Req,
               Out_Body     => Out_Body,
               Out_Body_Len => Next.Out_Body_Len,
               OK           => OK);
            if not OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "mailpit_build_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind        := Action_Call_HTTP;
            Next.Proto_Pref  := Force_HTTP_1_1;
            Next.Timeout_Ms  := 5_000;
            Next.Request_Tag := HTTP_Tag_Mailpit;
         end;

      elsif Query_Tag = Tag_OTP_Lookup then
         declare
            Res       : One_Time_Code_PG.Store.PG_OTP_Single_Query.
                          Single_Result;
            Presented : One_Time_Code.Types.Bounded_Secret :=
              One_Time_Code.Types.Make_Secret
                (Vault_Handlers.Code_Strings.To_String (Ctx.OTP_Code_Input));
            Updated   : One_Time_Code.Challenges.Challenge_Record;
            Persist   : Boolean;
            V_Stat    : One_Time_Code.Types.OTP_Status;
         begin
            One_Time_Code_PG.Store.PG_OTP_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome = PG_Data.Types.Outcome_Not_Found then
               Fail_JSON
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_not_found", Head_Only, Next, Resp_Body);
               return;
            elsif Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "otp_lookup_failed", Head_Only, Next, Resp_Body);
               return;
            end if;

            One_Time_Code.Challenges.Verify_Challenge_And_Zeroize
              (Challenge        => Res.Item,
               Presented_Secret => Presented,
               Now              => Ctx.Now,
               Updated          => Updated,
               Needs_Persist    => Persist,
               Status           => V_Stat);

            Ctx.OTP_Challenge     := Updated;
            Ctx.OTP_Verify_Status := V_Stat;

            if V_Stat = One_Time_Code.Types.Status_OK then
               One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Update
                 (Updated.Id, Updated, PG_Query, Next.PG_Query_Len, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Fail_JSON
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only, Next, Resp_Body);
                  return;
               end if;
               Next.Kind      := Action_Query_DB;
               Next.Query_Tag := Tag_OTP_Update_OK;
            elsif Persist then
               One_Time_Code_PG.Store.PG_OTP_Repository.Encode_Update
                 (Updated.Id, Updated, PG_Query, Next.PG_Query_Len, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  Fail_JSON
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only, Next, Resp_Body);
                  return;
               end if;
               Next.Kind      := Action_Query_DB;
               Next.Query_Tag := Tag_OTP_Update_Fail;
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Consumed then
               Fail_JSON
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_consumed", Head_Only, Next, Resp_Body);
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Locked then
               Fail_JSON
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_locked", Head_Only, Next, Resp_Body);
            elsif V_Stat = One_Time_Code.Types.Status_Challenge_Expired then
               Fail_JSON
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_expired", Head_Only, Next, Resp_Body);
            else
               Fail_JSON
                 (HTTP2_Router.Types.Status_401_Unauthorized,
                  "otp_invalid_code", Head_Only, Next, Resp_Body);
            end if;
         end;

      elsif Query_Tag = Tag_OTP_Update_Fail then
         if Ctx.OTP_Verify_Status = One_Time_Code.Types.Status_Challenge_Locked
         then
            Fail_JSON
              (HTTP2_Router.Types.Status_401_Unauthorized,
               "otp_locked", Head_Only, Next, Resp_Body);
         else
            Fail_JSON
              (HTTP2_Router.Types.Status_401_Unauthorized,
               "otp_mismatch", Head_Only, Next, Resp_Body);
         end if;

      elsif Query_Tag = Tag_OTP_Update_OK then
         declare
            Rnd    : PG_Wire.Types.Octet_Array (1 .. 32) := [others => 0];
            Ent    : App_Session_Management.Tokens.Entropy_Bytes :=
              [others => 0];
            Rnd_OK : Boolean;
            Subj   : constant App_Session_Management.Types.Bounded_Subject :=
              App_Session_Management.Types.Make_Subject
                (Vault_Handlers.Email_Strings.To_String (Ctx.OTP_Email));
            S_Stat : App_Session_Management.Types.Session_Status;
         begin
            HTTP2_Webserver.POSIX.Read_Random_Bytes (Rnd, Rnd_OK);
            if not Rnd_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "entropy_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            for I in Ent'Range loop
               Ent (I) := Rnd (I);
            end loop;

            App_Session_Management.Lifecycle.Create_Session
              (Entropy      => Ent,
               Subject      => Subj,
               Has_Metadata => False,
               Metadata     => App_Session_Management.Types.Empty_Metadata,
               Now          => Ctx.Now,
               Policy       => Vault_Auth.Demo_Session_Policy,
               Session      => Ctx.Session_Rec,
               Raw_Token    => Ctx.Session_Token,
               Status       => S_Stat);
            if S_Stat /= App_Session_Management.Types.Status_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_create_failed", Head_Only, Next, Resp_Body);
               return;
            end if;

            App_Session_Management_PG.Store.PG_Session_Repository.Encode_Insert
              (Ctx.Session_Rec, PG_Query, Next.PG_Query_Len, D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "db_encode_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_Session_Insert;
         end;

      elsif Query_Tag = Tag_Session_Insert then
         declare
            Ins_Res  : App_Session_Management_PG.Store.PG_Session_Repository.
                         Entity_Result;
            Set_Hdr  : App_Session_Management.Types.Bounded_Set_Cookie;
            C_Stat   : App_Session_Management.Types.Session_Status;
            TTL      : constant App_Session_Management.Types.Duration_Seconds
              := App_Session_Management.Lifecycle.Remaining_TTL
                   (Ctx.Session_Rec, Ctx.Now);
         begin
            App_Session_Management_PG.Store.PG_Session_Repository.
              Decode_Insert_Response (PG_Bytes, Ins_Res, Consumed);
            if Ins_Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_insert_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            App_Session_Management.Cookies.Format_Set_Cookie
              (Config  => Vault_Auth.Demo_Cookie_Config,
               Token   => Ctx.Session_Token,
               Max_Age => TTL,
               Header  => Set_Hdr,
               Status  => C_Stat);
            if C_Stat /= App_Session_Management.Types.Status_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "cookie_format_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Session_Auth_Response
              (Ctx.OTP_Email, Set_Hdr, Head_Only,
               Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
               Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Session_Lookup then
         declare
            Res      : App_Session_Management_PG.Store.PG_Session_Repository.
                         Entity_Result;
            Updated  : App_Session_Management.Lifecycle.Session_Record :=
              App_Session_Management.Lifecycle.Empty_Session;
            Persist  : Boolean := False;
            Val_Stat : App_Session_Management.Types.Session_Status;
            Valid    : Boolean := False;
         begin
            App_Session_Management_PG.Store.PG_Session_Repository.
              Decode_Find_By_Id_Response (PG_Bytes, Res, Consumed);
            if Res.Outcome = PG_Data.Types.Outcome_OK then
               App_Session_Management.Lifecycle.Validate_Session
                 (Session         => Res.Entity,
                  Presented_Token => Ctx.Session_Token,
                  Now             => Ctx.Now,
                  Policy          => Vault_Auth.Demo_Session_Policy,
                  Updated         => Updated,
                  Needs_Persist   => Persist,
                  Status          => Val_Stat);
               if Val_Stat = App_Session_Management.Types.Status_OK then
                  Valid           := True;
                  Ctx.Session_Rec := Updated;
               end if;
            end if;

            Execute_Pipeline_And_Dispatch
              (Has_Valid_Session => Valid,
               Session_Rec       => Updated,
               Head_Only         => Head_Only,
               Ctx               => Ctx,
               Next              => Next,
               Resp_Body         => Resp_Body,
               PG_Query          => PG_Query,
               Out_Body          => Out_Body);
         end;

      elsif Query_Tag = Tag_Session_Revoke then
         declare
            Upd_Res : App_Session_Management_PG.Store.PG_Session_Repository.
                        Entity_Result;
            Set_Hdr : App_Session_Management.Types.Bounded_Set_Cookie;
            C_Stat  : App_Session_Management.Types.Session_Status;
         begin
            App_Session_Management_PG.Store.PG_Session_Repository.
              Decode_Update_Response (PG_Bytes, Upd_Res, Consumed);
            if Upd_Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "session_revoke_db_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            App_Session_Management.Cookies.Format_Expired_Set_Cookie
              (Vault_Auth.Demo_Cookie_Config, Set_Hdr, C_Stat);
            if C_Stat /= App_Session_Management.Types.Status_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "cookie_format_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Logout_Response
              (Set_Hdr, Head_Only,
               Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
               Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Item_Insert then
         declare
            Res : Vault_Schema.Int64_Single_Query.Single_Result;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "item_insert_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Item_Created_Response
              (Item_ID     => Res.Item,
               Subject     => Ctx.Principal_Subject,
               Item        => Ctx.Item_Req,
               Enriched    => Ctx.Enrich_Res,
               Trace       => Ctx.Pipeline_Trace,
               Head_Only   => Head_Only,
               Headers     => Next.Resp_Headers,
               Body_Buf    => Resp_Body,
               Body_Len    => Next.Resp_Body_Len,
               HTTP_Status => Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Admin_Count then
         declare
            Res : Vault_Schema.Int64_Single_Query.Single_Result;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "admin_count_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Admin_Audit_Response
              (Subject     => Ctx.Principal_Subject,
               Total_Items => Res.Item,
               Head_Only   => Head_Only,
               Headers     => Next.Resp_Headers,
               Body_Buf    => Resp_Body,
               Body_Len    => Next.Resp_Body_Len,
               HTTP_Status => Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Item_Get then
         declare
            Res : Vault_Schema.Vault_Item_Single_Query.Single_Result;
         begin
            Vault_Schema.Vault_Item_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome = PG_Data.Types.Outcome_Not_Found then
               Fail_JSON
                 (HTTP2_Router.Types.Status_404_Not_Found,
                  "item_not_found", Head_Only, Next, Resp_Body);
               return;
            elsif Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "item_get_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Item_Found_Response
              (Row         => Res.Item,
               Head_Only   => Head_Only,
               Headers     => Next.Resp_Headers,
               Body_Buf    => Resp_Body,
               Body_Len    => Next.Resp_Body_Len,
               HTTP_Status => Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Items_List then
         declare
            Res : Vault_Schema.Int64_Single_Query.Single_Result;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome /= PG_Data.Types.Outcome_OK then
               Fail_JSON
                 (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                  "items_list_failed", Head_Only, Next, Resp_Body);
               return;
            end if;
            Vault_Handlers.Write_Items_Query_Response
              (Min_Risk       => Ctx.Query_Min_Risk,
               Limit_Val      => Ctx.Query_Limit,
               Matching_Count => Res.Item,
               Head_Only      => Head_Only,
               Headers        => Next.Resp_Headers,
               Body_Buf       => Resp_Body,
               Body_Len       => Next.Resp_Body_Len,
               HTTP_Status    => Next.HTTP_Status);
         end;

      elsif Query_Tag = Tag_Tx_Begin then
         if not Outcome.In_Transaction or else Outcome.Tx_Failed then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "tx_begin_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Vault_Schema.Encode_Insert_Vault_Item
           (Owner          => Subject_To_String (Ctx.Principal_Subject),
            Title          =>
              Vault_Handlers.Title_Strings.To_String
                (Ctx.Batch_Req.First_Title),
            Body_Text      => "batch-item-1",
            Enrichment_Tag => "batch-tx",
            Risk_Score     => 10,
            Output         => PG_Query,
            Last           => Next.PG_Query_Len,
            Status         => D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Next.Kind      := Action_Tx_Rollback;
            Next.Query_Tag := Tag_Tx_Rollback;
            return;
         end if;
         Next.Kind      := Action_Tx_Query;
         Next.Query_Tag := Tag_Tx_Insert_1;

      elsif Query_Tag = Tag_Tx_Insert_1 then
         declare
            Res : Vault_Schema.Int64_Single_Query.Single_Result;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome /= PG_Data.Types.Outcome_OK
              or else Outcome.Tx_Failed
            then
               Next.Kind      := Action_Tx_Rollback;
               Next.Query_Tag := Tag_Tx_Rollback;
               return;
            end if;
            Ctx.Batch_First_ID := Res.Item;
            Vault_Schema.Encode_Insert_Vault_Item
              (Owner          => Subject_To_String (Ctx.Principal_Subject),
               Title          =>
                 Vault_Handlers.Title_Strings.To_String
                   (Ctx.Batch_Req.Second_Title),
               Body_Text      => "batch-item-2",
               Enrichment_Tag => "batch-tx",
               Risk_Score     => 20,
               Output         => PG_Query,
               Last           => Next.PG_Query_Len,
               Status         => D_Stat);
            if D_Stat /= PG_Data.Types.Data_OK then
               Next.Kind      := Action_Tx_Rollback;
               Next.Query_Tag := Tag_Tx_Rollback;
               return;
            end if;
            Next.Kind      := Action_Tx_Query;
            Next.Query_Tag := Tag_Tx_Insert_2;
         end;

      elsif Query_Tag = Tag_Tx_Insert_2 then
         declare
            Res : Vault_Schema.Int64_Single_Query.Single_Result;
         begin
            Vault_Schema.Int64_Single_Query.Decode_Response
              (PG_Bytes, Res, Consumed, Expect_Describe => True);
            if Res.Outcome /= PG_Data.Types.Outcome_OK
              or else Outcome.Tx_Failed
            then
               Next.Kind      := Action_Tx_Rollback;
               Next.Query_Tag := Tag_Tx_Rollback;
               return;
            end if;
            Ctx.Batch_Second_ID := Res.Item;
            if Ctx.Batch_Req.Simulate_Rollback then
               Next.Kind      := Action_Tx_Rollback;
               Next.Query_Tag := Tag_Tx_Rollback;
            else
               Next.Kind      := Action_Tx_Commit;
               Next.Query_Tag := Tag_Tx_Commit;
            end if;
         end;

      elsif Query_Tag = Tag_Tx_Commit then
         Vault_Handlers.Write_Batch_Items_Response
           (Committed   => True,
            First_ID    => Ctx.Batch_First_ID,
            Second_ID   => Ctx.Batch_Second_ID,
            Head_Only   => Head_Only,
            Headers     => Next.Resp_Headers,
            Body_Buf    => Resp_Body,
            Body_Len    => Next.Resp_Body_Len,
            HTTP_Status => Next.HTTP_Status);

      elsif Query_Tag = Tag_Tx_Rollback then
         Vault_Handlers.Write_Batch_Items_Response
           (Committed   => False,
            First_ID    => Ctx.Batch_First_ID,
            Second_ID   => Ctx.Batch_Second_ID,
            Head_Only   => Head_Only,
            Headers     => Next.Resp_Headers,
            Body_Buf    => Resp_Body,
            Body_Len    => Next.Resp_Body_Len,
            HTTP_Status => Next.HTTP_Status);

      else
         Fail_JSON
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_query_tag", Head_Only, Next, Resp_Body);
      end if;
   end On_DB_Reply;

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Vault_Context;
      Next          : out Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Out_Body);
      D_Stat : PG_Data.Types.Data_Status;
      OK     : Boolean;
   begin
      Next      := Default_Next_Action;
      Next.Kind := Action_Respond;
      Resp_Body := [others => 0];

      if Request_Tag = HTTP_Tag_Mailpit then
         if not Outcome.Succeeded then
            Fail_JSON
              (HTTP2_Router.Types.Status_503_Service_Unavailable,
               "mailpit_unavailable", Head_Only, Next, Resp_Body);
            return;
         end if;
         if Outcome.Resp_Head.Status_Code < 200
           or else Outcome.Resp_Head.Status_Code >= 300
         then
            Fail_JSON
              (502, "mailpit_rejected", Head_Only, Next, Resp_Body);
            return;
         end if;
         Vault_Handlers.Write_OTP_Sent_Response
           (Ctx.OTP_Email, Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);

      elsif Request_Tag = HTTP_Tag_Enrichment then
         if not Outcome.Succeeded then
            Fail_JSON
              (HTTP2_Router.Types.Status_503_Service_Unavailable,
               "upstream_unavailable", Head_Only, Next, Resp_Body);
            return;
         end if;
         if Outcome.Resp_Head.Status_Code /= 200 then
            Fail_JSON
              (502, "upstream_error", Head_Only, Next, Resp_Body);
            return;
         end if;
         Vault_Handlers.Parse_Enrich_Result
           (Upstream_Body, Ctx.Enrich_Res, OK);
         if not OK then
            Fail_JSON
              (502, "upstream_bad_response", Head_Only, Next, Resp_Body);
            return;
         end if;

         Vault_Schema.Encode_Insert_Vault_Item
           (Owner          => Subject_To_String (Ctx.Principal_Subject),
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
            Last           => Next.PG_Query_Len,
            Status         => D_Stat);
         if D_Stat /= PG_Data.Types.Data_OK then
            Fail_JSON
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
            return;
         end if;
         Next.Kind      := Action_Query_DB;
         Next.Query_Tag := Tag_Item_Insert;

      else
         Fail_JSON
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_http_tag", Head_Only, Next, Resp_Body);
      end if;
   end On_HTTP_Reply;

end Vault_Callbacks;
