--  PostgreSQL repository-facing hooks, checked Unix-seconds <-> TIMESTAMPTZ
--  conversion, static entity metadata for public.app_sessions, and concrete
--  PG_Data.Repository instantiation (pure Sans-I/O wire framing).

with Interfaces;
with PG_Wire.Types;
with PG_Data.Types;
with PG_Data.Values;
with PG_Data.CRUD_SQL;
with PG_Data.Repository;
with App_Session_Management.Types;     use App_Session_Management.Types;
with App_Session_Management.Lifecycle; use App_Session_Management.Lifecycle;

package App_Session_Management_PG.Store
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
      Status  : out Session_Status)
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

   --  Converts PostgreSQL TIMESTAMPTZ microseconds back to whole Unix seconds.
   --  Rejects pre-1970 timestamps, post-9999 timestamps, and sub-second
   --  truncation so round-trips are exact.
   procedure PG_Micros_To_Unix_Seconds
     (Micros  : Interfaces.Integer_64;
      Seconds : out Timestamp_Seconds;
      Status  : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Micros >= Min_PG_Micros
          and then Micros <= Max_PG_Micros
          and then Seconds <= Max_PG_Unix_Seconds
          and then
            (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second = Micros
        else
          Seconds = 0);

   --  Default SQL schema/table identifiers for session persistence.
   Default_Schema_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 6,
      Data   =>
        [1 => Character'Pos ('p'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('l'),
         5 => Character'Pos ('i'), 6 => Character'Pos ('c'),
         others => 0]);

   Default_Table_Name : constant PG_Data.Types.Bounded_Ident :=
     (Length => 12,
      Data   =>
        [1  => Character'Pos ('a'), 2  => Character'Pos ('p'),
         3  => Character'Pos ('p'), 4  => Character'Pos ('_'),
         5  => Character'Pos ('s'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('s'), 8  => Character'Pos ('s'),
         9  => Character'Pos ('i'), 10 => Character'Pos ('o'),
         11 => Character'Pos ('n'), 12 => Character'Pos ('s'),
         others => 0]);

   Col_Token_Hash : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('t'), 2  => Character'Pos ('o'),
         3  => Character'Pos ('k'), 4  => Character'Pos ('e'),
         5  => Character'Pos ('n'), 6  => Character'Pos ('_'),
         7  => Character'Pos ('h'), 8  => Character'Pos ('a'),
         9  => Character'Pos ('s'), 10 => Character'Pos ('h'),
         others => 0]);

   Col_Subject : constant PG_Data.Types.Bounded_Ident :=
     (Length => 7,
      Data   =>
        [1 => Character'Pos ('s'), 2 => Character'Pos ('u'),
         3 => Character'Pos ('b'), 4 => Character'Pos ('j'),
         5 => Character'Pos ('e'), 6 => Character'Pos ('c'),
         7 => Character'Pos ('t'), others => 0]);

   Col_Created_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('c'), 2  => Character'Pos ('r'),
         3  => Character'Pos ('e'), 4  => Character'Pos ('a'),
         5  => Character'Pos ('t'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('d'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Col_Last_Seen_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 12,
      Data   =>
        [1  => Character'Pos ('l'), 2  => Character'Pos ('a'),
         3  => Character'Pos ('s'), 4  => Character'Pos ('t'),
         5  => Character'Pos ('_'), 6  => Character'Pos ('s'),
         7  => Character'Pos ('e'), 8  => Character'Pos ('e'),
         9  => Character'Pos ('n'), 10 => Character'Pos ('_'),
         11 => Character'Pos ('a'), 12 => Character'Pos ('t'),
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

   Col_Absolute_Expires_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 19,
      Data   =>
        [1  => Character'Pos ('a'), 2  => Character'Pos ('b'),
         3  => Character'Pos ('s'), 4  => Character'Pos ('o'),
         5  => Character'Pos ('l'), 6  => Character'Pos ('u'),
         7  => Character'Pos ('t'), 8  => Character'Pos ('e'),
         9  => Character'Pos ('_'), 10 => Character'Pos ('e'),
         11 => Character'Pos ('x'), 12 => Character'Pos ('p'),
         13 => Character'Pos ('i'), 14 => Character'Pos ('r'),
         15 => Character'Pos ('e'), 16 => Character'Pos ('s'),
         17 => Character'Pos ('_'), 18 => Character'Pos ('a'),
         19 => Character'Pos ('t'), others => 0]);

   Col_Revoked : constant PG_Data.Types.Bounded_Ident :=
     (Length => 7,
      Data   =>
        [1 => Character'Pos ('r'), 2 => Character'Pos ('e'),
         3 => Character'Pos ('v'), 4 => Character'Pos ('o'),
         5 => Character'Pos ('k'), 6 => Character'Pos ('e'),
         7 => Character'Pos ('d'), others => 0]);

   Col_Revoked_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('r'), 2  => Character'Pos ('e'),
         3  => Character'Pos ('v'), 4  => Character'Pos ('o'),
         5  => Character'Pos ('k'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('d'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Col_Metadata : constant PG_Data.Types.Bounded_Ident :=
     (Length => 8,
      Data   =>
        [1 => Character'Pos ('m'), 2 => Character'Pos ('e'),
         3 => Character'Pos ('t'), 4 => Character'Pos ('a'),
         5 => Character'Pos ('d'), 6 => Character'Pos ('a'),
         7 => Character'Pos ('t'), 8 => Character'Pos ('a'),
         others => 0]);

   function Make_Session_Table_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
     with Pre  => PG_Data.Types.Is_Valid_Ident (Schema_Name)
                  and then PG_Data.Types.Is_Valid_Ident (Table_Name),
          Post => PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata
                    (Make_Session_Table_Metadata'Result);

   Session_Table_Metadata : constant PG_Data.CRUD_SQL.Entity_Metadata :=
     (Schema_Name       => Default_Schema_Name,
      Table_Name        => Default_Table_Name,
      Column_Count      => 9,
      Columns           =>
        [1 => (Name         => Col_Token_Hash,
               Expected_OID => PG_Wire.Types.OID_Bytea,
               Nullable     => False),
         2 => (Name         => Col_Subject,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => False),
         3 => (Name         => Col_Created_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         4 => (Name         => Col_Last_Seen_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         5 => (Name         => Col_Expires_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         6 => (Name         => Col_Absolute_Expires_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         7 => (Name         => Col_Revoked,
               Expected_OID => PG_Wire.Types.OID_Bool,
               Nullable     => False),
         8 => (Name         => Col_Revoked_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => True),
         9 => (Name         => Col_Metadata,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => True),
         others =>
           (Name         => PG_Data.Types.Empty_Ident,
            Expected_OID => PG_Wire.Types.OID_Unspecified,
            Nullable     => False)],
      Id_Index          => 1,
      Auto_Generated_Id => False);

   --  Parameter binders and row mapper for PG_Data.Repository.
   procedure Bind_Session_Hash
     (Id     : Token_Hash;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Bind_Session_Insert
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Bind_Session_Update
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Map_Session_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Session_Record;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Types.Row_Spans_In_Bounds (Row, Data),
          Post => (if Status = PG_Data.Types.Data_OK then
                     Session_Invariant (Entity));

   --  Concrete pooler-safe PG_Data repository for public.app_sessions.
   package PG_Session_Repository is new PG_Data.Repository
     (Entity_Type        => Session_Record,
      Default_Entity     => Empty_Session,
      Id_Type            => Token_Hash,
      Max_Page_Size      => 32,
      Metadata           => Session_Table_Metadata,
      Bind_Id            => Bind_Session_Hash,
      Bind_Insert_Params => Bind_Session_Insert,
      Bind_Update_Params => Bind_Session_Update,
      Map_Entity         => Map_Session_Row);

   --  Encodes DELETE FROM "public"."app_sessions" WHERE "expires_at" <= $1
   --  OR "revoked" = TRUE.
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
     (Outcome : PG_Data.Types.Operation_Outcome) return Session_Status;

end App_Session_Management_PG.Store;
