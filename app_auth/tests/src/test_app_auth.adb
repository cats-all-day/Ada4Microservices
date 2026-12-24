--  Unit tests for App_Auth: Grant_Set invariants, Session_Provider
--  Lookup_Grants(Subject) hook, fail-closed rejection, and proof-time Pre /
--  capability witness acquisition.

with Ada.Text_IO;
with Ada.Command_Line;
with App_Auth.Types;     use App_Auth.Types;
with App_Auth.Principal; use App_Auth.Principal;
with Spark_Auth_Verify;  use Spark_Auth_Verify;

procedure Test_App_Auth is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String);
   procedure Test_Grant_Set;
   procedure Test_Session_Authentication;
   procedure Test_Witnesses_And_Method_Security;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
         Failures := Failures + 1;
      end if;
   end Check;

   procedure Test_Grant_Set is
      Set     : Grant_Set := Empty_Grant_Set;
      Req     : Grant_Set := Empty_Grant_Set;
      Status  : Auth_Status;
      Bad     : constant Bounded_Grant := Make_Grant ("has space");
      Empty_G : constant Bounded_Grant := Empty_Grant;
   begin
      Check (Is_Valid_Grant_Set (Set), "Empty Grant_Set is valid");
      Check (not Has_Grant (Set, Grant_Orders_Read), "Empty lacks read");

      Add_Grant (Set, Bad, Status);
      Check (Status = Auth_Invalid_Grant and then Set.Count = 0,
             "Reject grant containing space");

      Add_Grant (Set, Empty_G, Status);
      Check (Status = Auth_Invalid_Grant and then Set.Count = 0,
             "Reject empty grant");

      Add_Grant (Set, Grant_Orders_Read, Status);
      Check (Status = Auth_OK and then Set.Count = 1
             and then Has_Grant (Set, Grant_Orders_Read),
             "Add valid grant");

      --  Idempotent duplicate insertion.
      Add_Grant (Set, Grant_Orders_Read, Status);
      Check (Status = Auth_OK and then Set.Count = 1,
             "Duplicate grant insertion is idempotent");

      Add_Grant (Set, Grant_Orders_Write, Status);
      Check (Status = Auth_OK and then Set.Count = 2,
             "Add second grant");

      Add_Grant (Req, Grant_Orders_Read, Status);
      Check (Status = Auth_OK, "Req add read");
      Check (Has_All_Grants (Set, Req), "Has_All_Grants subset");
      Check (Has_Any_Grant (Set, Req), "Has_Any_Grant subset");

      Add_Grant (Req, Grant_Admin_Delete, Status);
      Check (Status = Auth_OK, "Req add admin");
      Check (not Has_All_Grants (Set, Req), "Missing admin fails Has_All");
      Check (Has_Any_Grant (Set, Req), "Partial overlap passes Has_Any");

      --  Fill to Max_Grants and verify overflow fails closed.
      Set := Empty_Grant_Set;
      for I in 1 .. Max_Grants loop
         declare
            Tag : constant String := "grant_" & Integer'Image (I);
            Buf : String (1 .. Tag'Length) := Tag;
         begin
            for K in Buf'Range loop
               if Buf (K) = ' ' then
                  Buf (K) := '0';
               end if;
            end loop;
            Add_Grant (Set, Make_Grant (Buf), Status);
            Check (Status = Auth_OK, "Fill Grant_Set slot");
         end;
      end loop;
      Check (Set.Count = Max_Grants, "Grant_Set reached Max_Grants");

      Add_Grant (Set, Grant_Admin_Delete, Status);
      Check (Status = Auth_Grant_Overflow and then Set.Count = Max_Grants,
             "Overflow fails closed");
   end Test_Grant_Set;

   procedure Test_Session_Authentication is
      Now     : constant Timestamp_Seconds := 1_700_000_100;
      Sess    : Demo_Session;
      P       : Authenticated_Principal;
      Status  : Auth_Status;
      Count   : Natural := 0;
   begin
      --  Active Alice session -> authenticated with orders:read, orders:write.
      Sess :=
        (Subject             => Make_Subject ("alice"),
         Created_At          => 1_700_000_000,
         Expires_At          => 1_700_001_000,
         Absolute_Expires_At => 1_700_086_400,
         Revoked             => False);
      Demo_Session_Auth.Authenticate_Session (Sess, Now, P, Status);
      Check (Status = Auth_OK and then Is_Authenticated (P),
             "Alice session authenticates");
      Check (Principal_Source (P) = Source_Session,
             "Principal source is Source_Session");
      Check (Subjects_Equal (Principal_Subject (P), Make_Subject ("alice")),
             "Principal subject is alice");
      Check (Has_Grant (P, Grant_Orders_Read)
             and then Has_Grant (P, Grant_Orders_Write)
             and then not Has_Grant (P, Grant_Admin_Delete),
             "Alice grants populated via Lookup_Grants");

      if Require_Grant (P, Grant_Orders_Read) then
         Read_Order_Count (P, Count);
      end if;
      Check (Count = 42, "Method-level Pre => Require_Grant succeeds");

      --  Revoked session fails closed.
      Sess.Revoked := True;
      Demo_Session_Auth.Authenticate_Session (Sess, Now, P, Status);
      Check (Status = Auth_Unauthenticated
             and then not Is_Authenticated (P)
             and then P = Unauthenticated_Principal,
             "Revoked session rejected");

      --  Expired session fails closed.
      Sess.Revoked := False;
      Demo_Session_Auth.Authenticate_Session
        (Sess, 1_700_001_000, P, Status);
      Check (Status = Auth_Unauthenticated
             and then not Is_Authenticated (P),
             "Expired session rejected at exact boundary");

      --  Unknown subject fails closed in Lookup_Grants.
      Sess.Subject := Make_Subject ("unknown_user");
      Demo_Session_Auth.Authenticate_Session (Sess, Now, P, Status);
      Check (Status = Auth_Grant_Lookup_Failed
             and then not Is_Authenticated (P),
             "Unknown subject fails closed on Lookup_Grants");

      --  Guest subject authenticates with zero grants.
      Sess.Subject := Make_Subject ("guest");
      Demo_Session_Auth.Authenticate_Session (Sess, Now, P, Status);
      Check (Status = Auth_OK and then Is_Authenticated (P)
             and then Principal_Grants (P).Count = 0,
             "Guest authenticates with empty Grant_Set");
   end Test_Session_Authentication;

   procedure Test_Witnesses_And_Method_Security is
      Now     : constant Timestamp_Seconds := 1_700_000_100;
      Sess    : Demo_Session;
      P       : Authenticated_Principal;
      AW      : Auth_Witness;
      GW      : Grant_Witness;
      Status  : Auth_Status;
      Deleted : Boolean;
   begin
      --  Unauthenticated principal cannot acquire witnesses.
      Acquire_Auth_Witness (Unauthenticated_Principal, AW, Status);
      Check (Status = Auth_Unauthenticated
             and then not Is_Valid_Auth_Witness (AW),
             "Unauthenticated principal fails Auth_Witness");

      Acquire_Grant_Witness
        (Unauthenticated_Principal, Grant_Admin_Delete, GW, Status);
      Check (Status = Auth_Unauthenticated
             and then not Is_Valid_Grant_Witness (GW),
             "Unauthenticated principal fails Grant_Witness");

      --  Alice can acquire Auth_Witness and orders:read witness, not admin.
      Sess :=
        (Subject             => Make_Subject ("alice"),
         Created_At          => 1_700_000_000,
         Expires_At          => 1_700_001_000,
         Absolute_Expires_At => 1_700_086_400,
         Revoked             => False);
      Demo_Session_Auth.Authenticate_Session (Sess, Now, P, Status);
      Check (Status = Auth_OK, "Alice auth for witness test");

      Acquire_Auth_Witness (P, AW, Status);
      Check (Status = Auth_OK and then Auth_Witness_Matches (AW, P),
             "Alice acquires valid Auth_Witness");

      Acquire_Grant_Witness (P, Grant_Orders_Read, GW, Status);
      Check (Status = Auth_OK
             and then Grant_Witness_Matches (GW, P, Grant_Orders_Read),
             "Alice acquires orders:read Grant_Witness");

      Acquire_Grant_Witness (P, Grant_Admin_Delete, GW, Status);
      Check (Status = Auth_Forbidden
             and then not Is_Valid_Grant_Witness (GW),
             "Alice denied admin:delete Grant_Witness");

      Verified_Delete_Flow (Sess, Now, Deleted, Status);
      Check (Status = Auth_Forbidden and then not Deleted,
             "Verified_Delete_Flow denies alice");

      --  Admin passes Verified_Delete_Flow.
      Sess.Subject := Make_Subject ("admin");
      Verified_Delete_Flow (Sess, Now, Deleted, Status);
      Check (Status = Auth_OK and then Deleted,
             "Verified_Delete_Flow allows admin");
   end Test_Witnesses_And_Method_Security;

begin
   Test_Grant_Set;
   Test_Session_Authentication;
   Test_Witnesses_And_Method_Security;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("ALL APP_AUTH TESTS PASSED");
   else
      Ada.Text_IO.Put_Line
        ("APP_AUTH TESTS FAILED:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_App_Auth;
