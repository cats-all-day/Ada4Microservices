--  Implementation of explicit compile-time typed join SQL builders,
--  zero-copy Row_View slicing, and pooler-safe generic join queries.

with PG_Data.Query;

package body PG_Data.Join
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   procedure Append_Join_Select_From
     (SQL    : in out Bounded_SQL;
      Spec   : Join_Spec;
      Status : out Data_Status)
     with Pre  => Is_Valid_Join_Spec (Spec),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 20
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Join_Order_Clause
     (SQL    : in out Bounded_SQL;
      Spec   : Join_Spec;
      Status : out Data_Status)
     with Pre  => Is_Valid_Join_Spec (Spec),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 10
             else
               Status = Data_Buffer_Overflow);

   procedure Slice_Row_View
     (Full_Row  : Row_View;
      Start_Col : Column_Index;
      Count     : Column_Count_Type;
      Sub_Row   : out Row_View;
      Status    : out Data_Status)
   is
   begin
      Sub_Row := Empty_Row_View;

      if Count = 0
        or else Start_Col > Full_Row.Column_Count
        or else Count > Full_Row.Column_Count - Start_Col + 1
      then
         Status := Data_Column_Out_Of_Range;
         return;
      end if;

      Sub_Row.Column_Count := Count;
      Sub_Row.Has_Meta     := Full_Row.Has_Meta;

      for I in 1 .. Count loop
         Sub_Row.Values (I) := Full_Row.Values (Start_Col + I - 1);
         if Full_Row.Has_Meta then
            Sub_Row.Meta (I) := Full_Row.Meta (Start_Col + I - 1);
         end if;
         pragma Loop_Invariant (Sub_Row.Column_Count = Count);
         pragma Loop_Invariant (Sub_Row.Has_Meta = Full_Row.Has_Meta);
         pragma Loop_Invariant
           (for all J in 1 .. I =>
              Sub_Row.Values (J) = Full_Row.Values (Start_Col + J - 1));
      end loop;

      Status := Data_OK;
   end Slice_Row_View;

   procedure Append_Join_Select_From
     (SQL    : in out Bounded_SQL;
      Spec   : Join_Spec;
      Status : out Data_Status)
   is
   begin
      Append_String (SQL, "SELECT ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Qualified_Columns
        (SQL, Spec.Left_Alias, Spec.Left_Table, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, ", ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Qualified_Columns
        (SQL, Spec.Right_Alias, Spec.Right_Table, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, " FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (SQL, Spec.Left_Table, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, " AS ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (SQL, Spec.Left_Alias, Status);
      if Status /= Data_OK then
         return;
      end if;

      if Spec.Kind = Inner_Join then
         Append_String (SQL, " INNER JOIN ", Status);
      else
         Append_String (SQL, " LEFT JOIN ", Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;

      Append_Table_Ref (SQL, Spec.Right_Table, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, " AS ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (SQL, Spec.Right_Alias, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, " ON ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Qualified_Column
        (SQL,
         Spec.Left_Alias,
         Spec.Left_Table.Columns (Spec.Left_Key_Col).Name,
         Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, " = ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Qualified_Column
        (SQL,
         Spec.Right_Alias,
         Spec.Right_Table.Columns (Spec.Right_Key_Col).Name,
         Status);
   end Append_Join_Select_From;

   procedure Append_Join_Order_Clause
     (SQL    : in out Bounded_SQL;
      Spec   : Join_Spec;
      Status : out Data_Status)
   is
   begin
      Append_String (SQL, " ORDER BY ", Status);
      if Status /= Data_OK then
         return;
      end if;
      if Spec.Order_By_Left then
         Append_Qualified_Column
           (SQL,
            Spec.Left_Alias,
            Spec.Left_Table.Columns (Spec.Order_Col).Name,
            Status);
      else
         Append_Qualified_Column
           (SQL,
            Spec.Right_Alias,
            Spec.Right_Table.Columns (Spec.Order_Col).Name,
            Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;
      if Spec.Direction = Sort_Asc then
         Append_String (SQL, " ASC", Status);
      else
         Append_String (SQL, " DESC", Status);
      end if;
   end Append_Join_Order_Clause;

   procedure Build_Join_All_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;
      Append_Join_Select_From (Buf, Spec, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Join_Order_Clause (Buf, Spec, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " LIMIT $1 OFFSET $2", Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Join_All_SQL;

   procedure Build_Join_By_Left_Id_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;
      Append_Join_Select_From (Buf, Spec, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Qualified_Column
        (Buf,
         Spec.Left_Alias,
         Spec.Left_Table.Columns (Spec.Left_Table.Id_Index).Name,
         Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = $1", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Join_Order_Clause (Buf, Spec, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " LIMIT $2 OFFSET $3", Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Join_By_Left_Id_SQL;

   procedure Build_Join_Single_By_Left_Id_SQL
     (Spec   : Join_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;
      Append_Join_Select_From (Buf, Spec, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Qualified_Column
        (Buf,
         Spec.Left_Alias,
         Spec.Left_Table.Columns (Spec.Left_Table.Id_Index).Name,
         Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = $1", Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Join_Single_By_Left_Id_SQL;

   package body Typed_Join is

      procedure Map_Joined_Row
        (Row    : Row_View;
         Data   : Octet_Array;
         Item   : out Joined_Row;
         Status : out Data_Status)
        with Pre => Row_Spans_In_Bounds (Row, Data);

      procedure Map_Joined_Row
        (Row    : Row_View;
         Data   : Octet_Array;
         Item   : out Joined_Row;
         Status : out Data_Status)
      is
         Left_Count  : constant Column_Count_Type :=
           Spec.Left_Table.Column_Count;
         Right_Count : constant Column_Count_Type :=
           Spec.Right_Table.Column_Count;
         Left_Row    : Row_View;
         Right_Row   : Row_View;
         Slice_St    : Data_Status;
      begin
         Item := Default_Joined_Row;

         if Left_Count = 0
           or else Right_Count = 0
           or else Left_Count > Max_Columns - Right_Count
           or else Row.Column_Count /= Left_Count + Right_Count
         then
            Status := Data_Column_Out_Of_Range;
            return;
         end if;

         Slice_Row_View (Row, 1, Left_Count, Left_Row, Slice_St);
         if Slice_St /= Data_OK then
            Status := Slice_St;
            return;
         end if;

         Slice_Row_View
           (Row, Left_Count + 1, Right_Count, Right_Row, Slice_St);
         if Slice_St /= Data_OK then
            Status := Slice_St;
            return;
         end if;

         Map_Left (Left_Row, Data, Item.Left, Status);
         if Status /= Data_OK then
            Item := Default_Joined_Row;
            return;
         end if;

         if All_Columns_Null (Right_Row) then
            if Spec.Kind = Left_Join then
               Item.Has_Right := False;
               Item.Right     := Default_Right;
               Status         := Data_OK;
            else
               Item   := Default_Joined_Row;
               Status := Data_Unexpected_Null;
            end if;
            return;
         end if;

         Map_Right (Right_Row, Data, Item.Right, Status);
         if Status /= Data_OK then
            Item := Default_Joined_Row;
            return;
         end if;

         Item.Has_Right := True;
         Status         := Data_OK;
      end Map_Joined_Row;

      package Page_Q is new PG_Data.Query.Bounded_Query
        (Row_Type    => Joined_Row,
         Default_Row => Default_Joined_Row,
         Max_Rows    => Max_Page_Size,
         Map_Row     => Map_Joined_Row);

      package Single_Q is new PG_Data.Query.Single_Query
        (Row_Type    => Joined_Row,
         Default_Row => Default_Joined_Row,
         Map_Row     => Map_Joined_Row);

      procedure Decode_Page_Internal
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
        with Pre  => Is_Valid_Page_Request (Req, Max_Page_Size),
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
               and then Consumed <= Buffer'Length
               and then (if Result.Outcome = Outcome_Empty then
                           Result.Item_Count = 0)
               and then (if Result.Outcome = Outcome_OK then
                           Result.Item_Count >= 1);

      procedure Decode_Page_Internal
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
      is
         Q_Res : Page_Q.Query_Result;
      begin
         Page_Q.Decode_Response
           (Buffer          => Buffer,
            Result          => Q_Res,
            Consumed        => Consumed,
            Expect_Describe => True,
            Overflow_Policy => PG_Data.Query.Track_Has_More);

         Result :=
           (Outcome       => Q_Res.Outcome,
            Status        => Q_Res.Status,
            Has_Ready     => Q_Res.Has_Ready,
            Tx_Status     => Q_Res.Tx_Status,
            Page_Number   => Req.Page_Number,
            Page_Size     => Req.Page_Size,
            Item_Count    => 0,
            Items         => [others => Default_Joined_Row],
            Has_Next      => False,
            Has_Previous  => Req.Page_Number > 1,
            Backend_Error => Q_Res.Backend_Error);

         if Q_Res.Outcome = Outcome_OK then
            if Q_Res.Count > Req.Page_Size then
               Result.Item_Count := Req.Page_Size;
               Result.Has_Next   := True;
            else
               Result.Item_Count := Q_Res.Count;
               Result.Has_Next   := Q_Res.Has_More_Rows;
            end if;

            for I in 1 .. Result.Item_Count loop
               Result.Items (I) := Q_Res.Rows (I);
            end loop;
         end if;
      end Decode_Page_Internal;

      procedure Encode_Find_All
        (Req    : Page_Request;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
      is
         SQL        : Bounded_SQL;
         Params     : Param_List;
         Limit_Val  : Int64;
         Offset_Val : Int64;
      begin
         Last := 0;
         Build_Join_All_SQL (Spec, SQL, Status);
         if Status /= Data_OK then
            return;
         end if;

         Clear (Params);
         Limit_Val  := Int64 (Req.Page_Size) + 1;
         Offset_Val := Int64 (Req.Page_Number - 1) * Int64 (Req.Page_Size);

         Bind_Int64 (Params, Limit_Val, Status);
         if Status /= Data_OK then
            return;
         end if;
         Bind_Int64 (Params, Offset_Val, Status);
         if Status /= Data_OK then
            return;
         end if;

         PG_Data.Query.Encode_Query
           (SQL    => SQL.Data (1 .. SQL.Length),
            Params => Params,
            Output => Output,
            Last   => Last,
            Status => Status);
      end Encode_Find_All;

      procedure Decode_Find_All_Response
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
      is
      begin
         Decode_Page_Internal (Req, Buffer, Result, Consumed);
      end Decode_Find_All_Response;

      procedure Encode_Find_By_Left_Id
        (Id     : Left_Id_Type;
         Req    : Page_Request;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
      is
         SQL        : Bounded_SQL;
         Params     : Param_List;
         Limit_Val  : Int64;
         Offset_Val : Int64;
      begin
         Last := 0;
         Build_Join_By_Left_Id_SQL (Spec, SQL, Status);
         if Status /= Data_OK then
            return;
         end if;

         Clear (Params);
         Bind_Left_Id (Id, Params, Status);
         if Status /= Data_OK then
            return;
         end if;

         Limit_Val  := Int64 (Req.Page_Size) + 1;
         Offset_Val := Int64 (Req.Page_Number - 1) * Int64 (Req.Page_Size);

         Bind_Int64 (Params, Limit_Val, Status);
         if Status /= Data_OK then
            return;
         end if;
         Bind_Int64 (Params, Offset_Val, Status);
         if Status /= Data_OK then
            return;
         end if;

         PG_Data.Query.Encode_Query
           (SQL    => SQL.Data (1 .. SQL.Length),
            Params => Params,
            Output => Output,
            Last   => Last,
            Status => Status);
      end Encode_Find_By_Left_Id;

      procedure Decode_Find_By_Left_Id_Response
        (Req      : Page_Request;
         Buffer   : Octet_Array;
         Result   : out Join_Page_Result;
         Consumed : out Byte_Count)
      is
      begin
         Decode_Page_Internal (Req, Buffer, Result, Consumed);
      end Decode_Find_By_Left_Id_Response;

      procedure Encode_Find_Single_By_Left_Id
        (Id     : Left_Id_Type;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
      is
         SQL    : Bounded_SQL;
         Params : Param_List;
      begin
         Last := 0;
         Build_Join_Single_By_Left_Id_SQL (Spec, SQL, Status);
         if Status /= Data_OK then
            return;
         end if;

         Clear (Params);
         Bind_Left_Id (Id, Params, Status);
         if Status /= Data_OK then
            return;
         end if;

         PG_Data.Query.Encode_Query
           (SQL    => SQL.Data (1 .. SQL.Length),
            Params => Params,
            Output => Output,
            Last   => Last,
            Status => Status);
      end Encode_Find_Single_By_Left_Id;

      procedure Decode_Find_Single_By_Left_Id_Response
        (Buffer   : Octet_Array;
         Result   : out Join_Single_Result;
         Consumed : out Byte_Count)
      is
         S_Res : Single_Q.Single_Result;
      begin
         Single_Q.Decode_Response
           (Buffer          => Buffer,
            Result          => S_Res,
            Consumed        => Consumed,
            Expect_Describe => True);

         Result :=
           (Outcome       => S_Res.Outcome,
            Status        => S_Res.Status,
            Has_Ready     => S_Res.Has_Ready,
            Tx_Status     => S_Res.Tx_Status,
            Item          => S_Res.Item,
            Backend_Error => S_Res.Backend_Error);
      end Decode_Find_Single_By_Left_Id_Response;

   end Typed_Join;

end PG_Data.Join;
