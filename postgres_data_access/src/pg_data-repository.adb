--  Implementation of PG_Data.Repository generic CrudRepository operations.

with PG_Data.Protocol; use PG_Data.Protocol;
with PG_Data.Query;    use PG_Data.Query;

package body PG_Data.Repository
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   package Entity_Query is new Single_Query
     (Row_Type    => Entity_Type,
      Default_Row => Default_Entity,
      Map_Row     => Map_Entity);

   package Page_Query is new Bounded_Query
     (Row_Type    => Entity_Type,
      Default_Row => Default_Entity,
      Max_Rows    => Max_Page_Size,
      Map_Row     => Map_Entity);

   function To_Entity_Result
     (R : Entity_Query.Single_Result) return Entity_Result;

   function To_Entity_Result
     (R : Entity_Query.Single_Result) return Entity_Result
   is
   begin
      return
        (Outcome       => R.Outcome,
         Status        => R.Status,
         Has_Ready     => R.Has_Ready,
         Tx_Status     => R.Tx_Status,
         Entity        => R.Item,
         Backend_Error => R.Backend_Error);
   end To_Entity_Result;

   procedure Encode_Validate_Schema
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
   begin
      Encode_Validate_Table
        (To_Expected_Table (Metadata), Output, Last, Status);
   end Encode_Validate_Schema;

   procedure Decode_Validate_Schema_Response
     (Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
   is
   begin
      Decode_Validate_Table_Response
        (To_Expected_Table (Metadata), Buffer, Result, Consumed);
   end Decode_Validate_Schema_Response;

   procedure Encode_Insert
     (Entity : Entity_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_Insert_SQL (Metadata, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      Bind_Insert_Params (Entity, Params, Status);
      if Status /= Data_OK then
         return;
      end if;
      if not Is_Valid_Params (Params) then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Insert;

   procedure Decode_Insert_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
   is
      Raw : Entity_Query.Single_Result;
   begin
      Entity_Query.Decode_Response
        (Buffer, Raw, Consumed, Expect_Describe => True);
      Result := To_Entity_Result (Raw);
   end Decode_Insert_Response;

   procedure Encode_Find_By_Id
     (Id     : Id_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_Find_By_Id_SQL (Metadata, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      Bind_Id (Id, Params, Status);
      if Status /= Data_OK then
         return;
      end if;
      if not Is_Valid_Params (Params) then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Find_By_Id;

   procedure Decode_Find_By_Id_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
   is
      Raw : Entity_Query.Single_Result;
   begin
      Entity_Query.Decode_Response
        (Buffer, Raw, Consumed, Expect_Describe => True);
      Result := To_Entity_Result (Raw);
   end Decode_Find_By_Id_Response;

   procedure Encode_Update
     (Id     : Id_Type;
      Entity : Entity_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_Update_SQL (Metadata, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      Bind_Id (Id, Params, Status);
      if Status /= Data_OK then
         return;
      end if;
      if not Is_Valid_Params (Params) then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Bind_Update_Params (Entity, Params, Status);
      if Status /= Data_OK then
         return;
      end if;
      if not Is_Valid_Params (Params) then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Update;

   procedure Decode_Update_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
   is
      Raw : Entity_Query.Single_Result;
   begin
      Entity_Query.Decode_Response
        (Buffer, Raw, Consumed, Expect_Describe => True);
      Result := To_Entity_Result (Raw);
   end Decode_Update_Response;

   procedure Encode_Delete
     (Id     : Id_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_Delete_SQL (Metadata, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      Bind_Id (Id, Params, Status);
      if Status /= Data_OK then
         return;
      end if;
      if not Is_Valid_Params (Params) then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Encode_Command
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Delete;

   procedure Decode_Delete_Response
     (Buffer   : Octet_Array;
      Result   : out Delete_Result;
      Consumed : out Byte_Count)
   is
      Cmd : Command_Result;
   begin
      Decode_Command (Buffer, Cmd, Consumed);
      Result :=
        (Outcome       => Cmd.Outcome,
         Status        => Cmd.Status,
         Has_Ready     => Cmd.Has_Ready,
         Tx_Status     => Cmd.Tx_Status,
         Deleted_Count => Cmd.Affected_Rows,
         Backend_Error => Cmd.Backend_Error);
      if Cmd.Outcome = Outcome_OK and then Cmd.Affected_Rows = 0 then
         Result.Outcome := Outcome_Not_Found;
      end if;
   end Decode_Delete_Response;

   procedure Encode_Find_All
     (Req    : Page_Request;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL        : Bounded_SQL;
      Params     : Param_List;
      Limit_Val  : constant Int64 := Int64 (Req.Page_Size) + 1;
      Offset_Val : constant Int64 :=
        (Int64 (Req.Page_Number) - 1) * Int64 (Req.Page_Size);
   begin
      Last := 0;
      Build_Find_All_SQL (Metadata, Req.Direction, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      Bind_Int64 (Params, Limit_Val, Status);
      if Status /= Data_OK then
         return;
      end if;

      Bind_Int64 (Params, Offset_Val, Status);
      if Status /= Data_OK then
         return;
      end if;

      Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Find_All;

   procedure Decode_Find_All_Response
     (Req      : Page_Request;
      Buffer   : Octet_Array;
      Result   : out Page_Result;
      Consumed : out Byte_Count)
   is
      Raw : Page_Query.Query_Result;
   begin
      Result :=
        (Outcome       => Outcome_Protocol_Error,
         Status        => Data_Incomplete_Response,
         Has_Ready     => False,
         Tx_Status     => Tx_Idle,
         Page_Number   => Req.Page_Number,
         Page_Size     => Req.Page_Size,
         Item_Count    => 0,
         Items         => [others => Default_Entity],
         Has_Next      => False,
         Has_Previous  => Req.Page_Number > 1,
         Backend_Error => Empty_Backend_Error);

      Page_Query.Decode_Response
        (Buffer, Raw, Consumed,
         Expect_Describe => True,
         Overflow_Policy => Track_Has_More);

      Result.Outcome       := Raw.Outcome;
      Result.Status        := Raw.Status;
      Result.Has_Ready     := Raw.Has_Ready;
      Result.Tx_Status     := Raw.Tx_Status;
      Result.Backend_Error := Raw.Backend_Error;

      if Raw.Outcome = Outcome_OK then
         if Raw.Count > Req.Page_Size then
            Result.Item_Count := Req.Page_Size;
            Result.Has_Next   := True;
         else
            Result.Item_Count := Raw.Count;
            Result.Has_Next   := Raw.Has_More_Rows;
         end if;
         for I in 1 .. Result.Item_Count loop
            Result.Items (I) := Raw.Rows (I);
         end loop;
      elsif Raw.Outcome = Outcome_Empty then
         Result.Item_Count := 0;
         Result.Has_Next   := False;
      end if;
   end Decode_Find_All_Response;

end PG_Data.Repository;
