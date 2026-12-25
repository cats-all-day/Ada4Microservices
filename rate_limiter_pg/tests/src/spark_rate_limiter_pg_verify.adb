--  Implementation of Spark_Rate_Limiter_PG_Verify.

with Rate_Limiter_PG.Store;

package body Spark_Rate_Limiter_PG_Verify
  with SPARK_Mode => On
is
   procedure Stub_Exchange
     (Transport : in out Stub_Transport;
      Request   : PG_Wire.Types.Octet_Array;
      Response  : out PG_Wire.Types.Octet_Array;
      Resp_Len  : out PG_Wire.Types.Byte_Count;
      OK        : out Boolean)
   is
      pragma Unreferenced (Request);
   begin
      if Transport.Round_Trips < Natural'Last - 1 then
         Transport.Round_Trips := Transport.Round_Trips + 1;
      end if;
      Response := [others => 0];
      Resp_Len := 0;
      OK       := False;
   end Stub_Exchange;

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
   is
      Buf      : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      Consumed : PG_Wire.Types.Byte_Count;
      Up_Res   : Rate_Limiter_PG.Store.Window_Row_Upsert.Upsert_Result;
      Row      : constant Rate_Limiter_PG.Store.Window_Row :=
        (Id               => 1,
         Key              => Key,
         Window_Start_Sec => 100,
         Expires_At_Sec   => 160,
         Used_Count       => 1,
         Last_Allowed     => True);
   begin
      PG_Backend.Limiter.Evaluate (State, Key, Rule, Now_Seconds, D1);
      PG_Backend.Limiter.Evaluate_String_Key
        (State, Key_Text, Rule, Now_Seconds, D2);
      PG_Backend.Limiter.Evaluate_Composite_Key
        (State, Scope, Subject, Rule, Now_Seconds, D3);
      PG_Backend.Purge_Expired (State, Now_Seconds, 100, Deleted, Purge_OK);

      Rate_Limiter_PG.Store.Window_Row_Upsert.Encode_Upsert
        (Entity => Row,
         Output => Buf,
         Last   => Last,
         Status => Upsert_Stat);
      Rate_Limiter_PG.Store.Window_Row_Upsert.Decode_Upsert_Response
        (Buffer   => Buf (1 .. Last),
         Result   => Up_Res,
         Consumed => Consumed);
      pragma Unreferenced (Consumed);
      Up_Outcome := Up_Res.Outcome;
   end Exercise_Postgres;

end Spark_Rate_Limiter_PG_Verify;
