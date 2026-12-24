--  Implementation of Rate_Limiter.Postgres_Backend.

package body Rate_Limiter.Postgres_Backend
  with SPARK_Mode => On
is
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;

   procedure Check_And_Record
     (State    : in out Backend_State;
      Request  : Check_Request;
      Decision : out Rate_Decision)
   is
      Req_Buf    : PG_Wire.Types.Octet_Array (1 .. Wire_Buffer_Size) :=
        [others => 0];
      Resp_Buf   : PG_Wire.Types.Octet_Array (1 .. Wire_Buffer_Size);
      Req_Len    : PG_Wire.Types.Byte_Count;
      Resp_Len   : PG_Wire.Types.Byte_Count;
      Consumed   : PG_Wire.Types.Byte_Count;
      Enc_Status : PG_Data.Types.Data_Status;
      Val_Status : Decision_Status;
      Exch_OK    : Boolean;
      Outcome    : PG_Data.Types.Operation_Outcome;
      Has_Ready  : Boolean;
      Tx_Status  : PG_Wire.Types.Transaction_Status;
   begin
      Encode_Check_Upsert
        (Spec              => Upsert_Config,
         Request           => Request,
         Output            => Req_Buf,
         Last              => Req_Len,
         Status            => Enc_Status,
         Validation_Status => Val_Status);

      if Val_Status /= Status_OK then
         Decision := Error_Decision (Val_Status);
         return;
      end if;

      if Enc_Status /= PG_Data.Types.Data_OK then
         State.Last_Status  := Enc_Status;
         State.Last_Outcome := PG_Data.Types.Outcome_Buffer_Overflow;
         State.Last_Ready   := False;
         Decision           := Error_Decision (Status_Backend_Error);
         return;
      end if;

      Exchange_Round_Trip
        (Transport => State.Transport,
         Request   => Req_Buf (1 .. Req_Len),
         Response  => Resp_Buf,
         Resp_Len  => Resp_Len,
         OK        => Exch_OK);

      if not Exch_OK
        or else Resp_Len = 0
        or else Resp_Len > Resp_Buf'Length
      then
         State.Last_Status  := PG_Data.Types.Data_Incomplete_Response;
         State.Last_Outcome := PG_Data.Types.Outcome_Protocol_Error;
         State.Last_Ready   := False;
         Decision           := Error_Decision (Status_Backend_Error);
         return;
      end if;

      Decode_Check_Response
        (Request    => Request,
         Buffer     => Resp_Buf (1 .. Resp_Len),
         Decision   => Decision,
         Consumed   => Consumed,
         PG_Outcome => Outcome,
         Has_Ready  => Has_Ready,
         Tx_Status  => Tx_Status);
      pragma Unreferenced (Consumed);

      State.Last_Outcome := Outcome;
      State.Last_Status  :=
        (if Outcome = PG_Data.Types.Outcome_OK then
           PG_Data.Types.Data_OK
         else
           PG_Data.Types.Data_Protocol_Error);
      State.Last_Ready   := Has_Ready;
      State.Last_Tx      := Tx_Status;
      if State.Checks_Count < Interfaces.Unsigned_64'Last then
         State.Checks_Count := State.Checks_Count + 1;
      end if;
   end Check_And_Record;

   procedure Purge_Expired
     (State       : in out Backend_State;
      Now_Seconds : Interfaces.Integer_64;
      Batch_Limit : Positive;
      Deleted     : out PG_Wire.Types.UInt64;
      OK          : out Boolean)
   is
      Req_Buf    : PG_Wire.Types.Octet_Array (1 .. Wire_Buffer_Size) :=
        [others => 0];
      Resp_Buf   : PG_Wire.Types.Octet_Array (1 .. Wire_Buffer_Size);
      Req_Len    : PG_Wire.Types.Byte_Count;
      Resp_Len   : PG_Wire.Types.Byte_Count;
      Consumed   : PG_Wire.Types.Byte_Count;
      Enc_Status : PG_Data.Types.Data_Status;
      Exch_OK    : Boolean;
      Cleanup    : PG_Data.Postgres.Cleanup_Result;
   begin
      Deleted := 0;
      OK      := False;

      Encode_TTL_Cleanup
        (Spec        => TTL_Config,
         Now_Seconds => Now_Seconds,
         Batch_Limit => Batch_Limit,
         Output      => Req_Buf,
         Last        => Req_Len,
         Status      => Enc_Status);

      if Enc_Status /= PG_Data.Types.Data_OK then
         State.Last_Status  := Enc_Status;
         State.Last_Outcome := PG_Data.Types.Outcome_Buffer_Overflow;
         State.Last_Ready   := False;
         return;
      end if;

      Exchange_Round_Trip
        (Transport => State.Transport,
         Request   => Req_Buf (1 .. Req_Len),
         Response  => Resp_Buf,
         Resp_Len  => Resp_Len,
         OK        => Exch_OK);

      if not Exch_OK
        or else Resp_Len = 0
        or else Resp_Len > Resp_Buf'Length
      then
         State.Last_Status  := PG_Data.Types.Data_Incomplete_Response;
         State.Last_Outcome := PG_Data.Types.Outcome_Protocol_Error;
         State.Last_Ready   := False;
         return;
      end if;

      Decode_TTL_Cleanup_Response
        (Buffer   => Resp_Buf (1 .. Resp_Len),
         Result   => Cleanup,
         Consumed => Consumed);
      pragma Unreferenced (Consumed);

      State.Last_Outcome := Cleanup.Outcome;
      State.Last_Status  := Cleanup.Status;
      State.Last_Ready   := Cleanup.Has_Ready;
      State.Last_Tx      := Cleanup.Tx_Status;

      if Cleanup.Outcome = PG_Data.Types.Outcome_OK then
         Deleted := Cleanup.Deleted_Count;
         OK      := True;
         if State.Cleanups_Done < Interfaces.Unsigned_64'Last then
            State.Cleanups_Done := State.Cleanups_Done + 1;
         end if;
      end if;
   end Purge_Expired;

end Rate_Limiter.Postgres_Backend;
