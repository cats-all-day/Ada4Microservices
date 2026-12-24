--  Pure Sans-I/O SPARK Gold PostgreSQL-backed rate limiter backend conforming
--  to the Rate_Limiter.Limiter generic facade. Callers inject a bounded
--  round-trip transport (e.g., over pg_pooler in production or an in-memory
--  wire harness in unit tests and SPARK proofs).

with Interfaces;
with PG_Wire.Types;
with PG_Data.Types;
with PG_Data.Postgres;
with Rate_Limiter.Types;          use Rate_Limiter.Types;
with Rate_Limiter.Limiter;
with Rate_Limiter.Postgres_Store; use Rate_Limiter.Postgres_Store;

generic
   type Transport_State is limited private;
   with function Transport_Valid (T : Transport_State) return Boolean
     with Ghost;
   with procedure Exchange_Round_Trip
     (Transport : in out Transport_State;
      Request   : PG_Wire.Types.Octet_Array;
      Response  : out PG_Wire.Types.Octet_Array;
      Resp_Len  : out PG_Wire.Types.Byte_Count;
      OK        : out Boolean);
   Wire_Buffer_Size : Positive := 2048;
   Upsert_Config    : PG_Data.Postgres.Upsert_Spec :=
     Rate_Limiter.Postgres_Store.Window_Upsert_Spec;
   TTL_Config       : PG_Data.Postgres.TTL_Cleanup_Spec :=
     Rate_Limiter.Postgres_Store.Window_TTL_Spec;
package Rate_Limiter.Postgres_Backend
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   type Backend_State is limited record
      Transport     : Transport_State;
      Last_Outcome  : PG_Data.Types.Operation_Outcome :=
        PG_Data.Types.Outcome_OK;
      Last_Status   : PG_Data.Types.Data_Status :=
        PG_Data.Types.Data_OK;
      Last_Ready    : Boolean := False;
      Last_Tx       : PG_Wire.Types.Transaction_Status :=
        PG_Wire.Types.Tx_Idle;
      Checks_Count  : Interfaces.Unsigned_64 := 0;
      Cleanups_Done : Interfaces.Unsigned_64 := 0;
   end record;

   function State_Valid (State : Backend_State) return Boolean is
     (Transport_Valid (State.Transport)
      and then Is_Valid_Window_Upsert_Spec (Upsert_Config)
      and then PG_Data.Postgres.Is_Valid_TTL_Spec (TTL_Config)
      and then not TTL_Config.Has_Scope_Col)
     with Ghost;

   --  Executes a shared PostgreSQL atomic window upsert check over the
   --  caller-supplied Sans-I/O transport and maps the response to a flat,
   --  formally consistent Rate_Decision.
   procedure Check_And_Record
     (State    : in out Backend_State;
      Request  : Check_Request;
      Decision : out Rate_Decision)
     with Pre  => State_Valid (State),
          Post => State_Valid (State)
                  and then Decision_Consistent (Decision);

   --  Executes a batched TTL cleanup DELETE over the caller-supplied Sans-I/O
   --  transport using PG_Data.Postgres generalized TTL cleanup queries.
   procedure Purge_Expired
     (State       : in out Backend_State;
      Now_Seconds : Interfaces.Integer_64;
      Batch_Limit : Positive;
      Deleted     : out PG_Wire.Types.UInt64;
      OK          : out Boolean)
     with Pre  => State_Valid (State)
                  and then Now_Seconds in 0 .. Max_Timestamp_Seconds
                  and then Batch_Limit <= PG_Data.Postgres.Max_TTL_Batch_Size,
          Post => State_Valid (State);

   --  Concrete Rate_Limiter.Limiter facade backed by PostgreSQL.
   package Limiter is new Rate_Limiter.Limiter
     (Backend_State => Backend_State,
      State_Valid   => State_Valid,
      Execute_Check => Check_And_Record);

end Rate_Limiter.Postgres_Backend;
