--  Pure Sans-I/O SPARK Gold PostgreSQL store for fixed-window rate limiting.
--  Reuses PG_Data.Postgres ON CONFLICT upserts and generalized TTL cleanup
--  queries over the pooler-safe unnamed Extended Query wire path.

with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Values;
with PG_Data.CRUD_SQL;
with PG_Data.Query;
with PG_Data.Postgres;
with Rate_Limiter.Types; use Rate_Limiter.Types;

package Rate_Limiter.Postgres_Store
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type PG_Data.Postgres.Conflict_Target_Kind;
   use type PG_Data.Postgres.Conflict_Action;

   --  Seconds between Unix epoch (1970-01-01) and PG epoch (2000-01-01).
   PG_Epoch_Offset_Seconds : constant Interfaces.Integer_64 := 946_684_800;
   PG_Epoch_Offset_Micros  : constant Interfaces.Integer_64 :=
     946_684_800_000_000;
   Micros_Per_Second       : constant Interfaces.Integer_64 := 1_000_000;

   --  9999-12-31T23:59:59Z; guarantees safe microsecond multiplication.
   Max_PG_Unix_Seconds : constant Interfaces.Integer_64 := 253_402_300_799;

   Max_PG_Micros : constant Interfaces.Integer_64 :=
     (Max_PG_Unix_Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second;
   Min_PG_Micros : constant Interfaces.Integer_64 :=
     -PG_Epoch_Offset_Micros;

   procedure Unix_Seconds_To_PG_Micros
     (Seconds : Interfaces.Integer_64;
      Micros  : out PG_Wire.Types.Int64;
      OK      : out Boolean)
     with Contract_Cases =>
       ((Seconds in 0 .. Max_PG_Unix_Seconds) =>
          OK
          and then Micros =
            (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second
          and then Micros >= Min_PG_Micros
          and then Micros <= Max_PG_Micros,
        others =>
          not OK and then Micros = 0);

   procedure PG_Micros_To_Unix_Seconds
     (Micros  : PG_Wire.Types.Int64;
      Seconds : out Interfaces.Integer_64;
      OK      : out Boolean)
     with Post =>
       (if OK then
          Micros >= Min_PG_Micros
          and then Micros <= Max_PG_Micros
          and then Seconds in 0 .. Max_PG_Unix_Seconds
          and then
            (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second = Micros
        else
          Seconds = 0);

   ---------------------------------------------------------------------------
   --  Table Schema Metadata, Upsert Spec, and TTL Cleanup Spec
   ---------------------------------------------------------------------------

   Default_Schema_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('p'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('l'),
         5 => Character'Pos ('i'), 6 => Character'Pos ('c'),
         others => 0]);

   Default_Table_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 18,
      Data   =>
        [1  => Character'Pos ('r'), 2  => Character'Pos ('a'),
         3  => Character'Pos ('t'), 4  => Character'Pos ('e'),
         5  => Character'Pos ('_'), 6  => Character'Pos ('l'),
         7  => Character'Pos ('i'), 8  => Character'Pos ('m'),
         9  => Character'Pos ('i'), 10 => Character'Pos ('t'),
         11 => Character'Pos ('_'), 12 => Character'Pos ('w'),
         13 => Character'Pos ('i'), 14 => Character'Pos ('n'),
         15 => Character'Pos ('d'), 16 => Character'Pos ('o'),
         17 => Character'Pos ('w'), 18 => Character'Pos ('s'),
         others => 0]);

   Col_Id : constant PG_Data.Types.Bounded_Ident :=
     (Length => 2,
      Data   =>
        [1 => Character'Pos ('i'), 2 => Character'Pos ('d'), others => 0]);

   Col_Rate_Key : constant PG_Data.Types.Bounded_Ident :=
     (Length => 8,
      Data   =>
        [1 => Character'Pos ('r'), 2 => Character'Pos ('a'),
         3 => Character'Pos ('t'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('_'), 6 => Character'Pos ('k'),
         7 => Character'Pos ('e'), 8 => Character'Pos ('y'),
         others => 0]);

   Col_Window_Start : constant PG_Data.Types.Bounded_Ident :=
     (Length => 12,
      Data   =>
        [1  => Character'Pos ('w'), 2  => Character'Pos ('i'),
         3  => Character'Pos ('n'), 4  => Character'Pos ('d'),
         5  => Character'Pos ('o'), 6  => Character'Pos ('w'),
         7  => Character'Pos ('_'), 8  => Character'Pos ('s'),
         9  => Character'Pos ('t'), 10 => Character'Pos ('a'),
         11 => Character'Pos ('r'), 12 => Character'Pos ('t'),
         others => 0]);

   Col_Expires_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('e'), 2  => Character'Pos ('x'),
         3  => Character'Pos ('p'), 4  => Character'Pos ('i'),
         5  => Character'Pos ('r'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('s'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Col_Used_Count : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('u'), 2  => Character'Pos ('s'),
         3  => Character'Pos ('e'), 4  => Character'Pos ('d'),
         5  => Character'Pos ('_'), 6  => Character'Pos ('c'),
         7  => Character'Pos ('o'), 8  => Character'Pos ('u'),
         9  => Character'Pos ('n'), 10 => Character'Pos ('t'),
         others => 0]);

   Col_Last_Allowed : constant PG_Data.Types.Bounded_Ident :=
     (Length => 12,
      Data   =>
        [1  => Character'Pos ('l'), 2  => Character'Pos ('a'),
         3  => Character'Pos ('s'), 4  => Character'Pos ('t'),
         5  => Character'Pos ('_'), 6  => Character'Pos ('a'),
         7  => Character'Pos ('l'), 8  => Character'Pos ('l'),
         9  => Character'Pos ('o'), 10 => Character'Pos ('w'),
         11 => Character'Pos ('e'), 12 => Character'Pos ('d'),
         others => 0]);

   Idx_Id           : constant PG_Data.Types.Column_Index := 1;
   Idx_Rate_Key     : constant PG_Data.Types.Column_Index := 2;
   Idx_Window_Start : constant PG_Data.Types.Column_Index := 3;
   Idx_Expires_At   : constant PG_Data.Types.Column_Index := 4;
   Idx_Used_Count   : constant PG_Data.Types.Column_Index := 5;
   Idx_Last_Allowed : constant PG_Data.Types.Column_Index := 6;

   Window_Table_Metadata : constant PG_Data.CRUD_SQL.Entity_Metadata :=
     (Schema_Name       => Default_Schema_Name,
      Table_Name        => Default_Table_Name,
      Column_Count      => 6,
      Columns           =>
        [1 => (Name         => Col_Id,
               Expected_OID => PG_Wire.Types.OID_Int8,
               Nullable     => False),
         2 => (Name         => Col_Rate_Key,
               Expected_OID => PG_Wire.Types.OID_Bytea,
               Nullable     => False),
         3 => (Name         => Col_Window_Start,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         4 => (Name         => Col_Expires_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         5 => (Name         => Col_Used_Count,
               Expected_OID => PG_Wire.Types.OID_Int8,
               Nullable     => False),
         6 => (Name         => Col_Last_Allowed,
               Expected_OID => PG_Wire.Types.OID_Bool,
               Nullable     => False),
         others =>
           (Name         => PG_Data.Types.Empty_Ident,
            Expected_OID => PG_Wire.Types.OID_Unspecified,
            Nullable     => False)],
      Id_Index          => Idx_Id,
      Auto_Generated_Id => True);

   Window_Upsert_Spec : constant PG_Data.Postgres.Upsert_Spec :=
     (Entity           => Window_Table_Metadata,
      Target_Kind      => PG_Data.Postgres.Target_Columns,
      Target_Col_Count => 2,
      Target_Cols      => [1 => Idx_Rate_Key, 2 => Idx_Window_Start,
                           others => 1],
      Constraint_Name  => PG_Data.Types.Empty_Ident,
      Action           => PG_Data.Postgres.Do_Update,
      Update_Col_Count => 3,
      Update_Cols      => [1 => Idx_Expires_At, 2 => Idx_Used_Count,
                           3 => Idx_Last_Allowed, others => 1],
      Returning_All    => True);

   Window_TTL_Spec : constant PG_Data.Postgres.TTL_Cleanup_Spec :=
     (Schema_Name   => Default_Schema_Name,
      Table_Name    => Default_Table_Name,
      Id_Col        => Col_Id,
      Expiry_Col    => Col_Expires_At,
      Comparison    => PG_Data.Postgres.Older_Than_Or_Equal,
      Batched       => True,
      Skip_Locked   => True,
      Has_Scope_Col => False,
      Scope_Col     => PG_Data.Types.Empty_Ident);

   function Is_Valid_Window_Upsert_Spec
     (Spec : PG_Data.Postgres.Upsert_Spec) return Boolean
   is (PG_Data.Postgres.Is_Valid_Upsert_Spec (Spec)
       and then Spec.Entity.Column_Count = 6
       and then Spec.Entity.Id_Index = Idx_Id
       and then Spec.Entity.Auto_Generated_Id
       and then Spec.Target_Kind = PG_Data.Postgres.Target_Columns
       and then Spec.Target_Col_Count = 2
       and then Spec.Target_Cols (1) = Idx_Rate_Key
       and then Spec.Target_Cols (2) = Idx_Window_Start
       and then Spec.Action = PG_Data.Postgres.Do_Update
       and then Spec.Returning_All);

   function Make_Window_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
     with Pre  => PG_Data.Types.Is_Valid_Ident (Schema_Name)
                  and then PG_Data.Types.Is_Valid_Ident (Table_Name),
          Post => PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata
                    (Make_Window_Metadata'Result)
                  and then Make_Window_Metadata'Result.Column_Count = 6
                  and then Make_Window_Metadata'Result.Id_Index = Idx_Id
                  and then Make_Window_Metadata'Result.Auto_Generated_Id;

   function Make_Window_Upsert_Spec
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.Postgres.Upsert_Spec
     with Pre  => PG_Data.Types.Is_Valid_Ident (Schema_Name)
                  and then PG_Data.Types.Is_Valid_Ident (Table_Name),
          Post => Is_Valid_Window_Upsert_Spec (Make_Window_Upsert_Spec'Result);

   function Make_TTL_Cleanup_Spec
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident;
      Batched     : Boolean := True;
      Skip_Locked : Boolean := True)
      return PG_Data.Postgres.TTL_Cleanup_Spec
     with Pre  => PG_Data.Types.Is_Valid_Ident (Schema_Name)
                  and then PG_Data.Types.Is_Valid_Ident (Table_Name),
          Post => PG_Data.Postgres.Is_Valid_TTL_Spec
                    (Make_TTL_Cleanup_Spec'Result)
                  and then not Make_TTL_Cleanup_Spec'Result.Has_Scope_Col;

   ---------------------------------------------------------------------------
   --  Window Counter Row Model & PG_Data.Postgres.Typed_Upsert Instantiation
   ---------------------------------------------------------------------------

   type Window_Row is record
      Id               : PG_Wire.Types.Int64   := 0;
      Key              : Rate_Key              := Empty_Key;
      Window_Start_Sec : Interfaces.Integer_64 := 0;
      Expires_At_Sec   : Interfaces.Integer_64 := 0;
      Used_Count       : PG_Wire.Types.Int64   := 0;
      Last_Allowed     : Boolean               := False;
   end record;

   Empty_Window_Row : constant Window_Row :=
     (Id               => 0,
      Key              => Empty_Key,
      Window_Start_Sec => 0,
      Expires_At_Sec   => 0,
      Used_Count       => 0,
      Last_Allowed     => False);

   function Window_Row_Valid (Row : Window_Row) return Boolean is
     (Key_Valid (Row.Key)
      and then Row.Window_Start_Sec in 0 .. Max_PG_Unix_Seconds
      and then Row.Expires_At_Sec in 0 .. Max_PG_Unix_Seconds
      and then Row.Window_Start_Sec < Row.Expires_At_Sec
      and then Row.Used_Count in 0 .. PG_Wire.Types.Int64 (Max_Limit_Quota));

   procedure Bind_Window_Insert
     (Entity : Window_Row;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Map_Window_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Window_Row;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Types.Row_Spans_In_Bounds (Row, Data),
          Post => (if Status = PG_Data.Types.Data_OK then
                     Window_Row_Valid (Entity));

   --  Direct ON CONFLICT DO UPDATE upsert for seeding/resetting window rows.
   package Window_Row_Upsert is new PG_Data.Postgres.Typed_Upsert
     (Entity_Type        => Window_Row,
      Default_Entity     => Empty_Window_Row,
      Spec               => Window_Upsert_Spec,
      Bind_Insert_Params => Bind_Window_Insert,
      Map_Entity         => Map_Window_Row);

   --  Single-row response decoder for atomic window counter upserts.
   package Window_Single_Query is new PG_Data.Query.Single_Query
     (Row_Type    => Window_Row,
      Default_Row => Empty_Window_Row,
      Map_Row     => Map_Window_Row);

   ---------------------------------------------------------------------------
   --  Atomic Window Counter Upsert Codec & Decision Mapping
   ---------------------------------------------------------------------------

   --  Builds pooler-safe atomic conditional-increment ON CONFLICT SQL:
   --    INSERT INTO "s"."t" ("rate_key", "window_start", "expires_at",
   --      "used_count", "last_allowed")
   --    VALUES ($1, $2, $3, CASE WHEN $4 <= $5 THEN $4 ELSE 0 END, $4 <= $5)
   --    ON CONFLICT ("rate_key", "window_start") DO UPDATE SET
   --      "used_count" = CASE WHEN "s"."t"."used_count" + $4 <= $5
   --        THEN "s"."t"."used_count" + $4 ELSE "s"."t"."used_count" END,
   --      "last_allowed" = ("s"."t"."used_count" + $4 <= $5),
   --      "expires_at" = GREATEST("s"."t"."expires_at", EXCLUDED."expires_at")
   --    RETURNING "id", "rate_key", "window_start", "expires_at",
   --      "used_count", "last_allowed"
   procedure Build_Atomic_Check_SQL
     (Spec   : PG_Data.Postgres.Upsert_Spec;
      SQL    : out PG_Data.Types.Bounded_SQL;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => Is_Valid_Window_Upsert_Spec (Spec),
          Post => (if Status = PG_Data.Types.Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   --  Validates Request and encodes an unnamed Extended Query batch for the
   --  atomic window counter upsert. If Validation_Status /= Status_OK, no
   --  wire bytes are emitted (Last = 0) so callers can return Error_Decision
   --  without touching PostgreSQL.
   procedure Encode_Check_Upsert
     (Spec              : PG_Data.Postgres.Upsert_Spec;
      Request           : Check_Request;
      Output            : in out PG_Wire.Types.Octet_Array;
      Last              : out PG_Wire.Types.Byte_Count;
      Status            : out PG_Data.Types.Data_Status;
      Validation_Status : out Decision_Status)
     with Pre  => Is_Valid_Window_Upsert_Spec (Spec),
          Post =>
            Validation_Status /= Status_Throttled
            and then
              (if Status = PG_Data.Types.Data_OK then
                 Validation_Status = Status_OK
                 and then Last >= 41
                 and then Last <= Output'Length
                 and then Output (Output'First) =
                            PG_Wire.Types.Frontend_Tag_Parse
                 and then Output (Output'First + Last - 5) =
                            PG_Wire.Types.Frontend_Tag_Sync
                 and then PG_Wire.Codec.Decode_Int32
                            (Output, Output'First + Last - 4) = 4
               else
                 Last = 0);

   --  Maps a decoded PostgreSQL upsert row + outcome to a flat, consistent
   --  Rate_Decision. Fails closed to Status_Backend_Error on any PG error or
   --  invariant mismatch.
   procedure Map_Upsert_To_Decision
     (Request  : Check_Request;
      Row      : Window_Row;
      Outcome  : PG_Data.Types.Operation_Outcome;
      Decision : out Rate_Decision)
     with Post => Decision_Consistent (Decision);

   --  Decodes the backend wire response for an atomic check upsert and maps
   --  it to a formally consistent Rate_Decision while surfacing ReadyForQuery.
   procedure Decode_Check_Response
     (Request    : Check_Request;
      Buffer     : PG_Wire.Types.Octet_Array;
      Decision   : out Rate_Decision;
      Consumed   : out PG_Wire.Types.Byte_Count;
      PG_Outcome : out PG_Data.Types.Operation_Outcome;
      Has_Ready  : out Boolean;
      Tx_Status  : out PG_Wire.Types.Transaction_Status)
     with Post =>
       Decision_Consistent (Decision)
       and then (PG_Outcome /= PG_Data.Types.Outcome_Protocol_Error) =
                  Has_Ready
       and then Consumed <= Buffer'Length;

   ---------------------------------------------------------------------------
   --  Generalized TTL Cleanup Codec (Delegated to PG_Data.Postgres)
   ---------------------------------------------------------------------------

   procedure Encode_TTL_Cleanup
     (Spec        : PG_Data.Postgres.TTL_Cleanup_Spec;
      Now_Seconds : Interfaces.Integer_64;
      Batch_Limit : Positive;
      Output      : in out PG_Wire.Types.Octet_Array;
      Last        : out PG_Wire.Types.Byte_Count;
      Status      : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Postgres.Is_Valid_TTL_Spec (Spec)
                  and then not Spec.Has_Scope_Col
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds
                  and then Batch_Limit <= PG_Data.Postgres.Max_TTL_Batch_Size,
          Post =>
            (if Status = PG_Data.Types.Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) =
                          PG_Wire.Types.Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) =
                          PG_Wire.Types.Frontend_Tag_Sync
               and then PG_Wire.Codec.Decode_Int32
                          (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_TTL_Cleanup_Response
     (Buffer   : PG_Wire.Types.Octet_Array;
      Result   : out PG_Data.Postgres.Cleanup_Result;
      Consumed : out PG_Wire.Types.Byte_Count)
     with Post =>
       (Result.Outcome /= PG_Data.Types.Outcome_Protocol_Error) =
         Result.Has_Ready
       and then Consumed <= Buffer'Length;

end Rate_Limiter.Postgres_Store;
