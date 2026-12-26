--  PostgreSQL repository-facing hooks, static entity metadata for
--  public.otp_challenges, concrete PG_Data.Repository and Single_Query
--  instantiations, and active lookup/cleanup query encoders (pure Sans-I/O).

with PG_Wire.Types;
with PG_Data.Types;
with PG_Data.Values;
with PG_Data.CRUD_SQL;
with PG_Data.Query;
with PG_Data.Repository;
with Interfaces;
with One_Time_Code.Types;      use One_Time_Code.Types;
with One_Time_Code.Challenges; use One_Time_Code.Challenges;

package One_Time_Code_PG.Store
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type PG_Data.Types.Data_Status;

   --  Seconds between Unix epoch (1970-01-01) and PG epoch (2000-01-01).
   PG_Epoch_Offset_Seconds : constant Interfaces.Integer_64 := 946_684_800;
   PG_Epoch_Offset_Micros  : constant Interfaces.Integer_64 :=
     946_684_800_000_000;
   Micros_Per_Second       : constant Interfaces.Integer_64 := 1_000_000;

   --  9999-12-31T23:59:59Z; guarantees safe microsecond multiplication.
   Max_PG_Unix_Seconds : constant Timestamp_Seconds := 253_402_300_799;

   Max_PG_Micros : constant Interfaces.Integer_64 :=
     (Max_PG_Unix_Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second;
   Min_PG_Micros : constant Interfaces.Integer_64 :=
     -PG_Epoch_Offset_Micros;

   procedure Unix_Seconds_To_PG_Micros
     (Seconds : Timestamp_Seconds;
      Micros  : out Interfaces.Integer_64;
      Status  : out OTP_Status)
     with Contract_Cases =>
       (Seconds <= Max_PG_Unix_Seconds =>
          Status = Status_OK
          and then Micros =
            (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second
          and then Micros >= Min_PG_Micros
          and then Micros <= Max_PG_Micros,
        Seconds > Max_PG_Unix_Seconds =>
          Status = Status_Timestamp_Overflow
          and then Micros = 0);

   procedure PG_Micros_To_Unix_Seconds
     (Micros  : Interfaces.Integer_64;
      Seconds : out Timestamp_Seconds;
      Status  : out OTP_Status)
     with Post =>
       (if Status = Status_OK then
          Micros >= Min_PG_Micros
          and then Micros <= Max_PG_Micros
          and then Seconds <= Max_PG_Unix_Seconds
          and then
            (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second = Micros
        else
          Seconds = 0);

   Default_Schema_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('p'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('l'),
         5 => Character'Pos ('i'), 6 => Character'Pos ('c'),
         others => 0]);

   Default_Table_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 14,
      Data   =>
        [1  => Character'Pos ('o'), 2  => Character'Pos ('t'),
         3  => Character'Pos ('p'), 4  => Character'Pos ('_'),
         5  => Character'Pos ('c'), 6  => Character'Pos ('h'),
         7  => Character'Pos ('a'), 8  => Character'Pos ('l'),
         9  => Character'Pos ('l'), 10 => Character'Pos ('e'),
         11 => Character'Pos ('n'), 12 => Character'Pos ('g'),
         13 => Character'Pos ('e'), 14 => Character'Pos ('s'),
         others => 0]);

   Col_Id : constant PG_Data.Types.Bounded_Ident :=
     (Length => 2,
      Data   => [1 => Character'Pos ('i'), 2 => Character'Pos ('d'),
                 others => 0]);

   Col_Subject : constant PG_Data.Types.Bounded_Ident :=
     (Length => 7,
      Data   =>
        [1 => Character'Pos ('s'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('j'),
         5 => Character'Pos ('e'), 6 => Character'Pos ('c'),
         7 => Character'Pos ('t'), others => 0]);

   Col_Kind : constant PG_Data.Types.Bounded_Ident :=
     (Length => 4,
      Data   =>
        [1 => Character'Pos ('k'), 2 => Character'Pos ('i'),
         3 => Character'Pos ('n'), 4 => Character'Pos ('d'),
         others => 0]);

   Col_Code_Hash : constant PG_Data.Types.Bounded_Ident :=
     (Length => 9,
      Data   =>
        [1 => Character'Pos ('c'), 2 => Character'Pos ('o'),
         3 => Character'Pos ('d'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('_'), 6 => Character'Pos ('h'),
         7 => Character'Pos ('a'), 8 => Character'Pos ('s'),
         9 => Character'Pos ('h'), others => 0]);

   Col_Created_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('c'), 2  => Character'Pos ('r'),
         3  => Character'Pos ('e'), 4  => Character'Pos ('a'),
         5  => Character'Pos ('t'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('d'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('a'), 10 => Character'Pos ('t'),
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

   Col_Attempt_Count : constant PG_Data.Types.Bounded_Ident :=
     (Length => 13,
      Data   =>
        [1  => Character'Pos ('a'), 2  => Character'Pos ('t'),
         3  => Character'Pos ('t'), 4  => Character'Pos ('e'),
         5  => Character'Pos ('m'), 6  => Character'Pos ('p'),
         7  => Character'Pos ('t'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('c'), 10 => Character'Pos ('o'),
         11 => Character'Pos ('u'), 12 => Character'Pos ('n'),
         13 => Character'Pos ('t'), others => 0]);

   Col_Max_Attempts : constant PG_Data.Types.Bounded_Ident :=
     (Length => 12,
      Data   =>
        [1  => Character'Pos ('m'), 2  => Character'Pos ('a'),
         3  => Character'Pos ('x'), 4  => Character'Pos ('_'),
         5  => Character'Pos ('a'), 6  => Character'Pos ('t'),
         7  => Character'Pos ('t'), 8  => Character'Pos ('e'),
         9  => Character'Pos ('m'), 10 => Character'Pos ('p'),
         11 => Character'Pos ('t'), 12 => Character'Pos ('s'),
         others => 0]);

   Col_Consumed : constant PG_Data.Types.Bounded_Ident :=
     (Length => 8,
      Data   =>
        [1 => Character'Pos ('c'), 2 => Character'Pos ('o'),
         3 => Character'Pos ('n'), 4 => Character'Pos ('s'),
         5 => Character'Pos ('u'), 6 => Character'Pos ('m'),
         7 => Character'Pos ('e'), 8 => Character'Pos ('d'),
         others => 0]);

   Col_Consumed_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 11,
      Data   =>
        [1  => Character'Pos ('c'), 2  => Character'Pos ('o'),
         3  => Character'Pos ('n'), 4  => Character'Pos ('s'),
         5  => Character'Pos ('u'), 6  => Character'Pos ('m'),
         7  => Character'Pos ('e'), 8  => Character'Pos ('d'),
         9  => Character'Pos ('_'), 10 => Character'Pos ('a'),
         11 => Character'Pos ('t'), others => 0]);

   function Make_Challenge_Table_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
     with Pre  => PG_Data.Types.Is_Valid_Ident (Schema_Name)
                  and then PG_Data.Types.Is_Valid_Ident (Table_Name),
          Post => PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata
                    (Make_Challenge_Table_Metadata'Result);

   Challenge_Table_Metadata : constant PG_Data.CRUD_SQL.Entity_Metadata :=
     (Schema_Name       => Default_Schema_Name,
      Table_Name        => Default_Table_Name,
      Column_Count      => 10,
      Columns           =>
        [1  => (Name         => Col_Id,
                Expected_OID => PG_Wire.Types.OID_UUID,
                Nullable     => False),
         2  => (Name         => Col_Subject,
                Expected_OID => PG_Wire.Types.OID_Text,
                Nullable     => False),
         3  => (Name         => Col_Kind,
                Expected_OID => PG_Wire.Types.OID_Int2,
                Nullable     => False),
         4  => (Name         => Col_Code_Hash,
                Expected_OID => PG_Wire.Types.OID_Bytea,
                Nullable     => False),
         5  => (Name         => Col_Created_At,
                Expected_OID => PG_Wire.Types.OID_Timestamptz,
                Nullable     => False),
         6  => (Name         => Col_Expires_At,
                Expected_OID => PG_Wire.Types.OID_Timestamptz,
                Nullable     => False),
         7  => (Name         => Col_Attempt_Count,
                Expected_OID => PG_Wire.Types.OID_Int4,
                Nullable     => False),
         8  => (Name         => Col_Max_Attempts,
                Expected_OID => PG_Wire.Types.OID_Int4,
                Nullable     => False),
         9  => (Name         => Col_Consumed,
                Expected_OID => PG_Wire.Types.OID_Bool,
                Nullable     => False),
         10 => (Name         => Col_Consumed_At,
                Expected_OID => PG_Wire.Types.OID_Timestamptz,
                Nullable     => True),
         others =>
           (Name         => PG_Data.Types.Empty_Ident,
            Expected_OID => PG_Wire.Types.OID_Unspecified,
            Nullable     => False)],
      Id_Index          => 1,
      Auto_Generated_Id => False);

   --  Parameter binders and row mapper for PG_Data.Repository / Single_Query.
   procedure Bind_Challenge_Id
     (Id     : Challenge_Id;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Bind_Challenge_Insert
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Bind_Challenge_Update
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Map_Challenge_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Challenge_Record;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Types.Row_Spans_In_Bounds (Row, Data),
          Post => (if Status = PG_Data.Types.Data_OK then
                     Challenge_Invariant (Entity));

   --  Concrete pooler-safe PG_Data repository for public.otp_challenges.
   package PG_OTP_Repository is new PG_Data.Repository
     (Entity_Type        => Challenge_Record,
      Default_Entity     => Empty_Challenge,
      Id_Type            => Challenge_Id,
      Max_Page_Size      => 32,
      Metadata           => Challenge_Table_Metadata,
      Bind_Id            => Bind_Challenge_Id,
      Bind_Insert_Params => Bind_Challenge_Insert,
      Bind_Update_Params => Bind_Challenge_Update,
      Map_Entity         => Map_Challenge_Row);

   --  Concrete single-row query decoder for active/hash lookups.
   package PG_OTP_Single_Query is new PG_Data.Query.Single_Query
     (Row_Type    => Challenge_Record,
      Default_Row => Empty_Challenge,
      Map_Row     => Map_Challenge_Row);

   --  Encodes SELECT ... FROM "public"."otp_challenges" WHERE "subject" = $1
   --  AND "consumed" = FALSE AND "attempt_count" < "max_attempts" AND
   --  "expires_at" > $2 ORDER BY "created_at" DESC LIMIT 1.
   procedure Encode_Find_Active_By_Subject
     (Subject : Bounded_Subject;
      Now     : Timestamp_Seconds;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
     with Pre  => Is_Valid_Subject (Subject),
          Post =>
            (if Status = PG_Data.Types.Data_OK then
               Last >= 41 and then Last <= Output'Length
             else
               Last = 0);

   --  Encodes SELECT ... FROM "public"."otp_challenges" WHERE "subject" = $1
   --  ORDER BY "created_at" DESC LIMIT 1 (regardless of consumed/locked state,
   --  allowing Verify_Challenge to distinguish replay vs lockout vs expiry).
   procedure Encode_Find_Latest_By_Subject
     (Subject : Bounded_Subject;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
     with Pre  => Is_Valid_Subject (Subject),
          Post =>
            (if Status = PG_Data.Types.Data_OK then
               Last >= 41 and then Last <= Output'Length
             else
               Last = 0);

   --  Encodes SELECT ... FROM "public"."otp_challenges" WHERE "code_hash" = $1
   --  LIMIT 1.
   procedure Encode_Find_By_Code_Hash
     (Hash   : Code_Hash;
      Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
     with Post =>
       (if Status = PG_Data.Types.Data_OK then
          Last >= 41 and then Last <= Output'Length
        else
          Last = 0);

   --  Encodes DELETE FROM "public"."otp_challenges" WHERE "expires_at" <= $1
   --  OR "consumed" = TRUE.
   procedure Encode_Delete_Expired_Query
     (Now    : Timestamp_Seconds;
      Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
     with Post =>
       (if Status = PG_Data.Types.Data_OK then
          Last >= 34 and then Last <= Output'Length
        else
          Last = 0);

   function Map_PG_Outcome
     (Outcome : PG_Data.Types.Operation_Outcome) return OTP_Status;

end One_Time_Code_PG.Store;
