--  Core statically bounded types, identity source taxonomy, subject and grant
--  representations, and bounded Grant_Set operations for App_Auth.

with Interfaces;

package App_Auth.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   subtype Octet is Interfaces.Unsigned_8;
   type Octet_Array is array (Positive range <>) of Octet;

   --  Static bounds guaranteeing zero heap allocation and overflow-free proof.
   --  Max_Subject_Length matches App_Session_Management.Types.
   Max_Subject_Length : constant := 128;
   Max_Grant_Length   : constant := 64;
   Max_Grants         : constant := 32;

   --  Flat domain authentication & authorization status taxonomy.
   type Auth_Status is
     (Auth_OK,
      Auth_Unauthenticated,
      Auth_Invalid_Subject,
      Auth_Grant_Lookup_Failed,
      Auth_Forbidden,
      Auth_Policy_Invalid,
      Auth_Invalid_Grant,
      Auth_Grant_Overflow);

   function Is_OK (S : Auth_Status) return Boolean is (S = Auth_OK);

   --  Extensible identity source tag so future JWT/OIDC/API-key providers plug
   --  into App_Auth.Principal without coupling routers to session storage.
   type Identity_Source is
     (Source_None,
      Source_Session,
      Source_JWT,
      Source_OIDC,
      Source_API_Key);

   subtype Verified_Identity_Source is
     Identity_Source range Source_Session .. Source_API_Key;

   --  Visible ASCII excluding space, CTLs, and DEL (0x21 .. 0x7E).
   function Is_Visible_ASCII_No_Space (B : Octet) return Boolean is
     (B >= 16#21# and then B <= 16#7E#);

   --  Bounded subject/user identifier.
   subtype Subject_Length_Type is Natural range 0 .. Max_Subject_Length;
   subtype Subject_Index_Type is Positive range 1 .. Max_Subject_Length;
   subtype Subject_Buffer is Octet_Array (Subject_Index_Type);

   type Bounded_Subject is record
      Data   : Subject_Buffer      := [others => 0];
      Length : Subject_Length_Type := 0;
   end record;

   Empty_Subject : constant Bounded_Subject :=
     (Data => [others => 0], Length => 0);

   function Is_Valid_Subject (Subj : Bounded_Subject) return Boolean is
     (Subj.Length >= 1
      and then
        (for all I in 1 .. Subj.Length =>
           Is_Visible_ASCII_No_Space (Subj.Data (I))));

   function Subjects_Equal
     (Left  : Bounded_Subject;
      Right : Bounded_Subject) return Boolean
   is (Left.Length = Right.Length
       and then
         (for all I in 1 .. Left.Length =>
            Left.Data (I) = Right.Data (I)));

   function Make_Subject (S : String) return Bounded_Subject
     with Pre  => S'Length <= Max_Subject_Length,
          Post => Make_Subject'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Subject'Result.Data (I) =
                         Octet (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded permission/role grant identifier (e.g. "orders:write").
   subtype Grant_Length_Type is Natural range 0 .. Max_Grant_Length;
   subtype Grant_Index_Type is Positive range 1 .. Max_Grant_Length;
   subtype Grant_Buffer is Octet_Array (Grant_Index_Type);

   type Bounded_Grant is record
      Data   : Grant_Buffer      := [others => 0];
      Length : Grant_Length_Type := 0;
   end record;

   Empty_Grant : constant Bounded_Grant :=
     (Data => [others => 0], Length => 0);

   function Is_Valid_Grant (Grant : Bounded_Grant) return Boolean is
     (Grant.Length >= 1
      and then
        (for all I in 1 .. Grant.Length =>
           Is_Visible_ASCII_No_Space (Grant.Data (I))));

   function Grants_Equal
     (Left  : Bounded_Grant;
      Right : Bounded_Grant) return Boolean
   is (Left.Length = Right.Length
       and then
         (for all I in 1 .. Left.Length =>
            Left.Data (I) = Right.Data (I)));

   function Make_Grant (S : String) return Bounded_Grant
     with Pre  => S'Length <= Max_Grant_Length,
          Post => Make_Grant'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Grant'Result.Data (I) =
                         Octet (Character'Pos (S (S'First + (I - 1)))));

   --  Statically bounded set of grants (deduplicated on insertion).
   subtype Grant_Count_Type is Natural range 0 .. Max_Grants;
   subtype Grant_Slot_Index is Positive range 1 .. Max_Grants;
   type Grant_Array is array (Grant_Slot_Index) of Bounded_Grant;

   type Grant_Set is record
      Items : Grant_Array      :=
        [others => (Data => [others => 0], Length => 0)];
      Count : Grant_Count_Type := 0;
   end record;

   Empty_Grant_Set : constant Grant_Set :=
     (Items => [others => (Data => [others => 0], Length => 0)],
      Count => 0);

   function Is_Valid_Grant_Set (Set : Grant_Set) return Boolean is
     (for all I in 1 .. Set.Count => Is_Valid_Grant (Set.Items (I)));

   function Has_Grant
     (Set   : Grant_Set;
      Grant : Bounded_Grant) return Boolean
   is (for some I in 1 .. Set.Count => Grants_Equal (Set.Items (I), Grant));

   function Has_All_Grants
     (Set      : Grant_Set;
      Required : Grant_Set) return Boolean
   is (for all I in 1 .. Required.Count =>
         Has_Grant (Set, Required.Items (I)));

   function Has_Any_Grant
     (Set      : Grant_Set;
      Required : Grant_Set) return Boolean
   is (for some I in 1 .. Required.Count =>
         Has_Grant (Set, Required.Items (I)));

   --  Adds Grant to Set if not already present. Fails closed on invalid grant
   --  or capacity overflow without mutating Set.
   procedure Add_Grant
     (Set    : in out Grant_Set;
      Grant  : Bounded_Grant;
      Status : out Auth_Status)
     with Pre  => Is_Valid_Grant_Set (Set),
          Post => Is_Valid_Grant_Set (Set)
                  and then
                    (if Status = Auth_OK then
                       Has_Grant (Set, Grant)
                       and then
                         (for all I in 1 .. Set'Old.Count =>
                            Has_Grant (Set, Set'Old.Items (I)))
                     else
                       Set = Set'Old),
          Contract_Cases =>
            (not Is_Valid_Grant (Grant) =>
               Status = Auth_Invalid_Grant and then Set = Set'Old,

             Is_Valid_Grant (Grant) and then Has_Grant (Set, Grant) =>
               Status = Auth_OK and then Set = Set'Old,

             Is_Valid_Grant (Grant)
             and then not Has_Grant (Set, Grant)
             and then Set.Count = Max_Grants =>
               Status = Auth_Grant_Overflow and then Set = Set'Old,

             Is_Valid_Grant (Grant)
             and then not Has_Grant (Set, Grant)
             and then Set.Count < Max_Grants =>
               Status = Auth_OK
               and then Set.Count = Set'Old.Count + 1
               and then Grants_Equal (Set.Items (Set.Count), Grant));

   function Singleton_Grant_Set (Grant : Bounded_Grant) return Grant_Set
     with Pre  => Is_Valid_Grant (Grant),
          Post => Is_Valid_Grant_Set (Singleton_Grant_Set'Result)
                  and then Singleton_Grant_Set'Result.Count = 1
                  and then Has_Grant (Singleton_Grant_Set'Result, Grant);

end App_Auth.Types;
