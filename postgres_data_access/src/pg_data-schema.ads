--  Read-only PostgreSQL schema validation (validate-only; never generates DDL
--  or modifies schema state). Distinguishes valid schema, missing table,
--  missing column, type mismatch, nullability mismatch, backend errors,
--  decode errors, and protocol errors while surfacing ReadyForQuery Tx state.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Data.Types;    use PG_Data.Types;
with PG_Data.Protocol; use PG_Data.Protocol;

package PG_Data.Schema
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_32;

   Max_Schema_Tables : constant := 16;
   subtype Schema_Table_Count is Natural range 0 .. Max_Schema_Tables;
   subtype Schema_Table_Index is Positive range 1 .. Max_Schema_Tables;

   type Expected_Column is record
      Name         : Bounded_Ident := (Length => 0, Data => [others => 0]);
      Expected_OID : OID           := OID_Unspecified;
      Nullable     : Boolean       := False;
   end record;

   type Expected_Column_Array is array (Column_Index) of Expected_Column;

   type Expected_Table is record
      Schema_Name  : Bounded_Ident := (Length => 0, Data => [others => 0]);
      Table_Name   : Bounded_Ident := (Length => 0, Data => [others => 0]);
      Column_Count : Column_Count_Type := 0;
      Columns      : Expected_Column_Array :=
        [others =>
           (Name         => (Length => 0, Data => [others => 0]),
            Expected_OID => OID_Unspecified,
            Nullable     => False)];
   end record;

   function Is_Valid_Expected_Table (T : Expected_Table) return Boolean is
     (Is_Valid_Ident (T.Schema_Name)
      and then Is_Valid_Ident (T.Table_Name)
      and then T.Column_Count >= 1
      and then
        (for all I in 1 .. T.Column_Count =>
           Is_Valid_Ident (T.Columns (I).Name)
           and then T.Columns (I).Expected_OID /= OID_Unspecified)
      and then
        (for all I in 1 .. T.Column_Count =>
           (for all J in I + 1 .. T.Column_Count =>
              not Ident_Equals (T.Columns (I).Name, T.Columns (J).Name))));

   type Expected_Table_Array is array (Schema_Table_Index) of Expected_Table;

   type Expected_Schema is record
      Table_Count : Schema_Table_Count := 0;
      Tables      : Expected_Table_Array :=
        [others =>
           (Schema_Name  => (Length => 0, Data => [others => 0]),
            Table_Name   => (Length => 0, Data => [others => 0]),
            Column_Count => 0,
            Columns      =>
              [others =>
                 (Name         => (Length => 0, Data => [others => 0]),
                  Expected_OID => OID_Unspecified,
                  Nullable     => False)])];
   end record;

   function Is_Valid_Expected_Schema (S : Expected_Schema) return Boolean is
     (S.Table_Count >= 1
      and then
        (for all T in 1 .. S.Table_Count =>
           Is_Valid_Expected_Table (S.Tables (T))));

   --  Read-only pg_catalog introspection query (never DDL).
   Catalog_Validate_SQL : constant String :=
     "SELECT a.attname::text, a.atttypid, NOT a.attnotnull " &
     "FROM pg_catalog.pg_namespace n " &
     "JOIN pg_catalog.pg_class c ON c.relnamespace = n.oid " &
     "LEFT JOIN pg_catalog.pg_attribute a " &
     "ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped " &
     "WHERE n.nspname = $1 AND c.relname = $2 " &
     "AND c.relkind IN ('r', 'p', 'v', 'm', 'f') " &
     "ORDER BY a.attnum";

   type Schema_Validation_Kind is
     (Schema_Valid,
      Schema_Missing_Table,
      Schema_Missing_Column,
      Schema_Type_Mismatch,
      Schema_Nullability_Mismatch,
      Schema_Backend_Error,
      Schema_Protocol_Error,
      Schema_Decode_Error);

   type Schema_Validation_Result is record
      Kind                  : Schema_Validation_Kind := Schema_Protocol_Error;
      Has_Ready             : Boolean                := False;
      Tx_Status             : Transaction_Status     := Tx_Idle;
      Table_Name            : Bounded_Ident          :=
        (Length => 0, Data => [others => 0]);
      Mismatch_Column_Index : Column_Index           := 1;
      Mismatch_Column_Name  : Bounded_Ident          :=
        (Length => 0, Data => [others => 0]);
      Expected_OID          : OID                    := OID_Unspecified;
      Actual_OID            : OID                    := OID_Unspecified;
      Expected_Nullable     : Boolean                := False;
      Actual_Nullable       : Boolean                := False;
      Observed_Column_Count : Natural                := 0;
      Backend_Error         : Backend_Error_Info     :=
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

   type Observed_Column_State is record
      Found           : Boolean := False;
      Actual_OID      : OID     := OID_Unspecified;
      Actual_Nullable : Boolean := False;
   end record;

   type Observed_Array is array (Column_Index) of Observed_Column_State;

   function Evaluate_Observed
     (Expected    : Expected_Table;
      Table_Found : Boolean;
      Observed    : Observed_Array) return Schema_Validation_Result
     with Pre  => Is_Valid_Expected_Table (Expected),
          Post =>
            Evaluate_Observed'Result.Kind in
              Schema_Valid | Schema_Missing_Table | Schema_Missing_Column
              | Schema_Type_Mismatch | Schema_Nullability_Mismatch
            and then
              (Evaluate_Observed'Result.Kind = Schema_Valid) =
                (Table_Found
                 and then
                   (for all I in 1 .. Expected.Column_Count =>
                      Observed (I).Found
                      and then Observed (I).Actual_OID =
                                 Expected.Columns (I).Expected_OID
                      and then Observed (I).Actual_Nullable =
                                 Expected.Columns (I).Nullable))
            and then
              (Evaluate_Observed'Result.Kind = Schema_Missing_Table) =
                (not Table_Found)
            and then
              (if Evaluate_Observed'Result.Kind = Schema_Missing_Column then
                 Table_Found
                 and then Evaluate_Observed'Result.Mismatch_Column_Index <=
                            Expected.Column_Count
                 and then
                   not Observed
                         (Evaluate_Observed'Result.Mismatch_Column_Index)
                         .Found)
            and then
              (if Evaluate_Observed'Result.Kind = Schema_Type_Mismatch then
                 Table_Found
                 and then Evaluate_Observed'Result.Mismatch_Column_Index <=
                            Expected.Column_Count
                 and then
                   Observed
                     (Evaluate_Observed'Result.Mismatch_Column_Index).Found
                 and then Evaluate_Observed'Result.Actual_OID /=
                            Evaluate_Observed'Result.Expected_OID)
            and then
              (if Evaluate_Observed'Result.Kind =
                    Schema_Nullability_Mismatch
               then
                 Table_Found
                 and then Evaluate_Observed'Result.Mismatch_Column_Index <=
                            Expected.Column_Count
                 and then
                   Observed
                     (Evaluate_Observed'Result.Mismatch_Column_Index).Found
                 and then Evaluate_Observed'Result.Actual_OID =
                            Evaluate_Observed'Result.Expected_OID
                 and then Evaluate_Observed'Result.Actual_Nullable /=
                            Evaluate_Observed'Result.Expected_Nullable);

   procedure Encode_Validate_Table
     (Expected : Expected_Table;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Data_Status)
     with Pre  => Is_Valid_Expected_Table (Expected),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   type Table_Validator is record
      Expected      : Expected_Table;
      Exchange      : Query_Exchange;
      Finished      : Boolean := False;
      Table_Found   : Boolean := False;
      Observed_Cols : Natural := 0;
      Observed      : Observed_Array :=
        [others =>
           (Found           => False,
            Actual_OID      => OID_Unspecified,
            Actual_Nullable => False)];
      Decode_Failed : Boolean := False;
   end record;

   function Validator_Valid (V : Table_Validator) return Boolean is
     (Is_Valid_Expected_Table (V.Expected)
      and then Exchange_Invariant (V.Exchange)
      and then V.Finished = not Is_Exchange_Active (V.Exchange)
      and then (if not V.Finished then not V.Exchange.Has_Ready));

   procedure Start_Validation
     (V        : out Table_Validator;
      Expected : Expected_Table)
     with Pre  => Is_Valid_Expected_Table (Expected),
          Post => Validator_Valid (V)
                  and then not V.Finished
                  and then not V.Table_Found
                  and then not V.Decode_Failed;

   procedure Feed_Validation_Frame
     (V        : in out Table_Validator;
      Data     : Octet_Array;
      Consumed : out Byte_Count;
      Status   : out Data_Status)
     with Pre  => Validator_Valid (V) and then not V.Finished,
          Post => Validator_Valid (V) and then Consumed <= Data'Length;

   procedure Extract_Validation_Result
     (V      : Table_Validator;
      Result : out Schema_Validation_Result)
     with Pre  => Validator_Valid (V) and then V.Finished,
          Post =>
            (Result.Kind /= Schema_Protocol_Error) = Result.Has_Ready;

   procedure Decode_Validate_Table_Response
     (Expected : Expected_Table;
      Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
     with Pre  => Is_Valid_Expected_Table (Expected),
          Post =>
            (Result.Kind /= Schema_Protocol_Error) = Result.Has_Ready
            and then Consumed <= Buffer'Length;

   --  Sequential batch coordinator for validating multiple expected tables.
   type Schema_Batch_Validator is record
      Schema       : Expected_Schema;
      Current_Idx  : Schema_Table_Index := 1;
      Validated    : Schema_Table_Count := 0;
      All_Valid    : Boolean            := True;
      First_Result : Schema_Validation_Result;
      Completed    : Boolean            := False;
   end record;

   function Batch_Valid (B : Schema_Batch_Validator) return Boolean is
     (Is_Valid_Expected_Schema (B.Schema)
      and then B.Current_Idx <= B.Schema.Table_Count
      and then B.Validated <= B.Schema.Table_Count);

   procedure Start_Batch
     (B      : out Schema_Batch_Validator;
      Schema : Expected_Schema)
     with Pre  => Is_Valid_Expected_Schema (Schema),
          Post => Batch_Valid (B)
                  and then B.Current_Idx = 1
                  and then B.Validated = 0
                  and then B.All_Valid
                  and then not B.Completed;

   procedure Encode_Current_Table
     (B      : Schema_Batch_Validator;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Batch_Valid (B) and then not B.Completed,
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
             else
               Last = 0);

   procedure Process_Current_Response
     (B        : in out Schema_Batch_Validator;
      Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
     with Pre  => Batch_Valid (B) and then not B.Completed,
          Post =>
            Batch_Valid (B)
            and then (Result.Kind /= Schema_Protocol_Error) = Result.Has_Ready
            and then Consumed <= Buffer'Length;

end PG_Data.Schema;
