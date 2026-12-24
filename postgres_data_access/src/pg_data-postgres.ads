--  PostgreSQL-native data helpers:
--    1. ON CONFLICT upserts (column target or named constraint, DO NOTHING /
--       DO UPDATE SET ... = EXCLUDED.col, optional RETURNING)
--    2. FOR UPDATE SKIP LOCKED / NOWAIT locking selects & atomic CTE claims
--    3. Generalized batched & scoped TTL cleanup DELETE queries
--  Pure Sans-I/O, zero heap allocations, pooler-safe unnamed Extended Query.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Data.Types;    use PG_Data.Types;
with PG_Data.Values;   use PG_Data.Values;
with PG_Data.CRUD_SQL; use PG_Data.CRUD_SQL;

package PG_Data.Postgres
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   Max_TTL_Batch_Size : constant := 100_000;

   type Column_Index_Array is array (Column_Index) of Column_Index;

   ---------------------------------------------------------------------------
   --  1. ON CONFLICT Upserts
   ---------------------------------------------------------------------------

   type Conflict_Target_Kind is (Target_Columns, Target_Constraint);
   type Conflict_Action is (Do_Nothing, Do_Update);

   type Upsert_Spec is record
      Entity           : Entity_Metadata;
      Target_Kind      : Conflict_Target_Kind := Target_Columns;
      Target_Col_Count : Column_Count_Type    := 0;
      Target_Cols      : Column_Index_Array   := [others => 1];
      Constraint_Name  : Bounded_Ident        := Empty_Ident;
      Action           : Conflict_Action      := Do_Update;
      Update_Col_Count : Column_Count_Type    := 0;
      Update_Cols      : Column_Index_Array   := [others => 1];
      Returning_All    : Boolean              := True;
   end record;

   function Is_Valid_Upsert_Spec (Spec : Upsert_Spec) return Boolean is
     (Is_Valid_Entity_Metadata (Spec.Entity)
      and then
        (if Spec.Target_Kind = Target_Columns then
           Spec.Target_Col_Count >= 1
           and then
             (for all I in 1 .. Spec.Target_Col_Count =>
                Spec.Target_Cols (I) <= Spec.Entity.Column_Count)
           and then
             (for all I in 1 .. Spec.Target_Col_Count =>
                (for all J in I + 1 .. Spec.Target_Col_Count =>
                   Spec.Target_Cols (I) /= Spec.Target_Cols (J)))
         else
           Is_Valid_Ident (Spec.Constraint_Name))
      and then
        (if Spec.Action = Do_Update then
           Spec.Update_Col_Count >= 1
           and then
             (for all I in 1 .. Spec.Update_Col_Count =>
                Spec.Update_Cols (I) <= Spec.Entity.Column_Count)
           and then
             (for all I in 1 .. Spec.Update_Col_Count =>
                (for all J in I + 1 .. Spec.Update_Col_Count =>
                   Spec.Update_Cols (I) /= Spec.Update_Cols (J)))));

   procedure Build_Upsert_SQL
     (Spec   : Upsert_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Upsert_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   procedure Encode_Upsert_Command
     (Spec   : Upsert_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Upsert_Spec (Spec)
                  and then not Spec.Returning_All
                  and then Is_Valid_Params (Params),
          Post =>
            (if Status = Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   generic
      type Entity_Type is private;
      Default_Entity : Entity_Type;
      Spec           : Upsert_Spec;
      with procedure Bind_Insert_Params
        (Entity : Entity_Type;
         Params : in out Param_List;
         Status : out Data_Status);
      with procedure Map_Entity
        (Row    : Row_View;
         Data   : Octet_Array;
         Entity : out Entity_Type;
         Status : out Data_Status);
   package Typed_Upsert is

      type Upsert_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Entity        : Entity_Type        := Default_Entity;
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

      procedure Encode_Upsert
        (Entity : Entity_Type;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
        with Pre  => Is_Valid_Upsert_Spec (Spec)
                     and then Spec.Returning_All,
             Post =>
               (if Status = Data_OK then
                  Last >= 41
                  and then Last <= Output'Length
                  and then Output (Output'First) = Frontend_Tag_Parse
                  and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
                  and then Decode_Int32 (Output, Output'First + Last - 4) = 4
                else
                  Last = 0);

      procedure Decode_Upsert_Response
        (Buffer   : Octet_Array;
         Result   : out Upsert_Result;
         Consumed : out Byte_Count)
        with Post =>
          (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
          and then Consumed <= Buffer'Length;

   end Typed_Upsert;

   ---------------------------------------------------------------------------
   --  2. FOR UPDATE SKIP LOCKED / NOWAIT Row Locking & Queue Claiming
   ---------------------------------------------------------------------------

   type Lock_Strength is
     (Lock_For_Update,
      Lock_For_No_Key_Update,
      Lock_For_Share,
      Lock_For_Key_Share);

   type Lock_Wait_Policy is (Wait_Default, No_Wait, Skip_Locked);

   type Lock_Query_Spec is record
      Entity          : Entity_Metadata;
      Has_Filter      : Boolean          := False;
      Filter_Col      : Column_Index     := 1;
      Has_Time_Filter : Boolean          := False;
      Time_Col        : Column_Index     := 1;
      Order_Col       : Column_Index     := 1;
      Direction       : Sort_Direction   := Sort_Asc;
      Strength        : Lock_Strength    := Lock_For_Update;
      Wait_Policy     : Lock_Wait_Policy := Skip_Locked;
   end record;

   function Is_Valid_Lock_Query_Spec (Spec : Lock_Query_Spec) return Boolean is
     (Is_Valid_Entity_Metadata (Spec.Entity)
      and then
        (if Spec.Has_Filter then Spec.Filter_Col <= Spec.Entity.Column_Count)
      and then
        (if Spec.Has_Time_Filter then
           Spec.Time_Col <= Spec.Entity.Column_Count)
      and then Spec.Order_Col <= Spec.Entity.Column_Count);

   procedure Build_Locking_Select_SQL
     (Spec   : Lock_Query_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Lock_Query_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   type Claim_CTE_Spec is record
      Base      : Lock_Query_Spec;
      State_Col : Column_Index := 1;
   end record;

   function Is_Valid_Claim_CTE_Spec (Spec : Claim_CTE_Spec) return Boolean is
     (Is_Valid_Lock_Query_Spec (Spec.Base)
      and then Spec.State_Col <= Spec.Base.Entity.Column_Count);

   --  WITH "claimed" AS (SELECT "id" FROM "s"."t" [WHERE ...]
   --    ORDER BY "ord" ASC|DESC LIMIT $K FOR ... SKIP LOCKED)
   --  UPDATE "s"."t" SET "state_col" = $M FROM "claimed"
   --  WHERE "s"."t"."id" = "claimed"."id" RETURNING "s"."t"."c1", ...
   procedure Build_Claim_CTE_SQL
     (Spec   : Claim_CTE_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Claim_CTE_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   procedure Encode_Locking_Select
     (Spec   : Lock_Query_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Lock_Query_Spec (Spec)
                  and then Is_Valid_Params (Params),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Encode_Claim_CTE
     (Spec   : Claim_CTE_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Claim_CTE_Spec (Spec)
                  and then Is_Valid_Params (Params),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   generic
      type Entity_Type is private;
      Default_Entity : Entity_Type;
      Max_Batch_Size : Positive;
      with procedure Map_Entity
        (Row    : Row_View;
         Data   : Octet_Array;
         Entity : out Entity_Type;
         Status : out Data_Status);
   package Typed_Claim_Batch is

      subtype Batch_Count_Type is Natural range 0 .. Max_Batch_Size;
      subtype Batch_Index is Positive range 1 .. Max_Batch_Size;
      type Batch_Item_Array is array (Batch_Index) of Entity_Type;

      type Claim_Batch_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Count         : Batch_Count_Type   := 0;
         Items         : Batch_Item_Array   := [others => Default_Entity];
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

      procedure Decode_Batch_Response
        (Buffer   : Octet_Array;
         Result   : out Claim_Batch_Result;
         Consumed : out Byte_Count)
        with Post =>
          (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
          and then Consumed <= Buffer'Length
          and then (if Result.Outcome = Outcome_Empty then Result.Count = 0)
          and then (if Result.Outcome = Outcome_OK then Result.Count >= 1);

   end Typed_Claim_Batch;

   ---------------------------------------------------------------------------
   --  3. Generalized TTL Cleanup Queries
   ---------------------------------------------------------------------------

   type TTL_Comparison is (Older_Than, Older_Than_Or_Equal);

   type TTL_Cleanup_Spec is record
      Schema_Name   : Bounded_Ident  := Empty_Ident;
      Table_Name    : Bounded_Ident  := Empty_Ident;
      Id_Col        : Bounded_Ident  := Empty_Ident;
      Expiry_Col    : Bounded_Ident  := Empty_Ident;
      Comparison    : TTL_Comparison := Older_Than_Or_Equal;
      Batched       : Boolean        := True;
      Skip_Locked   : Boolean        := True;
      Has_Scope_Col : Boolean        := False;
      Scope_Col     : Bounded_Ident  := Empty_Ident;
   end record;

   function Is_Valid_TTL_Spec (Spec : TTL_Cleanup_Spec) return Boolean is
     (Is_Valid_Ident (Spec.Schema_Name)
      and then Is_Valid_Ident (Spec.Table_Name)
      and then Is_Valid_Ident (Spec.Id_Col)
      and then Is_Valid_Ident (Spec.Expiry_Col)
      and then (if Spec.Has_Scope_Col then Is_Valid_Ident (Spec.Scope_Col)));

   procedure Build_TTL_Cleanup_SQL
     (Spec   : TTL_Cleanup_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_TTL_Spec (Spec),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   type Cleanup_Result is record
      Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
      Status        : Data_Status        := Data_Incomplete_Response;
      Has_Ready     : Boolean            := False;
      Tx_Status     : Transaction_Status := Tx_Idle;
      Deleted_Count : UInt64             := 0;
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

   procedure Encode_TTL_Cleanup
     (Spec            : TTL_Cleanup_Spec;
      Cutoff_Micros   : Int64;
      Batch_Limit     : Positive;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Data_Status;
      Use_Timestamptz : Boolean := True)
     with Pre  => Is_Valid_TTL_Spec (Spec)
                  and then not Spec.Has_Scope_Col
                  and then Batch_Limit <= Max_TTL_Batch_Size,
          Post =>
            (if Status = Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Encode_Scoped_TTL_Cleanup
     (Spec            : TTL_Cleanup_Spec;
      Cutoff_Micros   : Int64;
      Scope_Value     : String;
      Batch_Limit     : Positive;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Data_Status;
      Use_Timestamptz : Boolean := True)
     with Pre  => Is_Valid_TTL_Spec (Spec)
                  and then Spec.Has_Scope_Col
                  and then Batch_Limit <= Max_TTL_Batch_Size,
          Post =>
            (if Status = Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_TTL_Cleanup_Response
     (Buffer   : Octet_Array;
      Result   : out Cleanup_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

end PG_Data.Postgres;
