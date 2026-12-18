--  Implementation of read-only PostgreSQL schema validation against
--  pg_catalog metadata.

with PG_Data.Values; use PG_Data.Values;

package body PG_Data.Schema
  with SPARK_Mode => On
is

   function Empty_Validation_Result
     (Table_Name : Bounded_Ident) return Schema_Validation_Result;

   function Empty_Validation_Result
     (Table_Name : Bounded_Ident) return Schema_Validation_Result
   is
   begin
      return
        (Kind                  => Schema_Protocol_Error,
         Has_Ready             => False,
         Tx_Status             => Tx_Idle,
         Table_Name            => Table_Name,
         Mismatch_Column_Index => 1,
         Mismatch_Column_Name  => Empty_Ident,
         Expected_OID          => OID_Unspecified,
         Actual_OID            => OID_Unspecified,
         Expected_Nullable     => False,
         Actual_Nullable       => False,
         Observed_Column_Count => 0,
         Backend_Error         => Empty_Backend_Error);
   end Empty_Validation_Result;

   function Evaluate_Observed
     (Expected    : Expected_Table;
      Table_Found : Boolean;
      Observed    : Observed_Array) return Schema_Validation_Result
   is
      Res : Schema_Validation_Result :=
        Empty_Validation_Result (Expected.Table_Name);
   begin
      if not Table_Found then
         Res.Kind := Schema_Missing_Table;
         return Res;
      end if;

      for I in 1 .. Expected.Column_Count loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Observed (K).Found
              and then Observed (K).Actual_OID =
                         Expected.Columns (K).Expected_OID
              and then Observed (K).Actual_Nullable =
                         Expected.Columns (K).Nullable);
         if not Observed (I).Found then
            Res.Kind                  := Schema_Missing_Column;
            Res.Mismatch_Column_Index := I;
            Res.Mismatch_Column_Name  := Expected.Columns (I).Name;
            Res.Expected_OID          := Expected.Columns (I).Expected_OID;
            Res.Expected_Nullable     := Expected.Columns (I).Nullable;
            return Res;
         elsif Observed (I).Actual_OID /= Expected.Columns (I).Expected_OID
         then
            Res.Kind                  := Schema_Type_Mismatch;
            Res.Mismatch_Column_Index := I;
            Res.Mismatch_Column_Name  := Expected.Columns (I).Name;
            Res.Expected_OID          := Expected.Columns (I).Expected_OID;
            Res.Actual_OID            := Observed (I).Actual_OID;
            Res.Expected_Nullable     := Expected.Columns (I).Nullable;
            Res.Actual_Nullable       := Observed (I).Actual_Nullable;
            return Res;
         elsif Observed (I).Actual_Nullable /= Expected.Columns (I).Nullable
         then
            Res.Kind                  := Schema_Nullability_Mismatch;
            Res.Mismatch_Column_Index := I;
            Res.Mismatch_Column_Name  := Expected.Columns (I).Name;
            Res.Expected_OID          := Expected.Columns (I).Expected_OID;
            Res.Actual_OID            := Observed (I).Actual_OID;
            Res.Expected_Nullable     := Expected.Columns (I).Nullable;
            Res.Actual_Nullable       := Observed (I).Actual_Nullable;
            return Res;
         end if;
      end loop;

      Res.Kind := Schema_Valid;
      return Res;
   end Evaluate_Observed;

   procedure Encode_Validate_Table
     (Expected : Expected_Table;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Data_Status)
   is
      Params : Param_List;
   begin
      Last := 0;
      Clear (Params);
      Bind_Ident (Params, Expected.Schema_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Bind_Ident (Params, Expected.Table_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Encode_Extended_Query
        (SQL              => From_String (Catalog_Validate_SQL),
         Params           => Params,
         Output           => Output,
         Last             => Last,
         Status           => Status,
         Result_Format    => Format_Binary,
         Include_Describe => True);
   end Encode_Validate_Table;

   procedure Process_Catalog_Row
     (V    : in out Table_Validator;
      Row  : Row_View;
      Data : Octet_Array)
     with Pre  => Validator_Valid (V) and then Row_Spans_In_Bounds (Row, Data),
          Post => Validator_Valid (V) and then V.Finished = V.Finished'Old;

   procedure Process_Catalog_Row
     (V    : in out Table_Validator;
      Row  : Row_View;
      Data : Octet_Array)
   is
      Col_Name    : Bounded_Ident;
      Name_Null   : Boolean;
      Col_OID     : OID;
      OID_Null    : Boolean;
      Col_Null    : Boolean;
      Null_Null   : Boolean;
      D_Stat      : Data_Status;
   begin
      V.Table_Found := True;

      if Row.Column_Count /= 3 then
         V.Decode_Failed := True;
         return;
      end if;

      Read_Ident (Row, Data, 1, True, Col_Name, Name_Null, D_Stat);
      if D_Stat /= Data_OK then
         V.Decode_Failed := True;
         return;
      end if;

      if Name_Null then
         --  LEFT JOIN yielded NULL attname for a 0-column table.
         return;
      end if;

      Read_OID (Row, Data, 2, False, Col_OID, OID_Null, D_Stat);
      if D_Stat /= Data_OK or else OID_Null then
         V.Decode_Failed := True;
         return;
      end if;

      Read_Bool (Row, Data, 3, False, Col_Null, Null_Null, D_Stat);
      if D_Stat /= Data_OK or else Null_Null then
         V.Decode_Failed := True;
         return;
      end if;

      if V.Observed_Cols < Natural'Last then
         V.Observed_Cols := V.Observed_Cols + 1;
      end if;

      for I in 1 .. V.Expected.Column_Count loop
         if Ident_Equals (V.Expected.Columns (I).Name, Col_Name) then
            V.Observed (I) :=
              (Found           => True,
               Actual_OID      => Col_OID,
               Actual_Nullable => Col_Null);
            exit;
         end if;
      end loop;
   end Process_Catalog_Row;

   procedure Start_Validation
     (V        : out Table_Validator;
      Expected : Expected_Table)
   is
   begin
      V.Expected      := Expected;
      Begin_Exchange (V.Exchange, Expect_Describe => True);
      V.Finished      := False;
      V.Table_Found   := False;
      V.Observed_Cols := 0;
      V.Observed      :=
        [others =>
           (Found           => False,
            Actual_OID      => OID_Unspecified,
            Actual_Nullable => False)];
      V.Decode_Failed := False;
   end Start_Validation;

   procedure Feed_Validation_Frame
     (V        : in out Table_Validator;
      Data     : Octet_Array;
      Consumed : out Byte_Count;
      Status   : out Data_Status)
   is
      Event : Exchange_Event;
      Row   : Row_View;
   begin
      Step_Backend (V.Exchange, Data, Event, Row);
      Consumed := Event.Consumed;
      Status   := Event.Status;

      case Event.Kind is
         when Event_Need_More_Data =>
            Status := Data_Incomplete_Response;

         when Event_Protocol_Error | Event_Completed =>
            V.Finished := True;

         when Event_Row_Description =>
            if Event.Column_Overflow then
               V.Decode_Failed := True;
            end if;

         when Event_Data_Row =>
            if not V.Decode_Failed then
               Process_Catalog_Row (V, Row, Data);
            end if;

         when Event_Progress | Event_Command_Complete
            | Event_Error_Response =>
            if Event.Column_Overflow then
               V.Decode_Failed := True;
            end if;
      end case;
   end Feed_Validation_Frame;

   procedure Extract_Validation_Result
     (V      : Table_Validator;
      Result : out Schema_Validation_Result)
   is
   begin
      Result := Empty_Validation_Result (V.Expected.Table_Name);
      if not V.Exchange.Has_Ready then
         Result.Kind      := Schema_Protocol_Error;
         Result.Has_Ready := False;
         return;
      end if;

      if V.Exchange.Phase = Ex_Completed_With_Error then
         Result.Kind          := Schema_Backend_Error;
         Result.Has_Ready     := True;
         Result.Tx_Status     := V.Exchange.Tx_Status;
         Result.Backend_Error := V.Exchange.Backend_Error;
         return;
      end if;

      if V.Decode_Failed then
         Result.Kind                  := Schema_Decode_Error;
         Result.Has_Ready             := True;
         Result.Tx_Status             := V.Exchange.Tx_Status;
         Result.Observed_Column_Count := V.Observed_Cols;
         return;
      end if;

      Result                       :=
        Evaluate_Observed (V.Expected, V.Table_Found, V.Observed);
      Result.Has_Ready             := True;
      Result.Tx_Status             := V.Exchange.Tx_Status;
      Result.Observed_Column_Count := V.Observed_Cols;
   end Extract_Validation_Result;

   procedure Decode_Validate_Table_Response
     (Expected : Expected_Table;
      Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
   is
      V         : Table_Validator;
      Offset    : Byte_Count := 0;
      Step_Used : Byte_Count;
      Step_Stat : Data_Status;
   begin
      Result   := Empty_Validation_Result (Expected.Table_Name);
      Consumed := 0;
      Start_Validation (V, Expected);

      while Offset < Buffer'Length and then not V.Finished loop
         pragma Loop_Invariant (Validator_Valid (V));
         pragma Loop_Invariant (Offset < Buffer'Length);
         Feed_Validation_Frame
           (V, Buffer (Buffer'First + Offset .. Buffer'Last),
            Step_Used, Step_Stat);
         if Step_Used = 0 then
            if not V.Finished then
               Result.Kind := Schema_Protocol_Error;
               if Step_Stat /= Data_OK then
                  Result.Has_Ready := False;
               end if;
               return;
            end if;
            exit;
         end if;
         Offset := Offset + Step_Used;
      end loop;

      if not V.Finished then
         Result.Kind := Schema_Protocol_Error;
         return;
      end if;

      Consumed := Offset;
      Extract_Validation_Result (V, Result);
   end Decode_Validate_Table_Response;

   procedure Start_Batch
     (B      : out Schema_Batch_Validator;
      Schema : Expected_Schema)
   is
   begin
      B.Schema       := Schema;
      B.Current_Idx  := 1;
      B.Validated    := 0;
      B.All_Valid    := True;
      B.First_Result := Empty_Validation_Result (Schema.Tables (1).Table_Name);
      B.Completed    := False;
   end Start_Batch;

   procedure Encode_Current_Table
     (B      : Schema_Batch_Validator;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
   begin
      Encode_Validate_Table
        (B.Schema.Tables (B.Current_Idx), Output, Last, Status);
   end Encode_Current_Table;

   procedure Process_Current_Response
     (B        : in out Schema_Batch_Validator;
      Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
   is
   begin
      Decode_Validate_Table_Response
        (B.Schema.Tables (B.Current_Idx), Buffer, Result, Consumed);

      if B.All_Valid and then Result.Kind /= Schema_Valid then
         B.All_Valid    := False;
         B.First_Result := Result;
      elsif B.Validated = 0 and then Result.Kind = Schema_Valid then
         B.First_Result := Result;
      end if;

      if B.Validated < B.Schema.Table_Count then
         B.Validated := B.Validated + 1;
      end if;

      if Result.Kind /= Schema_Valid then
         B.Completed := True;
      elsif B.Current_Idx = B.Schema.Table_Count then
         B.Completed := True;
      else
         B.Current_Idx := B.Current_Idx + 1;
      end if;
   end Process_Current_Response;

end PG_Data.Schema;
