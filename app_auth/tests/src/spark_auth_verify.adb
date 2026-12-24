--  Implementation of Spark_Auth_Verify generic proof instantiation harness.

package body Spark_Auth_Verify
  with SPARK_Mode => On
is
   procedure Extract_Demo_Subject
     (Session : Demo_Session;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
   is
   begin
      if Is_Valid_Subject (Session.Subject) then
         Subject := Session.Subject;
         OK      := True;
      else
         Subject := Empty_Subject;
         OK      := False;
      end if;
   end Extract_Demo_Subject;

   procedure Demo_Lookup_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
   is
      Alice  : constant Bounded_Subject := Make_Subject ("alice");
      Admin  : constant Bounded_Subject := Make_Subject ("admin");
      Guest  : constant Bounded_Subject := Make_Subject ("guest");
      Status : Auth_Status;
   begin
      Grants := Empty_Grant_Set;
      Found  := False;

      if Subjects_Equal (Subject, Alice) then
         Add_Grant (Grants, Grant_Orders_Read, Status);
         if not Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Add_Grant (Grants, Grant_Orders_Write, Status);
         if not Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Found := True;
      elsif Subjects_Equal (Subject, Admin) then
         Add_Grant (Grants, Grant_Orders_Read, Status);
         if not Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Add_Grant (Grants, Grant_Orders_Write, Status);
         if not Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Add_Grant (Grants, Grant_Admin_Delete, Status);
         if not Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Found := True;
      elsif Subjects_Equal (Subject, Guest) then
         --  Known user with zero grants (authenticated, but no privileges).
         Found := True;
      end if;
   end Demo_Lookup_Grants;

   procedure Read_Order_Count
     (Principal : Authenticated_Principal;
      Count     : out Natural)
   is
      pragma Unreferenced (Principal);
   begin
      Count := 42;
   end Read_Order_Count;

   procedure Delete_Tenant_Resource
     (Witness : Grant_Witness;
      Deleted : out Boolean)
   is
      pragma Unreferenced (Witness);
   begin
      Deleted := True;
   end Delete_Tenant_Resource;

   procedure Verified_Delete_Flow
     (Session : Demo_Session;
      Now     : Timestamp_Seconds;
      Deleted : out Boolean;
      Status  : out Auth_Status)
   is
      Principal : Authenticated_Principal;
      Witness   : Grant_Witness;
   begin
      Deleted := False;
      Demo_Session_Auth.Authenticate_Session (Session, Now, Principal, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Acquire_Grant_Witness (Principal, Grant_Admin_Delete, Witness, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Delete_Tenant_Resource (Witness, Deleted);
   end Verified_Delete_Flow;

end Spark_Auth_Verify;
