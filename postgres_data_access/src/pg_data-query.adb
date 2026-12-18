--  Implementation of PG_Data.Query non-generic encoders and generic bounded /
--  single-row query execution runners.

package body PG_Data.Query
  with SPARK_Mode => On
is

   procedure Encode_Query
     (SQL           : Octet_Array;
      Params        : Param_List;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Data_Status;
      Result_Format : Format_Code := Format_Binary;
      Max_Rows      : Row_Limit   := 0)
   is
   begin
      Encode_Extended_Query
        (SQL              => SQL,
         Params           => Params,
         Output           => Output,
         Last             => Last,
         Status           => Status,
         Result_Format    => Result_Format,
         Include_Describe => True,
         Max_Rows         => Max_Rows);
   end Encode_Query;

   procedure Encode_Command
     (SQL    : Octet_Array;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
   begin
      Encode_Extended_Query
        (SQL              => SQL,
         Params           => Params,
         Output           => Output,
         Last             => Last,
         Status           => Status,
         Result_Format    => Format_Binary,
         Include_Describe => False,
         Max_Rows         => 0);
   end Encode_Command;

   procedure Decode_Command
     (Buffer   : Octet_Array;
      Result   : out Command_Result;
      Consumed : out Byte_Count)
   is
   begin
      Decode_Command_Response
        (Buffer          => Buffer,
         Result          => Result,
         Consumed        => Consumed,
         Expect_Describe => False);
   end Decode_Command;

   package body Bounded_Query is

      function Empty_Result return Query_Result;

      function Empty_Result return Query_Result is
        ((Outcome       => Outcome_Protocol_Error,
          Status        => Data_Incomplete_Response,
          Has_Ready     => False,
          Tx_Status     => Tx_Idle,
          Count         => 0,
          Rows          => [others => Default_Row],
          Has_More_Rows => False,
          Affected_Rows => 0,
          Backend_Error => Empty_Backend_Error));

      procedure Start
        (R               : out Runner;
         Expect_Describe : Boolean             := True;
         Overflow_Policy : Row_Overflow_Policy := Reject_Overflow)
      is
      begin
         Begin_Exchange (R.Exchange, Expect_Describe => Expect_Describe);
         R.Policy        := Overflow_Policy;
         R.Finished      := False;
         R.Count         := 0;
         R.Rows          := [others => Default_Row];
         R.Has_More_Rows := False;
         R.Failed        := False;
         R.Fail_Outcome  := Outcome_OK;
         R.Fail_Status   := Data_OK;
      end Start;

      procedure Feed_Frame
        (R        : in out Runner;
         Data     : Octet_Array;
         Consumed : out Byte_Count;
         Status   : out Data_Status)
      is
         Event      : Exchange_Event;
         Row        : Row_View;
         Item       : Row_Type;
         Map_Status : Data_Status;
      begin
         Step_Backend (R.Exchange, Data, Event, Row);
         Consumed := Event.Consumed;
         Status   := Event.Status;

         case Event.Kind is
            when Event_Need_More_Data =>
               Status := Data_Incomplete_Response;

            when Event_Protocol_Error =>
               R.Finished := True;

            when Event_Completed =>
               R.Finished := True;

            when Event_Row_Description =>
               if Event.Column_Overflow and then not R.Failed then
                  R.Failed       := True;
                  R.Fail_Outcome := Outcome_Buffer_Overflow;
                  R.Fail_Status  := Data_Column_Limit_Exceeded;
               end if;

            when Event_Data_Row =>
               if not R.Failed then
                  if R.Count = Max_Rows then
                     if R.Policy = Track_Has_More then
                        R.Has_More_Rows := True;
                     else
                        R.Failed       := True;
                        R.Fail_Outcome := Outcome_Buffer_Overflow;
                        R.Fail_Status  := Data_Row_Limit_Exceeded;
                     end if;
                  else
                     Map_Row (Row, Data, Item, Map_Status);
                     if Map_Status /= Data_OK then
                        R.Failed      := True;
                        R.Fail_Status := Map_Status;
                        if Map_Status = Data_Buffer_Overflow then
                           R.Fail_Outcome := Outcome_Buffer_Overflow;
                        else
                           R.Fail_Outcome := Outcome_Decode_Error;
                        end if;
                     else
                        R.Count          := R.Count + 1;
                        R.Rows (R.Count) := Item;
                     end if;
                  end if;
               end if;

            when Event_Progress | Event_Command_Complete
               | Event_Error_Response =>
               if Event.Column_Overflow and then not R.Failed then
                  R.Failed       := True;
                  R.Fail_Outcome := Outcome_Buffer_Overflow;
                  R.Fail_Status  := Data_Column_Limit_Exceeded;
               end if;
         end case;
      end Feed_Frame;

      procedure Extract_Result
        (R      : Runner;
         Result : out Query_Result)
      is
      begin
         Result := Empty_Result;
         if not R.Exchange.Has_Ready then
            Result.Outcome   := Outcome_Protocol_Error;
            Result.Status    := R.Exchange.Last_Status;
            Result.Has_Ready := False;
            return;
         end if;

         Result.Has_Ready     := True;
         Result.Tx_Status     := R.Exchange.Tx_Status;
         Result.Affected_Rows := R.Exchange.Affected_Rows;
         Result.Backend_Error := R.Exchange.Backend_Error;

         if R.Exchange.Phase = Ex_Completed_With_Error then
            Result.Status := Data_OK;
            if Is_Constraint_Violation (R.Exchange.Backend_Error) then
               Result.Outcome := Outcome_Constraint_Error;
            else
               Result.Outcome := Outcome_Backend_Error;
            end if;
            return;
         end if;

         if R.Failed then
            Result.Outcome := R.Fail_Outcome;
            Result.Status  := R.Fail_Status;
            Result.Count   := R.Count;
            Result.Rows    := R.Rows;
            return;
         end if;

         Result.Status        := Data_OK;
         Result.Count         := R.Count;
         Result.Rows          := R.Rows;
         Result.Has_More_Rows := R.Has_More_Rows;
         if R.Count = 0 then
            Result.Outcome := Outcome_Empty;
         else
            Result.Outcome := Outcome_OK;
         end if;
      end Extract_Result;

      procedure Decode_Response
        (Buffer          : Octet_Array;
         Result          : out Query_Result;
         Consumed        : out Byte_Count;
         Expect_Describe : Boolean             := True;
         Overflow_Policy : Row_Overflow_Policy := Reject_Overflow)
      is
         R          : Runner;
         Offset     : Byte_Count := 0;
         Step_Used  : Byte_Count;
         Step_Stat  : Data_Status;
      begin
         Result   := Empty_Result;
         Consumed := 0;
         Start
           (R,
            Expect_Describe => Expect_Describe,
            Overflow_Policy => Overflow_Policy);

         while Offset < Buffer'Length and then not R.Finished loop
            pragma Loop_Invariant (Runner_Valid (R));
            pragma Loop_Invariant (Offset < Buffer'Length);
            Feed_Frame
              (R, Buffer (Buffer'First + Offset .. Buffer'Last),
               Step_Used, Step_Stat);
            if Step_Used = 0 then
               if not R.Finished then
                  Result.Outcome := Outcome_Protocol_Error;
                  Result.Status  :=
                    (if Step_Stat = Data_OK then Data_Incomplete_Response
                     else Step_Stat);
                  return;
               end if;
               exit;
            end if;
            Offset := Offset + Step_Used;
         end loop;

         if not R.Finished then
            Result.Outcome := Outcome_Protocol_Error;
            Result.Status  := Data_Incomplete_Response;
            return;
         end if;

         Consumed := Offset;
         Extract_Result (R, Result);
      end Decode_Response;

   end Bounded_Query;

   package body Single_Query is

      function Empty_Result return Single_Result;

      function Empty_Result return Single_Result is
        ((Outcome       => Outcome_Protocol_Error,
          Status        => Data_Incomplete_Response,
          Has_Ready     => False,
          Tx_Status     => Tx_Idle,
          Item          => Default_Row,
          Backend_Error => Empty_Backend_Error));

      procedure Start
        (R               : out Runner;
         Expect_Describe : Boolean := True)
      is
      begin
         Begin_Exchange (R.Exchange, Expect_Describe => Expect_Describe);
         R.Finished     := False;
         R.Row_Count    := 0;
         R.Item         := Default_Row;
         R.Failed       := False;
         R.Fail_Outcome := Outcome_OK;
         R.Fail_Status  := Data_OK;
      end Start;

      procedure Feed_Frame
        (R        : in out Runner;
         Data     : Octet_Array;
         Consumed : out Byte_Count;
         Status   : out Data_Status)
      is
         Event      : Exchange_Event;
         Row        : Row_View;
         Mapped     : Row_Type;
         Map_Status : Data_Status;
      begin
         Step_Backend (R.Exchange, Data, Event, Row);
         Consumed := Event.Consumed;
         Status   := Event.Status;

         case Event.Kind is
            when Event_Need_More_Data =>
               Status := Data_Incomplete_Response;

            when Event_Protocol_Error | Event_Completed =>
               R.Finished := True;

            when Event_Row_Description =>
               if Event.Column_Overflow and then not R.Failed then
                  R.Failed       := True;
                  R.Fail_Outcome := Outcome_Buffer_Overflow;
                  R.Fail_Status  := Data_Column_Limit_Exceeded;
               end if;

            when Event_Data_Row =>
               if R.Row_Count < Natural'Last then
                  R.Row_Count := R.Row_Count + 1;
               end if;
               if not R.Failed then
                  if R.Row_Count = 1 then
                     Map_Row (Row, Data, Mapped, Map_Status);
                     if Map_Status /= Data_OK then
                        R.Failed      := True;
                        R.Fail_Status := Map_Status;
                        if Map_Status = Data_Buffer_Overflow then
                           R.Fail_Outcome := Outcome_Buffer_Overflow;
                        else
                           R.Fail_Outcome := Outcome_Decode_Error;
                        end if;
                     else
                        R.Item := Mapped;
                     end if;
                  else
                     R.Failed       := True;
                     R.Fail_Outcome := Outcome_Too_Many_Rows;
                     R.Fail_Status  := Data_Row_Limit_Exceeded;
                  end if;
               end if;

            when Event_Progress | Event_Command_Complete
               | Event_Error_Response =>
               if Event.Column_Overflow and then not R.Failed then
                  R.Failed       := True;
                  R.Fail_Outcome := Outcome_Buffer_Overflow;
                  R.Fail_Status  := Data_Column_Limit_Exceeded;
               end if;
         end case;
      end Feed_Frame;

      procedure Extract_Result
        (R      : Runner;
         Result : out Single_Result)
      is
      begin
         Result := Empty_Result;
         if not R.Exchange.Has_Ready then
            Result.Outcome   := Outcome_Protocol_Error;
            Result.Status    := R.Exchange.Last_Status;
            Result.Has_Ready := False;
            return;
         end if;

         Result.Has_Ready     := True;
         Result.Tx_Status     := R.Exchange.Tx_Status;
         Result.Backend_Error := R.Exchange.Backend_Error;

         if R.Exchange.Phase = Ex_Completed_With_Error then
            Result.Status := Data_OK;
            if Is_Constraint_Violation (R.Exchange.Backend_Error) then
               Result.Outcome := Outcome_Constraint_Error;
            else
               Result.Outcome := Outcome_Backend_Error;
            end if;
            return;
         end if;

         if R.Failed then
            Result.Outcome := R.Fail_Outcome;
            Result.Status  := R.Fail_Status;
            return;
         end if;

         Result.Status := Data_OK;
         if R.Row_Count = 0 then
            Result.Outcome := Outcome_Not_Found;
         else
            Result.Outcome := Outcome_OK;
            Result.Item    := R.Item;
         end if;
      end Extract_Result;

      procedure Decode_Response
        (Buffer          : Octet_Array;
         Result          : out Single_Result;
         Consumed        : out Byte_Count;
         Expect_Describe : Boolean := True)
      is
         R         : Runner;
         Offset    : Byte_Count := 0;
         Step_Used : Byte_Count;
         Step_Stat : Data_Status;
      begin
         Result   := Empty_Result;
         Consumed := 0;
         Start (R, Expect_Describe => Expect_Describe);

         while Offset < Buffer'Length and then not R.Finished loop
            pragma Loop_Invariant (Runner_Valid (R));
            pragma Loop_Invariant (Offset < Buffer'Length);
            Feed_Frame
              (R, Buffer (Buffer'First + Offset .. Buffer'Last),
               Step_Used, Step_Stat);
            if Step_Used = 0 then
               if not R.Finished then
                  Result.Outcome := Outcome_Protocol_Error;
                  Result.Status  :=
                    (if Step_Stat = Data_OK then Data_Incomplete_Response
                     else Step_Stat);
                  return;
               end if;
               exit;
            end if;
            Offset := Offset + Step_Used;
         end loop;

         if not R.Finished then
            Result.Outcome := Outcome_Protocol_Error;
            Result.Status  := Data_Incomplete_Response;
            return;
         end if;

         Consumed := Offset;
         Extract_Result (R, Result);
      end Decode_Response;

   end Single_Query;

end PG_Data.Query;
