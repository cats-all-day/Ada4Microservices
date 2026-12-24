--  SPARK_Mode => On verification unit instantiating Rate_Limiter generics so
--  GNATprove proves every VC inside generic bodies (Memory_Table, Limiter,
--  and Postgres_Backend).

with Interfaces;
with PG_Wire.Types;
with PG_Data.Types;
with Rate_Limiter.Types;            use Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;
with Rate_Limiter.Postgres_Backend;

package Spark_Rate_Limiter_Verify
  with SPARK_Mode => On
is
   package Small_Table is new Rate_Limiter.Memory_Table (Max_Entries => 4);
   package Large_Table is new Rate_Limiter.Memory_Table (Max_Entries => 256);

   package Small_Limiter is new Rate_Limiter.Limiter
     (Backend_State => Small_Table.Rate_Table,
      State_Valid   => Small_Table.Table_Invariant,
      Execute_Check => Small_Table.Check_And_Record);

   package Large_Limiter is new Rate_Limiter.Limiter
     (Backend_State => Large_Table.Rate_Table,
      State_Valid   => Large_Table.Table_Invariant,
      Execute_Check => Large_Table.Check_And_Record);

   type Stub_Transport is record
      Round_Trips : Natural := 0;
   end record;

   function Stub_Transport_Valid (T : Stub_Transport) return Boolean is
     (T.Round_Trips < Natural'Last)
     with Ghost;

   procedure Stub_Exchange
     (Transport : in out Stub_Transport;
      Request   : PG_Wire.Types.Octet_Array;
      Response  : out PG_Wire.Types.Octet_Array;
      Resp_Len  : out PG_Wire.Types.Byte_Count;
      OK        : out Boolean)
     with Pre  => Stub_Transport_Valid (Transport),
          Post => Stub_Transport_Valid (Transport)
                  and then Resp_Len <= Response'Length;

   package PG_Backend is new Rate_Limiter.Postgres_Backend
     (Transport_State     => Stub_Transport,
      Transport_Valid     => Stub_Transport_Valid,
      Exchange_Round_Trip => Stub_Exchange,
      Wire_Buffer_Size    => 2048);

   procedure Exercise_Small
     (T           : in out Small_Table.Rate_Table;
      Key_Text    : String;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      D1          : out Rate_Decision;
      D2          : out Rate_Decision;
      D3          : out Rate_Decision;
      Purged      : out Small_Table.Entry_Count)
     with Pre => Small_Table.Table_Invariant (T)
                 and then Now_Seconds in 0 .. Max_Timestamp_Seconds;

   procedure Exercise_Large
     (T           : in out Large_Table.Rate_Table;
      Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision)
     with Pre => Large_Table.Table_Invariant (T);

   procedure Exercise_Postgres
     (State       : in out PG_Backend.Backend_State;
      Key         : Rate_Key;
      Key_Text    : String;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      D1          : out Rate_Decision;
      D2          : out Rate_Decision;
      D3          : out Rate_Decision;
      Deleted     : out PG_Wire.Types.UInt64;
      Purge_OK    : out Boolean;
      Upsert_Stat : out PG_Data.Types.Data_Status;
      Up_Outcome  : out PG_Data.Types.Operation_Outcome)
     with Pre => PG_Backend.State_Valid (State)
                 and then Now_Seconds in 0 .. Max_Timestamp_Seconds;

end Spark_Rate_Limiter_Verify;
