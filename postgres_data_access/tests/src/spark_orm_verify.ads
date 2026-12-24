--  SPARK_Mode => On verification unit instantiating PG_Data.JSONB.Typed_JSONB,
--  PG_Data.Join.Typed_Join, PG_Data.Postgres.Typed_Upsert, and
--  PG_Data.Postgres.Typed_Claim_Batch so GNATprove proves every VC inside
--  all generic bodies.

with Interfaces;
with PG_Wire.Types;        use PG_Wire.Types;
with PG_Data.Types;        use PG_Data.Types;
with PG_Data.CRUD_SQL;     use PG_Data.CRUD_SQL;
with PG_Data.JSONB;
with PG_Data.Join;
with PG_Data.Postgres;
with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;
with Spark_Repo_Verify;    use Spark_Repo_Verify;

package Spark_ORM_Verify
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   ---------------------------------------------------------------------------
   --  1. Typed JSONB Record (Job_Meta) over JSON_Binder
   ---------------------------------------------------------------------------

   type Job_Meta is record
      Priority : Int64   := 0;
      Retry    : Boolean := False;
   end record;

   Default_Job_Meta : constant Job_Meta :=
     (Priority => 0,
      Retry    => False);

   procedure Decode_Job_Meta
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Job_Meta;
      Status : out JSON_Binder.Types.Bind_Status)
     with Pre  => JSON_Binder.Decoder.Decoder_Valid (State, Input),
          Post => JSON_Binder.Decoder.Decoder_Valid (State, Input);

   procedure Encode_Job_Meta
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Job_Meta;
      Status : out JSON_Binder.Types.Bind_Status)
     with Pre  => JSON_Binder.Writer.Writer_Valid (State, Output),
          Post => JSON_Binder.Writer.Writer_Valid (State, Output);

   package Job_Meta_JSONB is new PG_Data.JSONB.Typed_JSONB
     (Value_Type     => Job_Meta,
      Default_Value  => Default_Job_Meta,
      Max_JSON_Bytes => 256,
      Decode_Value   => Decode_Job_Meta,
      Encode_Value   => Encode_Job_Meta);

   ---------------------------------------------------------------------------
   --  2. Second Entity (Order_Entity) for Typed Joins & SKIP LOCKED Claims
   ---------------------------------------------------------------------------

   type Order_Entity is record
      Order_Id   : Int64 := 0;
      User_Id    : Int64 := 0;
      Amount     : Int64 := 0;
      Created_At : Int64 := 0;
   end record;

   Default_Order : constant Order_Entity :=
     (Order_Id   => 0,
      User_Id    => 0,
      Amount     => 0,
      Created_At => 0);

   procedure Map_Order
     (Row    : Row_View;
      Data   : Octet_Array;
      Entity : out Order_Entity;
      Status : out Data_Status)
     with Pre => Row_Spans_In_Bounds (Row, Data);

   Ident_Orders : constant Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('o'), 2 => Character'Pos ('r'),
         3 => Character'Pos ('d'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('r'), 6 => Character'Pos ('s'),
         others => 0]);

   Ident_User_Id : constant Bounded_Ident :=
     (Length => 7,
      Data   =>
        [1 => Character'Pos ('u'), 2 => Character'Pos ('s'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('r'),
         5 => Character'Pos ('_'), 6 => Character'Pos ('i'),
         7 => Character'Pos ('d'), others => 0]);

   Ident_Amount : constant Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('a'), 2 => Character'Pos ('m'),
         3 => Character'Pos ('o'), 4 => Character'Pos ('u'),
         5 => Character'Pos ('n'), 6 => Character'Pos ('t'),
         others => 0]);

   Ident_Created_At : constant Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1 => Character'Pos ('c'), 2 => Character'Pos ('r'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('a'),
         5 => Character'Pos ('t'), 6 => Character'Pos ('e'),
         7 => Character'Pos ('d'), 8 => Character'Pos ('_'),
         9 => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Ident_Alias_U : constant Bounded_Ident :=
     (Length => 1,
      Data   => [1 => Character'Pos ('u'), others => 0]);

   Ident_Alias_O : constant Bounded_Ident :=
     (Length => 1,
      Data   => [1 => Character'Pos ('o'), others => 0]);

   Ident_Users_PK : constant Bounded_Ident :=
     (Length => 8,
      Data   =>
        [1 => Character'Pos ('u'), 2 => Character'Pos ('s'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('r'),
         5 => Character'Pos ('s'), 6 => Character'Pos ('_'),
         7 => Character'Pos ('p'), 8 => Character'Pos ('k'),
         others => 0]);

   Ident_Sessions : constant Bounded_Ident :=
     (Length => 8,
      Data   =>
        [1 => Character'Pos ('s'), 2 => Character'Pos ('e'),
         3 => Character'Pos ('s'), 4 => Character'Pos ('s'),
         5 => Character'Pos ('i'), 6 => Character'Pos ('o'),
         7 => Character'Pos ('n'), 8 => Character'Pos ('s'),
         others => 0]);

   Ident_Expires_At : constant Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1 => Character'Pos ('e'), 2 => Character'Pos ('x'),
         3 => Character'Pos ('p'), 4 => Character'Pos ('i'),
         5 => Character'Pos ('r'), 6 => Character'Pos ('e'),
         7 => Character'Pos ('s'), 8 => Character'Pos ('_'),
         9 => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Ident_Scope : constant Bounded_Ident :=
     (Length => 5,
      Data   =>
        [1 => Character'Pos ('s'), 2 => Character'Pos ('c'),
         3 => Character'Pos ('o'), 4 => Character'Pos ('p'),
         5 => Character'Pos ('e'), others => 0]);

   Order_Meta : constant Entity_Metadata :=
     (Schema_Name       => Ident_Public,
      Table_Name        => Ident_Orders,
      Column_Count      => 4,
      Columns           =>
        [1 => (Name => Ident_Id, Expected_OID => OID_Int8,
               Nullable => False),
         2 => (Name => Ident_User_Id, Expected_OID => OID_Int8,
               Nullable => False),
         3 => (Name => Ident_Amount, Expected_OID => OID_Int8,
               Nullable => False),
         4 => (Name => Ident_Created_At, Expected_OID => OID_Timestamptz,
               Nullable => False),
         others =>
           (Name         => Empty_Ident,
            Expected_OID => OID_Unspecified,
            Nullable     => False)],
      Id_Index          => 1,
      Auto_Generated_Id => False);

   Inner_User_Order_Spec : constant PG_Data.Join.Join_Spec :=
     (Left_Table    => Explicit_User_Meta,
      Right_Table   => Order_Meta,
      Left_Alias    => Ident_Alias_U,
      Right_Alias   => Ident_Alias_O,
      Kind          => PG_Data.Join.Inner_Join,
      Left_Key_Col  => 1,
      Right_Key_Col => 2,
      Order_By_Left => False,
      Order_Col     => 1,
      Direction     => Sort_Asc);

   Left_User_Order_Spec : constant PG_Data.Join.Join_Spec :=
     (Left_Table    => Explicit_User_Meta,
      Right_Table   => Order_Meta,
      Left_Alias    => Ident_Alias_U,
      Right_Alias   => Ident_Alias_O,
      Kind          => PG_Data.Join.Left_Join,
      Left_Key_Col  => 1,
      Right_Key_Col => 2,
      Order_By_Left => True,
      Order_Col     => 1,
      Direction     => Sort_Desc);

   package User_Orders_Inner_Join is new PG_Data.Join.Typed_Join
     (Left_Entity   => User_Entity,
      Default_Left  => Default_User,
      Right_Entity  => Order_Entity,
      Default_Right => Default_Order,
      Left_Id_Type  => Int64,
      Max_Page_Size => 4,
      Spec          => Inner_User_Order_Spec,
      Bind_Left_Id  => Bind_User_Id,
      Map_Left      => Map_User,
      Map_Right     => Map_Order);

   package User_Orders_Left_Join is new PG_Data.Join.Typed_Join
     (Left_Entity   => User_Entity,
      Default_Left  => Default_User,
      Right_Entity  => Order_Entity,
      Default_Right => Default_Order,
      Left_Id_Type  => Int64,
      Max_Page_Size => 4,
      Spec          => Left_User_Order_Spec,
      Bind_Left_Id  => Bind_User_Id,
      Map_Left      => Map_User,
      Map_Right     => Map_Order);

   ---------------------------------------------------------------------------
   --  3. Typed Upsert & Claim Batch Instantiations
   ---------------------------------------------------------------------------

   User_Upsert_Update_Spec : constant PG_Data.Postgres.Upsert_Spec :=
     (Entity           => Explicit_User_Meta,
      Target_Kind      => PG_Data.Postgres.Target_Columns,
      Target_Col_Count => 1,
      Target_Cols      => [1 => 1, others => 1],
      Constraint_Name  => Empty_Ident,
      Action           => PG_Data.Postgres.Do_Update,
      Update_Col_Count => 2,
      Update_Cols      => [1 => 2, 2 => 3, others => 1],
      Returning_All    => True);

   User_Upsert_Ignore_Spec : constant PG_Data.Postgres.Upsert_Spec :=
     (Entity           => Explicit_User_Meta,
      Target_Kind      => PG_Data.Postgres.Target_Constraint,
      Target_Col_Count => 0,
      Target_Cols      => [others => 1],
      Constraint_Name  => Ident_Users_PK,
      Action           => PG_Data.Postgres.Do_Nothing,
      Update_Col_Count => 0,
      Update_Cols      => [others => 1],
      Returning_All    => True);

   package User_Upsert_Update is new PG_Data.Postgres.Typed_Upsert
     (Entity_Type        => User_Entity,
      Default_Entity     => Default_User,
      Spec               => User_Upsert_Update_Spec,
      Bind_Insert_Params => Bind_User_All,
      Map_Entity         => Map_User);

   package User_Upsert_Ignore is new PG_Data.Postgres.Typed_Upsert
     (Entity_Type        => User_Entity,
      Default_Entity     => Default_User,
      Spec               => User_Upsert_Ignore_Spec,
      Bind_Insert_Params => Bind_User_All,
      Map_Entity         => Map_User);

   package Order_Claim_Batch is new PG_Data.Postgres.Typed_Claim_Batch
     (Entity_Type    => Order_Entity,
      Default_Entity => Default_Order,
      Max_Batch_Size => 8,
      Map_Entity     => Map_Order);

   Session_TTL_Spec : constant PG_Data.Postgres.TTL_Cleanup_Spec :=
     (Schema_Name   => Ident_Public,
      Table_Name    => Ident_Sessions,
      Id_Col        => Ident_Id,
      Expiry_Col    => Ident_Expires_At,
      Comparison    => PG_Data.Postgres.Older_Than_Or_Equal,
      Batched       => True,
      Skip_Locked   => True,
      Has_Scope_Col => False,
      Scope_Col     => Empty_Ident);

   Scoped_TTL_Spec : constant PG_Data.Postgres.TTL_Cleanup_Spec :=
     (Schema_Name   => Ident_Public,
      Table_Name    => Ident_Sessions,
      Id_Col        => Ident_Id,
      Expiry_Col    => Ident_Expires_At,
      Comparison    => PG_Data.Postgres.Older_Than,
      Batched       => True,
      Skip_Locked   => True,
      Has_Scope_Col => True,
      Scope_Col     => Ident_Scope);

   procedure Exercise_Verified_ORM
     (Resp_Buf : Octet_Array;
      Out_Buf  : in out Octet_Array;
      Ok       : out Boolean)
     with Pre => Out_Buf'Length >= 512;

end Spark_ORM_Verify;
