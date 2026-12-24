--  Implementation of App_Auth.Principal.Session_Provider.

package body App_Auth.Principal.Session_Provider
  with SPARK_Mode => On
is
   procedure Authenticate_Session
     (Session   : Session_Type;
      Now       : Timestamp_Type;
      Principal : out Authenticated_Principal;
      Status    : out Auth_Status)
   is
      Subj         : Bounded_Subject;
      Subj_OK      : Boolean;
      Grants       : Grant_Set;
      Grants_Found : Boolean;
   begin
      Principal := Unauthenticated_Principal;

      if not Is_Session_Active (Session, Now) then
         Status := Auth_Unauthenticated;
         return;
      end if;

      Extract_Subject (Session, Subj, Subj_OK);
      if not Subj_OK or else not Is_Valid_Subject (Subj) then
         Status := Auth_Invalid_Subject;
         return;
      end if;

      Lookup_Grants (Subj, Grants, Grants_Found);
      if not Grants_Found or else not Is_Valid_Grant_Set (Grants) then
         Status := Auth_Grant_Lookup_Failed;
         return;
      end if;

      Principal :=
        (Authenticated => True,
         Source        => Source_Session,
         Subject       => Subj,
         Grants        => Grants);
      Status := Auth_OK;
   end Authenticate_Session;

end App_Auth.Principal.Session_Provider;
