--  Unified continuation callbacks and global outer bookends for vault_api
--  (SPARK_Mode => Off runtime boundary).

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with HTTP2_Router.Pipeline;
with PG_Wire.Types;
with PG_Data.Schema;
with App_Auth.Types;
with App_Session_Management.Types;
with App_Session_Management.Lifecycle;
with One_Time_Code.Types;
with One_Time_Code.Challenges;
with HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server;
with Vault_Handlers;

package Vault_Callbacks
  with SPARK_Mode => Off
is
   type Vault_Context is record
      Match             : HTTP2_Router.Dispatch.Match_Result;
      Head              : HTTP2_Router.Types.Request_Head :=
        HTTP2_Router.Types.Empty_Request_Head;
      Now               : App_Session_Management.Types.Timestamp_Seconds := 0;
      Schema_Batch      : PG_Data.Schema.Schema_Batch_Validator;
      OTP_Email         : Vault_Handlers.Email_Strings.Bounded_String :=
        Vault_Handlers.Email_Strings.Empty_String;
      OTP_Code_Input    : Vault_Handlers.Code_Strings.Bounded_String :=
        Vault_Handlers.Code_Strings.Empty_String;
      OTP_Raw_Code      : One_Time_Code.Types.Bounded_Secret :=
        One_Time_Code.Types.Empty_Secret;
      OTP_Challenge     : One_Time_Code.Challenges.Challenge_Record :=
        One_Time_Code.Challenges.Empty_Challenge;
      OTP_Verify_Status : One_Time_Code.Types.OTP_Status :=
        One_Time_Code.Types.Status_OK;
      Session_Token     : App_Session_Management.Types.Bounded_Token :=
        App_Session_Management.Types.Empty_Token;
      Session_Rec       : App_Session_Management.Lifecycle.Session_Record :=
        App_Session_Management.Lifecycle.Empty_Session;
      Item_Precheck_OK  : Boolean := True;
      Precheck_Status   : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_200_OK;
      Precheck_Headers  : HTTP2.HPACK.Field_List :=
        HTTP2.HPACK.Empty_Field_List;
      Precheck_Body     : HTTP2.Types.Octet_Array (1 .. 512) := [others => 0];
      Precheck_Body_Len : Natural := 0;
      Item_Req          : Vault_Handlers.Create_Item_DTO :=
        Vault_Handlers.Default_Create_Item;
      Batch_Req         : Vault_Handlers.Batch_Items_DTO :=
        Vault_Handlers.Default_Batch_Items;
      Batch_First_ID    : Interfaces.Integer_64 := 0;
      Batch_Second_ID   : Interfaces.Integer_64 := 0;
      Query_Min_Risk    : Interfaces.Integer_32 := 0;
      Query_Limit       : Interfaces.Integer_64 := 20;
      Enrich_Res        : Vault_Handlers.Enrich_Result_DTO :=
        Vault_Handlers.Default_Enrich_Result;
      Principal_Subject : App_Auth.Types.Bounded_Subject :=
        App_Auth.Types.Empty_Subject;
      Principal_Grants  : App_Auth.Types.Grant_Set :=
        App_Auth.Types.Empty_Grant_Set;
      Pipeline_Trace    : HTTP2_Router.Pipeline.Execution_Trace;
   end record;

   Empty_Vault_Context : constant Vault_Context := (others => <>);

   package Vault_Server is new HTTP2_Webserver.Server
     (Stream_Context => Vault_Context,
      Empty_Context  => Empty_Vault_Context);

   procedure Configure_Upstreams;

   procedure On_Request_Enter
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision);

   procedure On_Response_Emit
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info);

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Vault_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Vault_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

end Vault_Callbacks;
