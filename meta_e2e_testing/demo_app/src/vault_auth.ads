--  Pure SPARK Gold authentication, grant lookup, cookie/session/OTP policies,
--  and three-phase HTTP2_Router.Pipeline.Runner instantiation for vault_api.

with App_Auth.Types;                   use App_Auth.Types;
with App_Auth.Principal;               use App_Auth.Principal;
with App_Auth.Principal.Session_Provider;
with App_Session_Management.Types;
with App_Session_Management.Lifecycle;
with App_Session_Management.Cookies;
with One_Time_Code.Challenges;
with HTTP2_Router.Types;               use HTTP2_Router.Types;
with HTTP2_Router.Pipeline;            use HTTP2_Router.Pipeline;
with HTTP2_Router.Pipeline.Runner;

package Vault_Auth
  with SPARK_Mode => On
is
   Step_Validate_Item_Precheck : constant Middleware_Step_ID := 1;
   Step_After_Auth_Audit       : constant Middleware_Step_ID := 2;

   function Demo_Cookie_Config
     return App_Session_Management.Cookies.Cookie_Config
     with Post =>
       App_Session_Management.Cookies.Is_Valid_Cookie_Config
         (Demo_Cookie_Config'Result);

   Demo_Session_Policy : constant
     App_Session_Management.Lifecycle.Session_Policy :=
       (Absolute_TTL_Seconds      => 3_600,
        Idle_TTL_Seconds          => 1_800,
        Sliding_Enabled           => True,
        Renewal_Threshold_Seconds => 300);

   Demo_OTP_Policy : constant One_Time_Code.Challenges.Challenge_Policy :=
     (TTL_Seconds  => 300,
      Max_Attempts => 3);

   function Is_Demo_Session_Active
     (Session : App_Session_Management.Lifecycle.Session_Record;
      Now     : App_Session_Management.Types.Timestamp_Seconds) return Boolean;

   procedure Extract_Demo_Subject
     (Session : App_Session_Management.Lifecycle.Session_Record;
      Subject : out Bounded_Subject;
      OK      : out Boolean);

   procedure Lookup_Demo_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
     with Post => (if Found then Is_Valid_Grant_Set (Grants));

   package Demo_Session_Provider is new App_Auth.Principal.Session_Provider
     (Session_Type      => App_Session_Management.Lifecycle.Session_Record,
      Timestamp_Type    => App_Session_Management.Types.Timestamp_Seconds,
      Is_Session_Active => Is_Demo_Session_Active,
      Extract_Subject   => Extract_Demo_Subject,
      Lookup_Grants     => Lookup_Demo_Grants);

   type Pipeline_Context is record
      Has_Valid_Session : Boolean := False;
      Session           : App_Session_Management.Lifecycle.Session_Record :=
        App_Session_Management.Lifecycle.Empty_Session;
      Now               : App_Session_Management.Types.Timestamp_Seconds := 0;
      Item_Precheck_OK  : Boolean := True;
      Precheck_Status   : HTTP_Status_Code := Status_200_OK;
      Before_Ran        : Boolean := False;
      After_Ran         : Boolean := False;
      Handler_Ran       : Boolean := False;
      Principal_Subject : Bounded_Subject := Empty_Subject;
      Principal_Grants  : Grant_Set := Empty_Grant_Set;
   end record;

   Empty_Pipeline_Context : constant Pipeline_Context :=
     (Has_Valid_Session => False,
      Session           => App_Session_Management.Lifecycle.Empty_Session,
      Now               => 0,
      Item_Precheck_OK  => True,
      Precheck_Status   => Status_200_OK,
      Before_Ran        => False,
      After_Ran         => False,
      Handler_Ran       => False,
      Principal_Subject => Empty_Subject,
      Principal_Grants  => Empty_Grant_Set);

   procedure Run_Before_Auth
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Pipeline_Context;
      Decision : out Step_Decision);

   procedure Authenticate_Pipeline_Request
     (Ctx       : in out Pipeline_Context;
      Principal : out Authenticated_Principal);

   procedure Run_After_Auth
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Pipeline_Context;
      Decision  : out Step_Decision);

   procedure Invoke_Pipeline_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Pipeline_Context;
      HTTP_Status : out HTTP_Status_Code);

   package Demo_Pipeline is new HTTP2_Router.Pipeline.Runner
     (Request_Context      => Pipeline_Context,
      Run_Before_Auth_Step => Run_Before_Auth,
      Authenticate_Request => Authenticate_Pipeline_Request,
      Run_After_Auth_Step  => Run_After_Auth,
      Invoke_Handler       => Invoke_Pipeline_Handler);

   function Build_Items_Pipeline return Route_Pipeline;
   function Build_Admin_Pipeline return Route_Pipeline;
   function Build_Me_Pipeline return Route_Pipeline;

end Vault_Auth;
