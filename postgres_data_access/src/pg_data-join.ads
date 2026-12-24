--  Explicit, compile-time typed join mappings (Limited ORM, PostgreSQL only).
--  Zero lazy loading, zero reflection, zero DDL, zero heap allocations.
--  Reuses pooler-safe unnamed Extended Query framing and existing entity
--  mappers via zero-copy Row_View slicing.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Data.Types;    use PG_Data.Types;
with PG_Data.Values;   use PG_Data.Values;
with PG_Data.CRUD_SQL; use PG_Data.CRUD_SQL;

package PG_Data.Join
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   type Join_Kind is (Inner_Join, Left_Join);

   type Join_Spec is record
      Left_Table    : Entity_Metadata;
      Right_Table   : Entity_Metadata;
      Left_Alias    : Bounded_Ident  := Empty_Ident;
      Right_Alias   : Bounded_Ident  := Empty_Ident;
      Kind          : Join_Kind      := Inner_Join;
      Left_Key_Col  : Column_Index   := 1;
      Right_Key_Col : Column_Index   := 1;
      Order_By_Left : Boolean        := True;
      Order_Col     : Column_Index   := 1;
      Direction     : Sort_Direction := Sort_Asc;
   end record;

   function Is_Valid_Join_Spec (Spec : Join_Spec) return Boolean is
     (Is_Valid_Entity_Metadata (Spec.Left_Table)
      and then Is_Valid_Entity_Metadata (Spec.Right_Table)
      and then Is_Valid_Ident (Spec.Left_Alias)
      and then Is_Valid_Ident (Spec.Right_Alias)
      and then not Ident_Equals (Spec.Left_Alias, Spec.Right_Alias)
      and then Spec.Left_Key_Col <= Spec.Left_Table.Column_Count
      and then Spec.Right_Key_Col <= Spec.Right_Table.Column_Count
      and then
        Spec.Left_Table.Column_Count + Spec.Right_Table.Column_Count
          <= Max_Columns
      and then
        (if Spec.Order_By_Left then
           Spec.Order_Col <= Spec.Left_Table.Column_Count
         else
           Spec.Order_Col <= Spec.Right_Table.Column_Count));

   function All_Columns_Null (Row : Row_View) return Boolean is
     (for all C in 1 .. Row.Column_Count => Row.Values (C).Is_Null);

   --  Zero-copy projection of columns Start_Col .. Start_Col + Count - 1 into
   --  a 1-based Row_View so existing entity mappers can be reused directly.
   procedure Slice_Row_View
     (Full_Row  : Row_View;
      Start_Col : Column_Index;
      Count     : Column_Count_Type;
      Sub_Row   : out Row_View;
      Status    : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          Sub_Row.Column_Count = Count
          and then Sub_Row.Has_Meta = Full_Row.Has_Meta
          and then Count >= 1
          and then Start_Col <= Full_Row.Column_Count
          and then Count <= Full_Row.Column_Count - Start_Col + 1
          and then
            (for all I in 1 .. Count =>
               Sub_Row.Values (I) = Full_Row.Values (Start_Col + I - 1))
        else
          Sub_Row.Column_Count = 0);

   --  SELECT "l"."c1", ..., "r"."d1", ... FROM "s1"."t1" AS "l"
   --  [INNER|LEFT] JOIN "s2"."t2" AS "r" ON "l"."lk" = "r"."rk"
   --  ORDER BY "l"|"r"."ord" ASC|DESC LIMIT $1 OFFSET $2
   procedure Build_Join_All_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Join_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   --  Same join with WHERE "l"."id" = $1 ORDER BY ... LIMIT $2 OFFSET $3
   procedure Build_Join_By_Left_Id_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Join_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   --  1:1 join lookup: WHERE "l"."id" = $1
   procedure Build_Join_Single_By_Left_Id_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Join_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   --  Explicit compile-time typed join mapper & pooler-safe query runner.
   generic
      type Left_Entity is private;
      Default_Left  : Left_Entity;
      type Right_Entity is private;
      Default_Right : Right_Entity;
      type Left_Id_Type is private;
      Max_Page_Size : Positive;
      Spec          : Join_Spec;
      with procedure Bind_Left_Id
        (Id     : Left_Id_Type;
         Params : in out Param_List;
         Status : out Data_Status);
      with procedure Map_Left
        (Row    : Row_View;
         Data   : Octet_Array;
         Entity : out Left_Entity;
         Status : out Data_Status);
      with procedure Map_Right
        (Row    : Row_View;
         Data   : Octet_Array;
         Entity : out Right_Entity;
         Status : out Data_Status);
   package Typed_Join is

      subtype Page_Size_Type is Positive range 1 .. Max_Page_Size;
      subtype Page_Count_Type is Natural range 0 .. Max_Page_Size;
      subtype Page_Index is Positive range 1 .. Max_Page_Size;

      type Joined_Row is record
         Left      : Left_Entity  := Default_Left;
         Has_Right : Boolean      := False;
         Right     : Right_Entity := Default_Right;
      end record;

      Default_Joined_Row : constant Joined_Row :=
        (Left      => Default_Left,
         Has_Right => False,
         Right     => Default_Right);

      type Join_Row_Array is array (Page_Index) of Joined_Row;

      type Join_Single_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Item          : Joined_Row         := Default_Joined_Row;
         Backend_Error : Backend_Error_Info :=
           (Has_Error       => False,
            SQLSTATE        => Empty_SQLSTATE,
            Constraint_Kind => Constraint_None,
            Severity        => (Length => 0, Data => [others => 0]),
            Message         => (Length => 0, Data => [others => 0]),
            Detail          => (Length => 0, Data => [others => 0]),
            Constraint_Name => (Length => 0, Data => [others => 0]),
            Table_Name      => (Length => 0, Data => [others => 0]),
            Column_Name     => (Length => 0, Data => [others => 0]),
            Truncated       => False);
      end record;

      type Join_Page_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Page_Number   : Positive           := 1;
         Page_Size     : Page_Size_Type     := 1;
         Item_Count    : Page_Count_Type    := 0;
         Items         : Join_Row_Array     := [others => Default_Joined_Row];
         Has_Next      : Boolean            := False;
         Has_Previous  : Boolean            := False;
         Backend_Error : Backend_Error_Info :=
           (Has_Error       => False,
            SQLSTATE        => Empty_SQLSTATE,
            Constraint_Kind => Constraint_None,
            Severity        => (Length => 0, Data => [others => 0]),
            Message         => (Length => 0, Data => [others => 0]),
            Detail          => (Length => 0, Data => [others => 0]),
            Constraint_Name => (Length => 0, Data => [others => 0]),
            Table_Name      => (Length => 0, Data => [others => 0]),
            Column_Name     => (Length => 0, Data => [others => 0]),
            Truncated       => False);
      end record;

      procedure Encode_Find_All
        (Req    : Page_Request;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
        with Pre  => Is_Valid_Join_Spec (Spec)
                     and then Is_Valid_Page_Request (Req, Max_Page_Size),
             Post =>
               (if Status = Data_OK then
                  Last >= 41
                  and then Last <= Output'Length
                  and then Output (Output'First) = Frontend_Tag_Parse
                  and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
                  and then Decode_Int32 (Output, Output'First + Last - 4) = 4
                else
                  Last = 0);

      procedure Decode_Find_All_Response
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
        with Pre  => Is_Valid_Join_Spec (Spec)
                     and then Is_Valid_Page_Request (Req, Max_Page_Size),
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
               and then Consumed <= Buffer'Length
               and then (if Result.Outcome = Outcome_Empty then
                           Result.Item_Count = 0)
               and then (if Result.Outcome = Outcome_OK then
                           Result.Item_Count >= 1);

      procedure Encode_Find_By_Left_Id
        (Id     : Left_Id_Type;
         Req    : Page_Request;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
        with Pre  => Is_Valid_Join_Spec (Spec)
                     and then Is_Valid_Page_Request (Req, Max_Page_Size),
             Post =>
               (if Status = Data_OK then
                  Last >= 41
                  and then Last <= Output'Length
                  and then Output (Output'First) = Frontend_Tag_Parse
                  and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
                  and then Decode_Int32 (Output, Output'First + Last - 4) = 4
                else
                  Last = 0);

      procedure Decode_Find_By_Left_Id_Response
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
        with Pre  => Is_Valid_Join_Spec (Spec)
                     and then Is_Valid_Page_Request (Req, Max_Page_Size),
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
               and then Consumed <= Buffer'Length
               and then (if Result.Outcome = Outcome_Empty then
                           Result.Item_Count = 0)
               and then (if Result.Outcome = Outcome_OK then
                           Result.Item_Count >= 1);

      procedure Encode_Find_Single_By_Left_Id
        (Id     : Left_Id_Type;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
        with Pre  => Is_Valid_Join_Spec (Spec),
             Post =>
               (if Status = Data_OK then
                  Last >= 41
                  and then Last <= Output'Length
                  and then Output (Output'First) = Frontend_Tag_Parse
                  and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
                  and then Decode_Int32 (Output, Output'First + Last - 4) = 4
                else
                  Last = 0);

      procedure Decode_Find_Single_By_Left_Id_Response
        (Buffer   : Octet_Array;
         Result   : out Join_Single_Result;
         Consumed : out Byte_Count)
        with Pre  => Is_Valid_Join_Spec (Spec),
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
               and then Consumed <= Buffer'Length;

   end Typed_Join;

end PG_Data.Join;
