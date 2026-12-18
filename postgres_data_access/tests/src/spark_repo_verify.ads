--  SPARK_Mode => On verification unit instantiating PG_Data.Query and
--  PG_Data.Repository so GNATprove proves every VC inside generic bodies.

with Interfaces;
with PG_Wire.Types;       use PG_Wire.Types;
with PG_Data.Types;       use PG_Data.Types;
with PG_Data.Values;      use PG_Data.Values;
with PG_Data.CRUD_SQL;    use PG_Data.CRUD_SQL;
with PG_Data.Query;
with PG_Data.Repository;

package Spark_Repo_Verify
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   type User_Entity is record
      Id       : Int64  := 0;
      Name     : String (1 .. 32) := [others => ' '];
      Name_Len : Natural := 0;
      Active   : Boolean := False;
   end record;

   Default_User : constant User_Entity :=
     (Id       => 0,
      Name     => [others => ' '],
      Name_Len => 0,
      Active   => False);

   procedure Bind_User_Id
     (Id     : Int64;
      Params : in out Param_List;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params);

   procedure Bind_User_All
     (Entity : User_Entity;
      Params : in out Param_List;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params);

   procedure Bind_User_Non_Id
     (Entity : User_Entity;
      Params : in out Param_List;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params);

   procedure Map_User
     (Row    : Row_View;
      Data   : Octet_Array;
      Entity : out User_Entity;
      Status : out Data_Status)
     with Pre => Row_Spans_In_Bounds (Row, Data);

   package User_Bounded_Query is new PG_Data.Query.Bounded_Query
     (Row_Type    => User_Entity,
      Default_Row => Default_User,
      Max_Rows    => 4,
      Map_Row     => Map_User);

   package User_Single_Query is new PG_Data.Query.Single_Query
     (Row_Type    => User_Entity,
      Default_Row => Default_User,
      Map_Row     => Map_User);

   Ident_Public : constant Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('p'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('l'),
         5 => Character'Pos ('i'), 6 => Character'Pos ('c'),
         others => 0]);

   Ident_Users : constant Bounded_Ident :=
     (Length => 5,
      Data   =>
        [1 => Character'Pos ('u'), 2 => Character'Pos ('s'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('r'),
         5 => Character'Pos ('s'), others => 0]);

   Ident_Id : constant Bounded_Ident :=
     (Length => 2,
      Data   =>
        [1 => Character'Pos ('i'), 2 => Character'Pos ('d'), others => 0]);

   Ident_Name : constant Bounded_Ident :=
     (Length => 4,
      Data   =>
        [1 => Character'Pos ('n'), 2 => Character'Pos ('a'),
         3 => Character'Pos ('m'), 4 => Character'Pos ('e'),
         others => 0]);

   Ident_Active : constant Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('a'), 2 => Character'Pos ('c'),
         3 => Character'Pos ('t'), 4 => Character'Pos ('i'),
         5 => Character'Pos ('v'), 6 => Character'Pos ('e'),
         others => 0]);

   Explicit_User_Meta : constant Entity_Metadata :=
     (Schema_Name       => Ident_Public,
      Table_Name        => Ident_Users,
      Column_Count      => 3,
      Columns           =>
        [1 => (Name => Ident_Id, Expected_OID => OID_Int8,
               Nullable => False),
         2 => (Name => Ident_Name, Expected_OID => OID_Text,
               Nullable => False),
         3 => (Name => Ident_Active, Expected_OID => OID_Bool,
               Nullable => False),
         others =>
           (Name         => Empty_Ident,
            Expected_OID => OID_Unspecified,
            Nullable     => False)],
      Id_Index          => 1,
      Auto_Generated_Id => False);

   Auto_User_Meta     : constant Entity_Metadata :=
     (Schema_Name       => Ident_Public,
      Table_Name        => Ident_Users,
      Column_Count      => 3,
      Columns           =>
        [1 => (Name => Ident_Id, Expected_OID => OID_Int8,
               Nullable => False),
         2 => (Name => Ident_Name, Expected_OID => OID_Text,
               Nullable => False),
         3 => (Name => Ident_Active, Expected_OID => OID_Bool,
               Nullable => False),
         others =>
           (Name         => Empty_Ident,
            Expected_OID => OID_Unspecified,
            Nullable     => False)],
      Id_Index          => 1,
      Auto_Generated_Id => True);

   package Explicit_User_Repo is new PG_Data.Repository
     (Entity_Type        => User_Entity,
      Default_Entity     => Default_User,
      Id_Type            => Int64,
      Max_Page_Size      => 4,
      Metadata           => Explicit_User_Meta,
      Bind_Id            => Bind_User_Id,
      Bind_Insert_Params => Bind_User_All,
      Bind_Update_Params => Bind_User_Non_Id,
      Map_Entity         => Map_User);

   package Auto_User_Repo is new PG_Data.Repository
     (Entity_Type        => User_Entity,
      Default_Entity     => Default_User,
      Id_Type            => Int64,
      Max_Page_Size      => 4,
      Metadata           => Auto_User_Meta,
      Bind_Id            => Bind_User_Id,
      Bind_Insert_Params => Bind_User_Non_Id,
      Bind_Update_Params => Bind_User_Non_Id,
      Map_Entity         => Map_User);

   procedure Exercise_Verified_Repo
     (Resp_Buf : Octet_Array;
      Out_Buf  : in out Octet_Array;
      Ok       : out Boolean)
     with Pre => Out_Buf'Length >= 256;

end Spark_Repo_Verify;
