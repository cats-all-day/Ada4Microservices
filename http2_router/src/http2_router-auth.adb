--  Implementation of HTTP2_Router.Auth fail-closed policy evaluation and
--  401/403 HTTP/2 error response builders.

with Interfaces;

package body HTTP2_Router.Auth
  with SPARK_Mode => On
is
   Unauthorized_Body : constant String := "{""error"":""unauthorized""}";
   Forbidden_Body    : constant String := "{""error"":""forbidden""}";

   function Require_Grant_Policy
     (Grant : Bounded_Grant) return Route_Auth_Policy
   is
   begin
      if not Is_Valid_Grant (Grant) then
         return Default_Deny_Policy;
      end if;
      return
        (Mode            => Auth_Require_All_Grants,
         Required_Grants => Singleton_Grant_Set (Grant));
   end Require_Grant_Policy;

   function Require_All_Grants_Policy
     (Required : Grant_Set) return Route_Auth_Policy
   is
   begin
      if Required.Count = 0 or else not Is_Valid_Grant_Set (Required) then
         return Default_Deny_Policy;
      end if;
      return
        (Mode            => Auth_Require_All_Grants,
         Required_Grants => Required);
   end Require_All_Grants_Policy;

   function Require_Any_Grant_Policy
     (Required : Grant_Set) return Route_Auth_Policy
   is
   begin
      if Required.Count = 0 or else not Is_Valid_Grant_Set (Required) then
         return Default_Deny_Policy;
      end if;
      return
        (Mode            => Auth_Require_Any_Grant,
         Required_Grants => Required);
   end Require_Any_Grant_Policy;

   procedure Evaluate_Route_Auth
     (Policy    : Route_Auth_Policy;
      Principal : Authenticated_Principal;
      Decision  : out Auth_Decision)
   is
   begin
      if Is_Explicitly_Public (Policy) then
         Decision :=
           (Kind        => Decision_Allow,
            HTTP_Status => Status_200_OK,
            Status      => Auth_OK);
         return;
      end if;

      if not Is_Authenticated (Principal) then
         Decision :=
           (Kind        => Decision_Unauthorized,
            HTTP_Status => Status_401_Unauthorized,
            Status      => Auth_Unauthenticated);
         return;
      end if;

      if not Is_Valid_Policy (Policy) then
         Decision :=
           (Kind        => Decision_Forbidden,
            HTTP_Status => Status_403_Forbidden,
            Status      => Auth_Policy_Invalid);
         return;
      end if;

      case Policy.Mode is
         when Auth_Require_Authenticated =>
            Decision :=
              (Kind        => Decision_Allow,
               HTTP_Status => Status_200_OK,
               Status      => Auth_OK);

         when Auth_Require_All_Grants =>
            if Has_All_Grants (Principal, Policy.Required_Grants) then
               Decision :=
                 (Kind        => Decision_Allow,
                  HTTP_Status => Status_200_OK,
                  Status      => Auth_OK);
            else
               Decision :=
                 (Kind        => Decision_Forbidden,
                  HTTP_Status => Status_403_Forbidden,
                  Status      => Auth_Forbidden);
            end if;

         when Auth_Require_Any_Grant =>
            if Has_Any_Grant (Principal, Policy.Required_Grants) then
               Decision :=
                 (Kind        => Decision_Allow,
                  HTTP_Status => Status_200_OK,
                  Status      => Auth_OK);
            else
               Decision :=
                 (Kind        => Decision_Forbidden,
                  HTTP_Status => Status_403_Forbidden,
                  Status      => Auth_Forbidden);
            end if;

         when Auth_Deny_By_Default | Auth_Public_Explicit =>
            Decision :=
              (Kind        => Decision_Forbidden,
               HTTP_Status => Status_403_Forbidden,
               Status      => Auth_Policy_Invalid);
      end case;
   end Evaluate_Route_Auth;

   procedure Build_Auth_Error_Response
     (Decision : Auth_Decision;
      Method   : HTTP_Method;
      Headers  : out HTTP2.HPACK.Field_List;
      Body_Buf : out HTTP2.Types.Octet_Array;
      Body_Len : out Natural)
   is
   begin
      Body_Buf := [others => 0];
      case Decision.Kind is
         when Decision_Unauthorized =>
            Build_Basic_Response_Headers
              (Status_401_Unauthorized,
               Content_Type_JSON,
               Interfaces.Unsigned_64 (Unauthorized_Body'Length),
               Headers);
            Append_Header
              (Headers, "www-authenticate", Default_Auth_Challenge);
            if Method = Method_HEAD then
               Body_Len := 0;
            else
               Copy_String_To_HTTP2 (Unauthorized_Body, Body_Buf);
               Body_Len := Unauthorized_Body'Length;
            end if;

         when Decision_Forbidden | Decision_Allow =>
            Build_Basic_Response_Headers
              (Status_403_Forbidden,
               Content_Type_JSON,
               Interfaces.Unsigned_64 (Forbidden_Body'Length),
               Headers);
            if Method = Method_HEAD then
               Body_Len := 0;
            else
               Copy_String_To_HTTP2 (Forbidden_Body, Body_Buf);
               Body_Len := Forbidden_Body'Length;
            end if;
      end case;
   end Build_Auth_Error_Response;

end HTTP2_Router.Auth;
