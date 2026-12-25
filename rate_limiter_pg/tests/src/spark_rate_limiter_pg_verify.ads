--  SPARK_Mode => On verification unit instantiating Rate_Limiter_PG.Backend
--  so GNATprove proves every VC inside the generic PostgreSQL backend body.

with Interfaces;
with PG_Wire.Types;
with PG_Data.Types;
with Rate_Limiter.Types;      use Rate_Limiter.Types;
with Rate_Limiter_PG.Backend;

package Spark_Rate_Limiter_PG_Verify
  with SPARK_Mode => On
is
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

   package PG_Backend is new Rate_Limiter_PG.Backend
     (Transport_State     => Stub_Transport,
      Transport_Valid     => Stub_Transport_Valid,
      Exchange_Round_Trip => Stub_Exchange,
      Wire_Buffer_Size    => 2048);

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

end Spark_Rate_Limiter_PG_Verify;
