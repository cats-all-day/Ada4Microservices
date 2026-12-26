--  Pure SPARK Gold implementation of Vault_Auth.

with Interfaces;
with HTTP2_Router.Auth; use HTTP2_Router.Auth;

package body Vault_Auth
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   function Demo_Cookie_Config
     return App_Session_Management.Cookies.Cookie_Config
   is
      Name : constant App_Session_Management.Types.Bounded_Cookie_Name :=
        App_Session_Management.Types.Make_Cookie_Name ("ada4m_session");
      Path : constant App_Session_Management.Types.Bounded_Cookie_Path :=
        App_Session_Management.Types.Make_Cookie_Path ("/");
   begin
      return
        (Name       => Name,
         Path       => Path,
         Has_Domain => False,
         Domain     => App_Session_Management.Types.Empty_Cookie_Domain,
         Secure     => False,
         Http_Only  => True,
         Same_Site  => App_Session_Management.Cookies.SameSite_Lax);
   end Demo_Cookie_Config;

   function Is_Demo_Session_Active
     (Session : App_Session_Management.Lifecycle.Session_Record;
      Now     : App_Session_Management.Types.Timestamp_Seconds) return Boolean
   is
   begin
      return App_Session_Management.Lifecycle.Session_Invariant (Session)
        and then not Session.Revoked
        and then not App_Session_Management.Lifecycle.Is_Expired
                       (Session, Now);
   end Is_Demo_Session_Active;

   procedure Extract_Demo_Subject
     (Session : App_Session_Management.Lifecycle.Session_Record;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
   is
   begin
      Subject := Empty_Subject;
      OK      := False;
      if not App_Session_Management.Types.Is_Valid_Subject (Session.Subject)
      then
         return;
      end if;

      Subject.Length := Session.Subject.Length;
      for I in 1 .. Session.Subject.Length loop
         pragma Loop_Invariant (Subject.Length = Session.Subject.Length);
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Is_Visible_ASCII_No_Space (Subject.Data (K)));
         Subject.Data (I) := Session.Subject.Data (I);
      end loop;
      OK := True;
   end Extract_Demo_Subject;

   function Subject_Equals_Literal
     (Subj : Bounded_Subject;
      Lit  : String) return Boolean;

   function Subject_Equals_Literal
     (Subj : Bounded_Subject;
      Lit  : String) return Boolean
   is
   begin
      if Subj.Length /= Lit'Length then
         return False;
      end if;
      for I in 1 .. Subj.Length loop
         if Subj.Data (I) /=
            Interfaces.Unsigned_8 (Character'Pos (Lit (Lit'First + I - 1)))
         then
            return False;
         end if;
      end loop;
      return True;
   end Subject_Equals_Literal;

   procedure Lookup_Demo_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
   is
      S : Auth_Status;
   begin
      Grants := Empty_Grant_Set;
      Found  := False;
      if not Is_Valid_Subject (Subject) then
         return;
      end if;

      Add_Grant (Grants, Make_Grant ("items:read"), S);
      if S /= Auth_OK then
         return;
      end if;

      if Subject_Equals_Literal (Subject, "readonly@example.com") then
         Found := True;
         return;
      end if;

      Add_Grant (Grants, Make_Grant ("items:write"), S);
      if S /= Auth_OK then
         return;
      end if;

      if Subject_Equals_Literal (Subject, "admin@example.com") then
         Add_Grant (Grants, Make_Grant ("admin:read"), S);
         if S /= Auth_OK then
            return;
         end if;
      end if;

      Found := True;
   end Lookup_Demo_Grants;

   procedure Run_Before_Auth
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Pipeline_Context;
      Decision : out Step_Decision)
   is
   begin
      Ctx.Before_Ran := True;
      if Step_ID = Step_Validate_Item_Precheck then
         if not Ctx.Item_Precheck_OK then
            Decision := Reject_Decision (Ctx.Precheck_Status);
            return;
         end if;
      end if;
      Decision := Continue_Decision;
   end Run_Before_Auth;

   procedure Authenticate_Pipeline_Request
     (Ctx       : in out Pipeline_Context;
      Principal : out Authenticated_Principal)
   is
      Stat : Auth_Status;
   begin
      Principal := Unauthenticated_Principal;
      if not Ctx.Has_Valid_Session then
         return;
      end if;
      Demo_Session_Provider.Authenticate_Session
        (Session   => Ctx.Session,
         Now       => Ctx.Now,
         Principal => Principal,
         Status    => Stat);
      if Stat /= Auth_OK then
         Principal := Unauthenticated_Principal;
         Ctx.Principal_Subject := Empty_Subject;
      else
         Ctx.Principal_Subject := Principal_Subject (Principal);
      end if;
   end Authenticate_Pipeline_Request;

   procedure Run_After_Auth
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Pipeline_Context;
      Decision  : out Step_Decision)
   is
      pragma Unreferenced (Step_ID);
   begin
      Ctx.After_Ran := True;
      if Is_Authenticated (Principal) then
         Ctx.Principal_Subject := Principal_Subject (Principal);
         Ctx.Principal_Grants  := Principal_Grants (Principal);
         Decision := Continue_Decision;
      else
         Decision := Reject_Decision (Status_401_Unauthorized);
      end if;
   end Run_After_Auth;

   procedure Invoke_Pipeline_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Pipeline_Context;
      HTTP_Status : out HTTP_Status_Code)
   is
      pragma Unreferenced (Handler);
   begin
      Ctx.Handler_Ran := True;
      if Is_Authenticated (Principal) then
         Ctx.Principal_Subject := Principal_Subject (Principal);
         Ctx.Principal_Grants  := Principal_Grants (Principal);
      end if;
      HTTP_Status := Status_200_OK;
   end Invoke_Pipeline_Handler;

   function Build_Items_Pipeline return Route_Pipeline is
      Before : Before_Auth_Chain := Empty_Before_Auth_Chain;
      After  : After_Auth_Chain  := Empty_After_Auth_Chain;
      OK     : Boolean;
   begin
      Add_Before_Auth_Step (Before, Step_Validate_Item_Precheck, OK);
      pragma Assert (OK);
      Add_After_Auth_Step (After, Step_After_Auth_Audit, OK);
      pragma Assert (OK);
      return Make_Pipeline
        (During_Auth => Require_Grant_Policy (Make_Grant ("items:write")),
         Before_Auth => Before,
         After_Auth  => After);
   end Build_Items_Pipeline;

   function Build_Admin_Pipeline return Route_Pipeline is
      After : After_Auth_Chain := Empty_After_Auth_Chain;
      OK    : Boolean;
   begin
      Add_After_Auth_Step (After, Step_After_Auth_Audit, OK);
      pragma Assert (OK);
      return Make_Pipeline
        (During_Auth => Require_Grant_Policy (Make_Grant ("admin:read")),
         Before_Auth => Empty_Before_Auth_Chain,
         After_Auth  => After);
   end Build_Admin_Pipeline;

   function Build_Me_Pipeline return Route_Pipeline is
      After : After_Auth_Chain := Empty_After_Auth_Chain;
      OK    : Boolean;
   begin
      Add_After_Auth_Step (After, Step_After_Auth_Audit, OK);
      pragma Assert (OK);
      return Make_Pipeline
        (During_Auth => Authenticated_Route_Policy,
         Before_Auth => Empty_Before_Auth_Chain,
         After_Auth  => After);
   end Build_Me_Pipeline;

end Vault_Auth;
