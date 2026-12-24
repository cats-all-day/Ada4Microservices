--  Generic session-backed identity provider that populates a private, verified
--  Authenticated_Principal from a validated session (e.g. from
--  app_session_management) via a per-request app-supplied Lookup_Grants hook.
--  Future JWT/OIDC providers can plug in as sibling child packages under
--  App_Auth.Principal without coupling http2_router to session storage.

with App_Auth.Types; use App_Auth.Types;

generic
   type Session_Type is private;
   type Timestamp_Type is private;

   --  Returns True iff the session satisfies its lifecycle invariants, is not
   --  revoked, and is not expired at Now.
   with function Is_Session_Active
     (Session : Session_Type;
      Now     : Timestamp_Type) return Boolean;

   --  Extracts the session's subject into App_Auth.Types.Bounded_Subject.
   with procedure Extract_Subject
     (Session : Session_Type;
      Subject : out Bounded_Subject;
      OK      : out Boolean);

   --  Per-request application-supplied hook mapping Subject to its bounded
   --  Grant_Set (e.g. loaded from a database, cache, or static role table).
   with procedure Lookup_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean);
package App_Auth.Principal.Session_Provider
  with Pure, SPARK_Mode => On
is
   --  Authenticates a validated session and populates Principal with its
   --  Subject and looked-up Grant_Set. Fails closed on inactive session,
   --  invalid subject, or failed/invalid grant lookup.
   procedure Authenticate_Session
     (Session   : Session_Type;
      Now       : Timestamp_Type;
      Principal : out Authenticated_Principal;
      Status    : out Auth_Status)
     with Post =>
       (if Status = Auth_OK then
          Is_Authenticated (Principal)
          and then Principal_Source (Principal) = Source_Session
        else
          not Is_Authenticated (Principal)
          and then Principal = Unauthenticated_Principal);

end App_Auth.Principal.Session_Provider;
