--  Implementation of SPARK_Mode => On verification wrapper for PG_Data.Query
--  and PG_Data.Repository generic instantiations.

with PG_Data.Schema; use PG_Data.Schema;

package body Spark_Repo_Verify
  with SPARK_Mode => On
is

   procedure Bind_User_Id
     (Id     : Int64;
      Params : in out Param_List;
      Status : out Data_Status)
   is
   begin
      Bind_Int64 (Params, Id, Status);
   end Bind_User_Id;

   procedure Bind_User_All
     (Entity : User_Entity;
      Params : in out Param_List;
      Status : out Data_Status)
   is
   begin
      Bind_Int64 (Params, Entity.Id, Status);
      if Status /= Data_OK then
         return;
      end if;
      if Entity.Name_Len > 32 then
         Status := Data_Buffer_Overflow;
         return;
      end if;
      Bind_String (Params, Entity.Name (1 .. Entity.Name_Len), Status);
      if Status /= Data_OK then
         return;
      end if;
      Bind_Bool (Params, Entity.Active, Status);
   end Bind_User_All;

   procedure Bind_User_Non_Id
     (Entity : User_Entity;
      Params : in out Param_List;
      Status : out Data_Status)
   is
   begin
      if Entity.Name_Len > 32 then
         Status := Data_Buffer_Overflow;
         return;
      end if;
      Bind_String (Params, Entity.Name (1 .. Entity.Name_Len), Status);
      if Status /= Data_OK then
         return;
      end if;
      Bind_Bool (Params, Entity.Active, Status);
   end Bind_User_Non_Id;

   procedure Map_User
     (Row    : Row_View;
      Data   : Octet_Array;
      Entity : out User_Entity;
      Status : out Data_Status)
   is
      Is_Null : Boolean;
   begin
      Entity := Default_User;
      Read_Int64 (Row, Data, 1, True, Entity.Id, Is_Null, Status);
      if Status /= Data_OK then
         return;
      elsif Is_Null then
         Status := Data_Unexpected_Null;
         return;
      end if;

      Read_Text
        (Row, Data, 2, True, Entity.Name, Entity.Name_Len, Is_Null, Status);
      if Status /= Data_OK then
         return;
      elsif Is_Null then
         Status := Data_Unexpected_Null;
         return;
      end if;

      Read_Bool (Row, Data, 3, True, Entity.Active, Is_Null, Status);
      if Status = Data_OK and then Is_Null then
         Status := Data_Unexpected_Null;
      end if;
   end Map_User;

   procedure Exercise_Verified_Repo
     (Resp_Buf : Octet_Array;
      Out_Buf  : in out Octet_Array;
      Ok       : out Boolean)
   is
      Last     : Byte_Count;
      Status   : Data_Status;
      Consumed : Byte_Count;
      U        : User_Entity := Default_User;
      Req      : constant Page_Request :=
        (Page_Number => 1, Page_Size => 2, Direction => Sort_Asc);
      B_Res    : User_Bounded_Query.Query_Result;
      S_Res    : User_Single_Query.Single_Result;
      E_Res    : Explicit_User_Repo.Entity_Result;
      A_Res    : Auto_User_Repo.Entity_Result;
      D_Res    : Explicit_User_Repo.Delete_Result;
      P_Res    : Explicit_User_Repo.Page_Result;
      Sch_Res  : Schema_Validation_Result;
      Acc      : Boolean := True;
   begin
      U.Id           := 1;
      U.Name (1 .. 3) := "ada";
      U.Name_Len     := 3;
      U.Active       := True;

      pragma Assert (Is_Valid_Entity_Metadata (Explicit_User_Meta));
      pragma Assert (Is_Valid_Entity_Metadata (Auto_User_Meta));

      Explicit_User_Repo.Encode_Validate_Schema (Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Validate_Schema_Response
        (Resp_Buf, Sch_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      Explicit_User_Repo.Encode_Insert (U, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Insert_Response (Resp_Buf, E_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length
             and then (E_Res.Outcome /= Outcome_Protocol_Error) =
                        E_Res.Has_Ready;

      Explicit_User_Repo.Encode_Find_By_Id (1, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Find_By_Id_Response
        (Resp_Buf, E_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length
             and then (E_Res.Outcome /= Outcome_Protocol_Error) =
                        E_Res.Has_Ready;

      Explicit_User_Repo.Encode_Update (1, U, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Update_Response (Resp_Buf, E_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      Explicit_User_Repo.Encode_Delete (1, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Delete_Response (Resp_Buf, D_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      Explicit_User_Repo.Encode_Find_All (Req, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Explicit_User_Repo.Decode_Find_All_Response
        (Req, Resp_Buf, P_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      Auto_User_Repo.Encode_Insert (U, Out_Buf, Last, Status);
      Acc := Acc and then (Status = Data_OK) = (Last > 0);
      Auto_User_Repo.Decode_Insert_Response (Resp_Buf, A_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      User_Bounded_Query.Decode_Response
        (Resp_Buf, B_Res, Consumed,
         Overflow_Policy => PG_Data.Query.Reject_Overflow);
      Acc := Acc and then Consumed <= Resp_Buf'Length;
      User_Single_Query.Decode_Response (Resp_Buf, S_Res, Consumed);
      Acc := Acc and then Consumed <= Resp_Buf'Length;

      Ok := Acc and then
            (E_Res.Has_Ready or else A_Res.Has_Ready
             or else D_Res.Has_Ready or else P_Res.Has_Ready
             or else Sch_Res.Has_Ready or else B_Res.Has_Ready
             or else S_Res.Has_Ready);
   end Exercise_Verified_Repo;

end Spark_Repo_Verify;
