--  SPARK_Mode => On verification harness instantiating
--  App_Auth.Principal.Session_Provider with a realistic session model and
--  Lookup_Grants(Subject) hook, plus internal methods protected by proof-time
--  Pre / capability witness contracts.

with Interfaces;
with App_Auth.Types;     use App_Auth.Types;
with App_Auth.Principal; use App_Auth.Principal;
with App_Auth.Principal.Session_Provider;

package Spark_Auth_Verify
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   subtype Timestamp_Seconds is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;

   --  Models a validated session record matching App_Session_Management's
   --  lifecycle invariants (subject, timestamps, expiry, revocation).
   type Demo_Session is record
      Subject             : Bounded_Subject   :=
        (Data => [others => 0], Length => 0);
      Created_At          : Timestamp_Seconds := 0;
      Expires_At          : Timestamp_Seconds := 0;
      Absolute_Expires_At : Timestamp_Seconds := 0;
      Revoked             : Boolean           := False;
   end record;

   function Is_Demo_Session_Active
     (Session : Demo_Session;
      Now     : Timestamp_Seconds) return Boolean
   is (Is_Valid_Subject (Session.Subject)
       and then Session.Expires_At > Session.Created_At
       and then Session.Expires_At <= Session.Absolute_Expires_At
       and then not Session.Revoked
       and then Now < Session.Expires_At
       and then Now < Session.Absolute_Expires_At);

   procedure Extract_Demo_Subject
     (Session : Demo_Session;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
     with Post =>
       (if OK then Is_Valid_Subject (Subject) else Subject.Length = 0);

   --  Per-request app-supplied Lookup_Grants(Subject) hook.
   procedure Demo_Lookup_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
     with Post => (if Found then Is_Valid_Grant_Set (Grants));

   package Demo_Session_Auth is new App_Auth.Principal.Session_Provider
     (Session_Type      => Demo_Session,
      Timestamp_Type    => Timestamp_Seconds,
      Is_Session_Active => Is_Demo_Session_Active,
      Extract_Subject   => Extract_Demo_Subject,
      Lookup_Grants     => Demo_Lookup_Grants);

   Grant_Orders_Read  : constant Bounded_Grant :=
     (Data =>
        [1 => Character'Pos ('o'), 2 => Character'Pos ('r'),
         3 => Character'Pos ('d'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('r'), 6 => Character'Pos ('s'),
         7 => Character'Pos (':'), 8 => Character'Pos ('r'),
         9 => Character'Pos ('e'), 10 => Character'Pos ('a'),
         11 => Character'Pos ('d'), others => 0],
      Length => 11);

   Grant_Orders_Write : constant Bounded_Grant :=
     (Data =>
        [1 => Character'Pos ('o'), 2 => Character'Pos ('r'),
         3 => Character'Pos ('d'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('r'), 6 => Character'Pos ('s'),
         7 => Character'Pos (':'), 8 => Character'Pos ('w'),
         9 => Character'Pos ('r'), 10 => Character'Pos ('i'),
         11 => Character'Pos ('t'), 12 => Character'Pos ('e'),
         others => 0],
      Length => 12);

   Grant_Admin_Delete : constant Bounded_Grant :=
     (Data =>
        [1 => Character'Pos ('a'), 2 => Character'Pos ('d'),
         3 => Character'Pos ('m'), 4 => Character'Pos ('i'),
         5 => Character'Pos ('n'), 6 => Character'Pos (':'),
         7 => Character'Pos ('d'), 8 => Character'Pos ('e'),
         9 => Character'Pos ('l'), 10 => Character'Pos ('e'),
         11 => Character'Pos ('t'), 12 => Character'Pos ('e'),
         others => 0],
      Length => 12);

   --  Internal service method protected statically by Pre => Require_Grant.
   procedure Read_Order_Count
     (Principal : Authenticated_Principal;
      Count     : out Natural)
     with Pre  => Require_Grant (Principal, Grant_Orders_Read),
          Post => Count = 42;

   --  Internal service method protected statically by a Grant_Witness.
   procedure Delete_Tenant_Resource
     (Witness : Grant_Witness;
      Deleted : out Boolean)
     with Pre  => Grant_Witness_For (Witness, Grant_Admin_Delete),
          Post => Deleted;

   --  Verified end-to-end flow: authenticates session, acquires witness, and
   --  invokes internal protected method only when the proof obligation holds.
   procedure Verified_Delete_Flow
     (Session : Demo_Session;
      Now     : Timestamp_Seconds;
      Deleted : out Boolean;
      Status  : out Auth_Status)
     with Post =>
       (if Status = Auth_OK then Deleted else not Deleted);

end Spark_Auth_Verify;
