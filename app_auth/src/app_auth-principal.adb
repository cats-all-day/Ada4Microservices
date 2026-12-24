--  Implementation of App_Auth.Principal witness acquisition procedures.

package body App_Auth.Principal
  with SPARK_Mode => On
is
   procedure Acquire_Auth_Witness
     (P       : Authenticated_Principal;
      Witness : out Auth_Witness;
      Status  : out Auth_Status)
   is
   begin
      if not Is_Authenticated (P) then
         Witness := Invalid_Auth_Witness;
         Status  := Auth_Unauthenticated;
         return;
      end if;

      Witness :=
        (Valid   => True,
         Source  => P.Source,
         Subject => P.Subject);
      Status := Auth_OK;
   end Acquire_Auth_Witness;

   procedure Acquire_Grant_Witness
     (P        : Authenticated_Principal;
      Required : Bounded_Grant;
      Witness  : out Grant_Witness;
      Status   : out Auth_Status)
   is
   begin
      if not Is_Authenticated (P) then
         Witness := Invalid_Grant_Witness;
         Status  := Auth_Unauthenticated;
         return;
      end if;

      if not Is_Valid_Grant (Required) then
         Witness := Invalid_Grant_Witness;
         Status  := Auth_Invalid_Grant;
         return;
      end if;

      if not Has_Grant (P, Required) then
         Witness := Invalid_Grant_Witness;
         Status  := Auth_Forbidden;
         return;
      end if;

      Witness :=
        (Valid   => True,
         Subject => P.Subject,
         Grant   => Required);
      Status := Auth_OK;
   end Acquire_Grant_Witness;

end App_Auth.Principal;
