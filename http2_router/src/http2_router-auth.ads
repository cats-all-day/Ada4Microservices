--  Route-level fail-closed authorization policies, evaluation against
--  App_Auth.Principal.Authenticated_Principal, and RFC 9110 401/403 HTTP/2
--  error response builders. Public routes MUST explicitly declare
--  Public_Route_Policy; default policy is Auth_Deny_By_Default.

with HTTP2.Types;
with HTTP2.HPACK;
with App_Auth.Types;     use App_Auth.Types;
with App_Auth.Principal; use App_Auth.Principal;
with HTTP2_Router.Types; use HTTP2_Router.Types;

package HTTP2_Router.Auth
  with Pure, SPARK_Mode => On
is
   type Route_Auth_Mode is
     (Auth_Deny_By_Default,
      Auth_Public_Explicit,
      Auth_Require_Authenticated,
      Auth_Require_All_Grants,
      Auth_Require_Any_Grant);

   type Route_Auth_Policy is record
      Mode            : Route_Auth_Mode := Auth_Deny_By_Default;
      Required_Grants : Grant_Set       :=
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0);
   end record;

   --  Fail-closed default policy: never implicitly public.
   Default_Deny_Policy : constant Route_Auth_Policy :=
     (Mode            => Auth_Deny_By_Default,
      Required_Grants =>
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0));

   --  Explicit opt-in for unauthenticated public routes (e.g. /healthz).
   Public_Route_Policy : constant Route_Auth_Policy :=
     (Mode            => Auth_Public_Explicit,
      Required_Grants =>
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0));

   --  Requires any verified Authenticated_Principal regardless of grants.
   Authenticated_Route_Policy : constant Route_Auth_Policy :=
     (Mode            => Auth_Require_Authenticated,
      Required_Grants =>
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0));

   function Is_Explicitly_Public (Policy : Route_Auth_Policy) return Boolean
   is (Policy.Mode = Auth_Public_Explicit
       and then Policy.Required_Grants.Count = 0);

   function Is_Valid_Policy (Policy : Route_Auth_Policy) return Boolean is
     (case Policy.Mode is
        when Auth_Deny_By_Default =>
           False,
        when Auth_Public_Explicit | Auth_Require_Authenticated =>
           Policy.Required_Grants.Count = 0,
        when Auth_Require_All_Grants | Auth_Require_Any_Grant =>
           Policy.Required_Grants.Count >= 1
           and then Is_Valid_Grant_Set (Policy.Required_Grants));

   function Require_Grant_Policy
     (Grant : Bounded_Grant) return Route_Auth_Policy
     with Post =>
       (if Is_Valid_Grant (Grant) then
          Require_Grant_Policy'Result.Mode = Auth_Require_All_Grants
          and then Is_Valid_Policy (Require_Grant_Policy'Result)
          and then App_Auth.Types.Has_Grant
                     (Require_Grant_Policy'Result.Required_Grants, Grant)
        else
          Require_Grant_Policy'Result = Default_Deny_Policy);

   function Require_All_Grants_Policy
     (Required : Grant_Set) return Route_Auth_Policy
     with Post =>
       (if Required.Count >= 1 and then Is_Valid_Grant_Set (Required) then
          Require_All_Grants_Policy'Result.Mode = Auth_Require_All_Grants
          and then Is_Valid_Policy (Require_All_Grants_Policy'Result)
          and then Require_All_Grants_Policy'Result.Required_Grants = Required
        else
          Require_All_Grants_Policy'Result = Default_Deny_Policy);

   function Require_Any_Grant_Policy
     (Required : Grant_Set) return Route_Auth_Policy
     with Post =>
       (if Required.Count >= 1 and then Is_Valid_Grant_Set (Required) then
          Require_Any_Grant_Policy'Result.Mode = Auth_Require_Any_Grant
          and then Is_Valid_Policy (Require_Any_Grant_Policy'Result)
          and then Require_Any_Grant_Policy'Result.Required_Grants = Required
        else
          Require_Any_Grant_Policy'Result = Default_Deny_Policy);

   type Auth_Decision_Kind is
     (Decision_Allow,
      Decision_Unauthorized,
      Decision_Forbidden);

   type Auth_Decision is record
      Kind        : Auth_Decision_Kind := Decision_Forbidden;
      HTTP_Status : HTTP_Status_Code   := Status_403_Forbidden;
      Status      : Auth_Status        := Auth_Forbidden;
   end record;

   --  Evaluates Policy against Principal with strict fail-closed semantics:
   --  - Only explicitly public routes allow unauthenticated requests.
   --  - All non-public routes reject unauthenticated requests with 401.
   --  - Authenticated requests missing required grants (or hitting a
   --    default-deny / invalid policy) are rejected with 403.
   procedure Evaluate_Route_Auth
     (Policy    : Route_Auth_Policy;
      Principal : Authenticated_Principal;
      Decision  : out Auth_Decision)
     with Contract_Cases =>
       (Is_Explicitly_Public (Policy) =>
          Decision.Kind = Decision_Allow
          and then Decision.HTTP_Status = Status_200_OK
          and then Decision.Status = Auth_OK,

        not Is_Explicitly_Public (Policy)
        and then not Is_Authenticated (Principal) =>
          Decision.Kind = Decision_Unauthorized
          and then Decision.HTTP_Status = Status_401_Unauthorized
          and then Decision.Status = Auth_Unauthenticated,

        not Is_Explicitly_Public (Policy)
        and then Is_Authenticated (Principal)
        and then not Is_Valid_Policy (Policy) =>
          Decision.Kind = Decision_Forbidden
          and then Decision.HTTP_Status = Status_403_Forbidden
          and then Decision.Status = Auth_Policy_Invalid,

        Policy.Mode = Auth_Require_Authenticated
        and then Is_Valid_Policy (Policy)
        and then Is_Authenticated (Principal) =>
          Decision.Kind = Decision_Allow
          and then Decision.HTTP_Status = Status_200_OK
          and then Decision.Status = Auth_OK,

        Policy.Mode = Auth_Require_All_Grants
        and then Is_Valid_Policy (Policy)
        and then Is_Authenticated (Principal)
        and then Has_All_Grants (Principal, Policy.Required_Grants) =>
          Decision.Kind = Decision_Allow
          and then Decision.HTTP_Status = Status_200_OK
          and then Decision.Status = Auth_OK,

        Policy.Mode = Auth_Require_All_Grants
        and then Is_Valid_Policy (Policy)
        and then Is_Authenticated (Principal)
        and then not Has_All_Grants (Principal, Policy.Required_Grants) =>
          Decision.Kind = Decision_Forbidden
          and then Decision.HTTP_Status = Status_403_Forbidden
          and then Decision.Status = Auth_Forbidden,

        Policy.Mode = Auth_Require_Any_Grant
        and then Is_Valid_Policy (Policy)
        and then Is_Authenticated (Principal)
        and then Has_Any_Grant (Principal, Policy.Required_Grants) =>
          Decision.Kind = Decision_Allow
          and then Decision.HTTP_Status = Status_200_OK
          and then Decision.Status = Auth_OK,

        Policy.Mode = Auth_Require_Any_Grant
        and then Is_Valid_Policy (Policy)
        and then Is_Authenticated (Principal)
        and then not Has_Any_Grant (Principal, Policy.Required_Grants) =>
          Decision.Kind = Decision_Forbidden
          and then Decision.HTTP_Status = Status_403_Forbidden
          and then Decision.Status = Auth_Forbidden);

   Max_Auth_Error_Body_Size : constant := 64;
   Default_Auth_Challenge   : constant String := "Bearer realm=""app""";

   --  Builds JSON error headers and body for 401 Unauthorized (with RFC 9110
   --  www-authenticate header, 5 headers) or 403 Forbidden (4 headers).
   --  Respects HEAD requests by emitting Body_Len = 0 with full
   --  content-length header.
   procedure Build_Auth_Error_Response
     (Decision : Auth_Decision;
      Method   : HTTP_Method;
      Headers  : out HTTP2.HPACK.Field_List;
      Body_Buf : out HTTP2.Types.Octet_Array;
      Body_Len : out Natural)
     with Pre  => Decision.Kind /= Decision_Allow
                  and then Body_Buf'Length >= Max_Auth_Error_Body_Size,
          Post => Body_Len <= Max_Auth_Error_Body_Size
                  and then Body_Len <= Body_Buf'Length
                  and then (if Method = Method_HEAD then Body_Len = 0)
                  and then (if Decision.Kind = Decision_Unauthorized
                            then Headers.Count = 5
                            else Headers.Count = 4);

end HTTP2_Router.Auth;
