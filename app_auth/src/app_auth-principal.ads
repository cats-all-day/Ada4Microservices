--  Unified, private, verified Authenticated_Principal and proof-time Pre /
--  capability witness helpers for method-level security.
--  Only child packages of App_Auth.Principal (such as Session_Provider and
--  future JWT/OIDC providers) have private visibility to construct verified
--  principals; external code cannot forge Authenticated_Principal or
--  witnesses.

with App_Auth.Types; use App_Auth.Types;

package App_Auth.Principal
  with Pure, SPARK_Mode => On
is
   type Authenticated_Principal is private;

   Unauthenticated_Principal : constant Authenticated_Principal;

   function Is_Authenticated (P : Authenticated_Principal) return Boolean;

   function Principal_Source
     (P : Authenticated_Principal) return Identity_Source
     with Post =>
       (if Is_Authenticated (P) then
          Principal_Source'Result in Verified_Identity_Source
        else
          Principal_Source'Result = Source_None);

   function Principal_Subject
     (P : Authenticated_Principal) return Bounded_Subject
     with Pre  => Is_Authenticated (P),
          Post => Is_Valid_Subject (Principal_Subject'Result);

   function Principal_Grants
     (P : Authenticated_Principal) return Grant_Set
     with Pre  => Is_Authenticated (P),
          Post => Is_Valid_Grant_Set (Principal_Grants'Result);

   function Has_Grant
     (P     : Authenticated_Principal;
      Grant : Bounded_Grant) return Boolean
   is (Is_Authenticated (P)
       and then App_Auth.Types.Has_Grant (Principal_Grants (P), Grant));

   function Has_All_Grants
     (P        : Authenticated_Principal;
      Required : Grant_Set) return Boolean
   is (Is_Authenticated (P)
       and then App_Auth.Types.Has_All_Grants
                  (Principal_Grants (P), Required));

   function Has_Any_Grant
     (P        : Authenticated_Principal;
      Required : Grant_Set) return Boolean
   is (Is_Authenticated (P)
       and then App_Auth.Types.Has_Any_Grant
                  (Principal_Grants (P), Required));

   --  Proof-time Pre helpers for internal methods taking a Principal directly.
   function Require_Authenticated
     (P : Authenticated_Principal) return Boolean
   is (Is_Authenticated (P));

   function Require_Grant
     (P     : Authenticated_Principal;
      Grant : Bounded_Grant) return Boolean
   is (Is_Authenticated (P) and then Has_Grant (P, Grant));

   function Require_All_Grants
     (P        : Authenticated_Principal;
      Required : Grant_Set) return Boolean
   is (Is_Authenticated (P)
       and then Required.Count >= 1
       and then Is_Valid_Grant_Set (Required)
       and then Has_All_Grants (P, Required));

   function Require_Any_Grant
     (P        : Authenticated_Principal;
      Required : Grant_Set) return Boolean
   is (Is_Authenticated (P)
       and then Required.Count >= 1
       and then Is_Valid_Grant_Set (Required)
       and then Has_Any_Grant (P, Required));

   --  Unforgeable proof-time capability witness for authentication.
   type Auth_Witness is private;

   Invalid_Auth_Witness : constant Auth_Witness;

   function Is_Valid_Auth_Witness (W : Auth_Witness) return Boolean;

   function Witness_Source (W : Auth_Witness) return Identity_Source
     with Post =>
       (if Is_Valid_Auth_Witness (W) then
          Witness_Source'Result in Verified_Identity_Source
        else
          Witness_Source'Result = Source_None);

   function Witness_Subject (W : Auth_Witness) return Bounded_Subject
     with Pre  => Is_Valid_Auth_Witness (W),
          Post => Is_Valid_Subject (Witness_Subject'Result);

   function Auth_Witness_Matches
     (W : Auth_Witness;
      P : Authenticated_Principal) return Boolean
   is (Is_Valid_Auth_Witness (W)
       and then Is_Authenticated (P)
       and then Witness_Source (W) = Principal_Source (P)
       and then Subjects_Equal (Witness_Subject (W), Principal_Subject (P)));

   procedure Acquire_Auth_Witness
     (P       : Authenticated_Principal;
      Witness : out Auth_Witness;
      Status  : out Auth_Status)
     with Contract_Cases =>
       (Is_Authenticated (P) =>
          Status = Auth_OK
          and then Is_Valid_Auth_Witness (Witness)
          and then Auth_Witness_Matches (Witness, P),
        not Is_Authenticated (P) =>
          Status = Auth_Unauthenticated
          and then not Is_Valid_Auth_Witness (Witness)
          and then Witness = Invalid_Auth_Witness);

   --  Unforgeable proof-time capability witness for a specific required grant.
   type Grant_Witness is private;

   Invalid_Grant_Witness : constant Grant_Witness;

   function Is_Valid_Grant_Witness (W : Grant_Witness) return Boolean;

   function Grant_Witness_Subject (W : Grant_Witness) return Bounded_Subject
     with Pre  => Is_Valid_Grant_Witness (W),
          Post => Is_Valid_Subject (Grant_Witness_Subject'Result);

   function Witnessed_Grant (W : Grant_Witness) return Bounded_Grant
     with Pre  => Is_Valid_Grant_Witness (W),
          Post => Is_Valid_Grant (Witnessed_Grant'Result);

   function Grant_Witness_For
     (W     : Grant_Witness;
      Grant : Bounded_Grant) return Boolean
   is (Is_Valid_Grant_Witness (W)
       and then Grants_Equal (Witnessed_Grant (W), Grant));

   function Grant_Witness_Matches
     (W     : Grant_Witness;
      P     : Authenticated_Principal;
      Grant : Bounded_Grant) return Boolean
   is (Grant_Witness_For (W, Grant)
       and then Is_Authenticated (P)
       and then Subjects_Equal
                  (Grant_Witness_Subject (W), Principal_Subject (P)));

   procedure Acquire_Grant_Witness
     (P        : Authenticated_Principal;
      Required : Bounded_Grant;
      Witness  : out Grant_Witness;
      Status   : out Auth_Status)
     with Contract_Cases =>
       (not Is_Authenticated (P) =>
          Status = Auth_Unauthenticated
          and then not Is_Valid_Grant_Witness (Witness)
          and then Witness = Invalid_Grant_Witness,

        Is_Authenticated (P) and then not Is_Valid_Grant (Required) =>
          Status = Auth_Invalid_Grant
          and then not Is_Valid_Grant_Witness (Witness)
          and then Witness = Invalid_Grant_Witness,

        Is_Authenticated (P)
        and then Is_Valid_Grant (Required)
        and then Has_Grant (P, Required) =>
          Status = Auth_OK
          and then Is_Valid_Grant_Witness (Witness)
          and then Grant_Witness_Matches (Witness, P, Required),

        Is_Authenticated (P)
        and then Is_Valid_Grant (Required)
        and then not Has_Grant (P, Required) =>
          Status = Auth_Forbidden
          and then not Is_Valid_Grant_Witness (Witness)
          and then Witness = Invalid_Grant_Witness);

private

   type Authenticated_Principal is record
      Authenticated : Boolean         := False;
      Source        : Identity_Source := Source_None;
      Subject       : Bounded_Subject :=
        (Data => [others => 0], Length => 0);
      Grants        : Grant_Set       :=
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0);
   end record;

   Unauthenticated_Principal : constant Authenticated_Principal :=
     (Authenticated => False,
      Source        => Source_None,
      Subject       => (Data => [others => 0], Length => 0),
      Grants        =>
        (Items => [others => (Data => [others => 0], Length => 0)],
         Count => 0));

   function Is_Authenticated (P : Authenticated_Principal) return Boolean is
     (P.Authenticated
      and then P.Source in Verified_Identity_Source
      and then Is_Valid_Subject (P.Subject)
      and then Is_Valid_Grant_Set (P.Grants));

   function Principal_Source
     (P : Authenticated_Principal) return Identity_Source
   is (if Is_Authenticated (P) then P.Source else Source_None);

   function Principal_Subject
     (P : Authenticated_Principal) return Bounded_Subject
   is (P.Subject);

   function Principal_Grants
     (P : Authenticated_Principal) return Grant_Set
   is (P.Grants);

   type Auth_Witness is record
      Valid   : Boolean         := False;
      Source  : Identity_Source := Source_None;
      Subject : Bounded_Subject := (Data => [others => 0], Length => 0);
   end record;

   Invalid_Auth_Witness : constant Auth_Witness :=
     (Valid   => False,
      Source  => Source_None,
      Subject => (Data => [others => 0], Length => 0));

   function Is_Valid_Auth_Witness (W : Auth_Witness) return Boolean is
     (W.Valid
      and then W.Source in Verified_Identity_Source
      and then Is_Valid_Subject (W.Subject));

   function Witness_Source (W : Auth_Witness) return Identity_Source is
     (if Is_Valid_Auth_Witness (W) then W.Source else Source_None);

   function Witness_Subject (W : Auth_Witness) return Bounded_Subject is
     (W.Subject);

   type Grant_Witness is record
      Valid   : Boolean         := False;
      Subject : Bounded_Subject := (Data => [others => 0], Length => 0);
      Grant   : Bounded_Grant   := (Data => [others => 0], Length => 0);
   end record;

   Invalid_Grant_Witness : constant Grant_Witness :=
     (Valid   => False,
      Subject => (Data => [others => 0], Length => 0),
      Grant   => (Data => [others => 0], Length => 0));

   function Is_Valid_Grant_Witness (W : Grant_Witness) return Boolean is
     (W.Valid
      and then Is_Valid_Subject (W.Subject)
      and then Is_Valid_Grant (W.Grant));

   function Grant_Witness_Subject (W : Grant_Witness) return Bounded_Subject is
     (W.Subject);

   function Witnessed_Grant (W : Grant_Witness) return Bounded_Grant is
     (W.Grant);

end App_Auth.Principal;
