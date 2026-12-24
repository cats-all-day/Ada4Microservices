--  Implementation of SPARK_Mode => On verification harness for PG_Data.JSONB,
--  PG_Data.Join, and PG_Data.Postgres generic instantiations.

with PG_Data.Values; use PG_Data.Values;

package body Spark_ORM_Verify
  with SPARK_Mode => On
is

   procedure Decode_Job_Meta
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Job_Meta;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      Tracker   : JSON_Binder.Types.Object_Tracker;
      Has_Field : Boolean;
      Key_Span  : JSON_Parser.Types.Byte_Span;
      Prio      : Int64 := 0;
      Ret       : Boolean := False;
   begin
      Value := Default_Job_Meta;
      JSON_Binder.Types.Init_Tracker
        (Tracker     => Tracker,
         Field_Count => 2,
         Required    => [1 => True, 2 => True, others => False]);

      JSON_Binder.Decoder.Begin_Object (Input, State, Status);
      if not JSON_Binder.Types.Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant
           (JSON_Binder.Decoder.Decoder_Valid (State, Input));
         pragma Loop_Invariant (Tracker.Field_Count = 2);

         JSON_Binder.Decoder.Next_Object_Field
           (Input, State, Has_Field, Key_Span, Status);
         if not JSON_Binder.Types.Is_OK (Status) then
            return;
         end if;
         exit when not Has_Field;

         if JSON_Binder.Decoder.Key_Equals (Input, Key_Span, "priority") then
            JSON_Binder.Decoder.Mark_Field_Seen
              (Tracker, 1, Input, State, Key_Span, Status);
            if not JSON_Binder.Types.Is_OK (Status) then
               return;
            end if;
            JSON_Binder.Decoder.Decode_Int64 (Input, State, Prio, Status);
            if not JSON_Binder.Types.Is_OK (Status) then
               return;
            end if;
         elsif JSON_Binder.Decoder.Key_Equals (Input, Key_Span, "retry") then
            JSON_Binder.Decoder.Mark_Field_Seen
              (Tracker, 2, Input, State, Key_Span, Status);
            if not JSON_Binder.Types.Is_OK (Status) then
               return;
            end if;
            JSON_Binder.Decoder.Decode_Bool (Input, State, Ret, Status);
            if not JSON_Binder.Types.Is_OK (Status) then
               return;
            end if;
         else
            JSON_Binder.Decoder.Handle_Unknown_Field
              (Input, State, Key_Span, Status);
            if not JSON_Binder.Types.Is_OK (Status) then
               return;
            end if;
         end if;
      end loop;

      JSON_Binder.Decoder.Validate_Required_Fields
        (Tracker, Input, State, Status);
      if not JSON_Binder.Types.Is_OK (Status) then
         return;
      end if;

      Value := (Priority => Prio, Retry => Ret);
   end Decode_Job_Meta;

   procedure Encode_Job_Meta
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Job_Meta;
      Status : out JSON_Binder.Types.Bind_Status)
   is
   begin
      JSON_Binder.Writer.Begin_Object (State, Output, Status);
      if not JSON_Binder.Types.Is_OK (Status) then
         return;
      end if;
      JSON_Binder.Writer.Write_Int64_Field
        (State, Output, "priority", Value.Priority, Status);
      if not JSON_Binder.Types.Is_OK (Status) then
         return;
      end if;
      JSON_Binder.Writer.Write_Bool_Field
        (State, Output, "retry", Value.Retry, Status);
      if not JSON_Binder.Types.Is_OK (Status) then
         return;
      end if;
      JSON_Binder.Writer.End_Object (State, Output, Status);
   end Encode_Job_Meta;

   procedure Map_Order
     (Row    : Row_View;
      Data   : Octet_Array;
      Entity : out Order_Entity;
      Status : out Data_Status)
   is
      Is_Null : Boolean;
   begin
      Entity := Default_Order;
      Read_Int64 (Row, Data, 1, False, Entity.Order_Id, Is_Null, Status);
      if Status /= Data_OK or else Is_Null then
         return;
      end if;
      Read_Int64 (Row, Data, 2, False, Entity.User_Id, Is_Null, Status);
      if Status /= Data_OK or else Is_Null then
         return;
      end if;
      Read_Int64 (Row, Data, 3, False, Entity.Amount, Is_Null, Status);
      if Status /= Data_OK or else Is_Null then
         return;
      end if;
      Read_Timestamp (Row, Data, 4, False, Entity.Created_At, Is_Null, Status);
      if Status /= Data_OK or else Is_Null then
         Entity := Default_Order;
      end if;
   end Map_Order;

   procedure Exercise_Verified_ORM
     (Resp_Buf : Octet_Array;
      Out_Buf  : in out Octet_Array;
      Ok       : out Boolean)
   is
      Params   : Param_List;
      Last     : Byte_Count;
      Consumed : Byte_Count;
      Status   : Data_Status;
      Req      : constant Page_Request :=
        (Page_Number => 1, Page_Size => 4, Direction => Sort_Asc);
      JP_Res   : User_Orders_Inner_Join.Join_Page_Result;
      LP_Res   : User_Orders_Left_Join.Join_Page_Result;
      JS_Res   : User_Orders_Left_Join.Join_Single_Result;
      U_Res    : User_Upsert_Update.Upsert_Result;
      UI_Res   : User_Upsert_Ignore.Upsert_Result;
      C_Res    : Order_Claim_Batch.Claim_Batch_Result;
      T_Res    : PG_Data.Postgres.Cleanup_Result;
      M_Out    : Job_Meta;
      Is_Null  : Boolean;
      Row      : constant Row_View := Empty_Row_View;
      Lock_Spec : constant PG_Data.Postgres.Lock_Query_Spec :=
        (Entity          => Order_Meta,
         Has_Filter      => True,
         Filter_Col      => 2,
         Has_Time_Filter => True,
         Time_Col        => 4,
         Order_Col       => 1,
         Direction       => Sort_Asc,
         Strength        => PG_Data.Postgres.Lock_For_Update,
         Wait_Policy     => PG_Data.Postgres.Skip_Locked);
      CTE_Spec : constant PG_Data.Postgres.Claim_CTE_Spec :=
        (Base      => Lock_Spec,
         State_Col => 3);
   begin
      Ok := True;

      --  1. Exercise Typed_JSONB
      Clear (Params);
      Job_Meta_JSONB.Bind_Param
        (Params, (Priority => 5, Retry => True), Status);
      Ok := Ok and then Status = Data_OK and then Params.Count = 1;

      Job_Meta_JSONB.Read_Column
        (Row, Resp_Buf, 1, True, M_Out, Is_Null, Status);
      Ok := Ok and then (Status /= Data_OK or else Is_Null)
               and then M_Out.Priority = 0;

      --  2. Exercise Typed_Join (Inner + Left)
      User_Orders_Inner_Join.Encode_Find_All (Req, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      User_Orders_Inner_Join.Decode_Find_All_Response
        (Req, Resp_Buf, JP_Res, Consumed);
      Ok := Ok
            and then (JP_Res.Outcome /= Outcome_Protocol_Error)
                       = JP_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      User_Orders_Left_Join.Encode_Find_By_Left_Id
        (42, Req, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      User_Orders_Left_Join.Decode_Find_By_Left_Id_Response
        (Req, Resp_Buf, LP_Res, Consumed);
      Ok := Ok
            and then (LP_Res.Outcome /= Outcome_Protocol_Error)
                       = LP_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      User_Orders_Left_Join.Encode_Find_Single_By_Left_Id
        (42, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      User_Orders_Left_Join.Decode_Find_Single_By_Left_Id_Response
        (Resp_Buf, JS_Res, Consumed);
      Ok := Ok
            and then (JS_Res.Outcome /= Outcome_Protocol_Error)
                       = JS_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      --  3. Exercise Typed_Upsert (Update + Ignore)
      User_Upsert_Update.Encode_Upsert (Default_User, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      User_Upsert_Update.Decode_Upsert_Response (Resp_Buf, U_Res, Consumed);
      Ok := Ok
            and then (U_Res.Outcome /= Outcome_Protocol_Error)
                       = U_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      User_Upsert_Ignore.Encode_Upsert (Default_User, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      User_Upsert_Ignore.Decode_Upsert_Response (Resp_Buf, UI_Res, Consumed);
      Ok := Ok
            and then (UI_Res.Outcome /= Outcome_Protocol_Error)
                       = UI_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      --  4. Exercise FOR UPDATE SKIP LOCKED & Claim CTE
      Clear (Params);
      Bind_Int64 (Params, 7, Status);
      Ok := Ok and then Status = Data_OK;
      PG_Data.Postgres.Encode_Locking_Select
        (Lock_Spec, Params, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      PG_Data.Postgres.Encode_Claim_CTE
        (CTE_Spec, Params, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 41);
      Order_Claim_Batch.Decode_Batch_Response (Resp_Buf, C_Res, Consumed);
      Ok := Ok
            and then (C_Res.Outcome /= Outcome_Protocol_Error)
                       = C_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;

      --  5. Exercise TTL Cleanup (Unscoped + Scoped)
      PG_Data.Postgres.Encode_TTL_Cleanup
        (Session_TTL_Spec, 1_000_000, 100, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 34);
      PG_Data.Postgres.Encode_Scoped_TTL_Cleanup
        (Scoped_TTL_Spec, 1_000_000, "otp", 100, Out_Buf, Last, Status);
      Ok := Ok and then (Status = Data_OK) = (Last >= 34);
      PG_Data.Postgres.Decode_TTL_Cleanup_Response (Resp_Buf, T_Res, Consumed);
      Ok := Ok
            and then (T_Res.Outcome /= Outcome_Protocol_Error)
                       = T_Res.Has_Ready
            and then Consumed <= Resp_Buf'Length;
   end Exercise_Verified_ORM;

end Spark_ORM_Verify;
