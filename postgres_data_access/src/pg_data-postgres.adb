--  Implementation of PostgreSQL-native helpers: ON CONFLICT upserts,
--  FOR UPDATE SKIP LOCKED row locking & CTE claims, and TTL cleanup queries.

with PG_Data.Protocol; use PG_Data.Protocol;
with PG_Data.Query;

package body PG_Data.Postgres
  with SPARK_Mode => On
is

   procedure Append_Lock_Clause
     (SQL         : in out Bounded_SQL;
      Strength    : Lock_Strength;
      Wait_Policy : Lock_Wait_Policy;
      Status      : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          SQL.Length >= SQL.Length'Old + 10
        else
          Status = Data_Buffer_Overflow);

   procedure Append_Lock_Where_Order_Limit
     (SQL        : in out Bounded_SQL;
      Spec       : Lock_Query_Spec;
      Next_Param : out Positive;
      Status     : out Data_Status)
     with Pre  => Is_Valid_Lock_Query_Spec (Spec),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 20
               and then Next_Param <= 4
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Lock_Clause
     (SQL         : in out Bounded_SQL;
      Strength    : Lock_Strength;
      Wait_Policy : Lock_Wait_Policy;
      Status      : out Data_Status)
   is
   begin
      case Strength is
         when Lock_For_Update =>
            Append_String (SQL, " FOR UPDATE", Status);
         when Lock_For_No_Key_Update =>
            Append_String (SQL, " FOR NO KEY UPDATE", Status);
         when Lock_For_Share =>
            Append_String (SQL, " FOR SHARE", Status);
         when Lock_For_Key_Share =>
            Append_String (SQL, " FOR KEY SHARE", Status);
      end case;
      if Status /= Data_OK then
         return;
      end if;

      case Wait_Policy is
         when Wait_Default =>
            null;
         when No_Wait =>
            Append_String (SQL, " NOWAIT", Status);
         when Skip_Locked =>
            Append_String (SQL, " SKIP LOCKED", Status);
      end case;
   end Append_Lock_Clause;

   procedure Append_Lock_Where_Order_Limit
     (SQL        : in out Bounded_SQL;
      Spec       : Lock_Query_Spec;
      Next_Param : out Positive;
      Status     : out Data_Status)
   is
      P : Positive := 1;
   begin
      Next_Param := 1;

      if Spec.Has_Filter or else Spec.Has_Time_Filter then
         Append_String (SQL, " WHERE ", Status);
         if Status /= Data_OK then
            return;
         end if;

         if Spec.Has_Filter then
            Append_Quoted_Ident
              (SQL, Spec.Entity.Columns (Spec.Filter_Col).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (SQL, " = ", Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_Placeholder (SQL, P, Status);
            if Status /= Data_OK then
               return;
            end if;
            P := P + 1;
         end if;

         if Spec.Has_Time_Filter then
            if Spec.Has_Filter then
               Append_String (SQL, " AND ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            Append_Quoted_Ident
              (SQL, Spec.Entity.Columns (Spec.Time_Col).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (SQL, " <= ", Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_Placeholder (SQL, P, Status);
            if Status /= Data_OK then
               return;
            end if;
            P := P + 1;
         end if;
      end if;

      Append_String (SQL, " ORDER BY ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident
        (SQL, Spec.Entity.Columns (Spec.Order_Col).Name, Status);
      if Status /= Data_OK then
         return;
      end if;

      if Spec.Direction = Sort_Asc then
         Append_String (SQL, " ASC LIMIT ", Status);
      else
         Append_String (SQL, " DESC LIMIT ", Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;

      Append_Placeholder (SQL, P, Status);
      if Status /= Data_OK then
         return;
      end if;
      P := P + 1;

      Append_Lock_Clause (SQL, Spec.Strength, Spec.Wait_Policy, Status);
      if Status /= Data_OK then
         return;
      end if;

      Next_Param := P;
      Status     := Data_OK;
   end Append_Lock_Where_Order_Limit;

   ---------------------------------------------------------------------------
   --  1. ON CONFLICT Upserts
   ---------------------------------------------------------------------------

   procedure Build_Upsert_SQL
     (Spec   : Upsert_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf       : Bounded_SQL := Empty_SQL;
      Param_Ord : Natural     := 0;
      First_Col : Boolean     := True;
   begin
      SQL := Empty_SQL;

      Append_String (Buf, "INSERT INTO ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Spec.Entity, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " (", Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 1 .. Spec.Entity.Column_Count loop
         pragma Loop_Invariant (Buf.Length >= 1);
         if not (Spec.Entity.Auto_Generated_Id
                 and then I = Spec.Entity.Id_Index)
         then
            if not First_Col then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            First_Col := False;
            Append_Quoted_Ident (Buf, Spec.Entity.Columns (I).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;
      end loop;

      Append_String (Buf, ") VALUES (", Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 1 .. Spec.Entity.Column_Count loop
         pragma Loop_Invariant (Param_Ord < I);
         pragma Loop_Invariant (Buf.Length >= 1);
         if not (Spec.Entity.Auto_Generated_Id
                 and then I = Spec.Entity.Id_Index)
         then
            if Param_Ord > 0 then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            Param_Ord := Param_Ord + 1;
            Append_Placeholder (Buf, Param_Ord, Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;
      end loop;

      Append_String (Buf, ") ON CONFLICT ", Status);
      if Status /= Data_OK then
         return;
      end if;

      if Spec.Target_Kind = Target_Columns then
         Append_String (Buf, "(", Status);
         if Status /= Data_OK then
            return;
         end if;
         for I in 1 .. Spec.Target_Col_Count loop
            pragma Loop_Invariant (Buf.Length >= 1);
            if I > 1 then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            Append_Quoted_Ident
              (Buf, Spec.Entity.Columns (Spec.Target_Cols (I)).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
         end loop;
         Append_String (Buf, ") ", Status);
         if Status /= Data_OK then
            return;
         end if;
      else
         Append_String (Buf, "ON CONSTRAINT ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Quoted_Ident (Buf, Spec.Constraint_Name, Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_String (Buf, " ", Status);
         if Status /= Data_OK then
            return;
         end if;
      end if;

      if Spec.Action = Do_Nothing then
         Append_String (Buf, "DO NOTHING", Status);
         if Status /= Data_OK then
            return;
         end if;
      else
         Append_String (Buf, "DO UPDATE SET ", Status);
         if Status /= Data_OK then
            return;
         end if;
         for I in 1 .. Spec.Update_Col_Count loop
            pragma Loop_Invariant (Buf.Length >= 1);
            if I > 1 then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            Append_Quoted_Ident
              (Buf, Spec.Entity.Columns (Spec.Update_Cols (I)).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (Buf, " = EXCLUDED.", Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_Quoted_Ident
              (Buf, Spec.Entity.Columns (Spec.Update_Cols (I)).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
         end loop;
      end if;

      if Spec.Returning_All then
         Append_String (Buf, " RETURNING ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_All_Columns (Buf, Spec.Entity, Status);
         if Status /= Data_OK then
            return;
         end if;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Upsert_SQL;

   procedure Encode_Upsert_Command
     (Spec   : Upsert_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL : Bounded_SQL;
   begin
      Last := 0;
      Build_Upsert_SQL (Spec, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Command
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Upsert_Command;

   package body Typed_Upsert is

      package Upsert_Q is new PG_Data.Query.Single_Query
        (Row_Type    => Entity_Type,
         Default_Row => Default_Entity,
         Map_Row     => Map_Entity);

      procedure Encode_Upsert
        (Entity : Entity_Type;
         Output : in out Octet_Array;
         Last   : out Byte_Count;
         Status : out Data_Status)
      is
         SQL    : Bounded_SQL;
         Params : Param_List;
      begin
         Last := 0;
         Build_Upsert_SQL (Spec, SQL, Status);
         if Status /= Data_OK then
            return;
         end if;

         Clear (Params);
         Bind_Insert_Params (Entity, Params, Status);
         if Status /= Data_OK then
            return;
         end if;

         PG_Data.Query.Encode_Query
           (SQL    => SQL.Data (1 .. SQL.Length),
            Params => Params,
            Output => Output,
            Last   => Last,
            Status => Status);
      end Encode_Upsert;

      procedure Decode_Upsert_Response
        (Buffer   : Octet_Array;
         Result   : out Upsert_Result;
         Consumed : out Byte_Count)
      is
         S_Res : Upsert_Q.Single_Result;
      begin
         Upsert_Q.Decode_Response
           (Buffer          => Buffer,
            Result          => S_Res,
            Consumed        => Consumed,
            Expect_Describe => True);

         Result :=
           (Outcome       => S_Res.Outcome,
            Status        => S_Res.Status,
            Has_Ready     => S_Res.Has_Ready,
            Tx_Status     => S_Res.Tx_Status,
            Entity        => S_Res.Item,
            Backend_Error => S_Res.Backend_Error);
      end Decode_Upsert_Response;

   end Typed_Upsert;

   ---------------------------------------------------------------------------
   --  2. FOR UPDATE SKIP LOCKED / NOWAIT Row Locking & Queue Claiming
   ---------------------------------------------------------------------------

   procedure Build_Locking_Select_SQL
     (Spec   : Lock_Query_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf        : Bounded_SQL := Empty_SQL;
      Next_Param : Positive;
   begin
      SQL := Empty_SQL;

      Append_String (Buf, "SELECT ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Spec.Entity, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Spec.Entity, Status);
      if Status /= Data_OK then
         return;
      end if;

      Append_Lock_Where_Order_Limit (Buf, Spec, Next_Param, Status);
      if Status /= Data_OK then
         return;
      end if;
      pragma Unreferenced (Next_Param);

      SQL    := Buf;
      Status := Data_OK;
   end Build_Locking_Select_SQL;

   procedure Build_Claim_CTE_SQL
     (Spec   : Claim_CTE_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf        : Bounded_SQL := Empty_SQL;
      Next_Param : Positive;
      Id_Name    : constant Bounded_Ident :=
        Spec.Base.Entity.Columns (Spec.Base.Entity.Id_Index).Name;
   begin
      SQL := Empty_SQL;

      Append_String (Buf, "WITH ""claimed"" AS (SELECT ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Id_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Spec.Base.Entity, Status);
      if Status /= Data_OK then
         return;
      end if;

      Append_Lock_Where_Order_Limit (Buf, Spec.Base, Next_Param, Status);
      if Status /= Data_OK then
         return;
      end if;

      Append_String (Buf, ") UPDATE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Spec.Base.Entity, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " AS ""t"" SET ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident
        (Buf, Spec.Base.Entity.Columns (Spec.State_Col).Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Placeholder (Buf, Next_Param, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " FROM ""claimed"" WHERE ""t"".", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Id_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = ""claimed"".", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Id_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " RETURNING ", Status);
      if Status /= Data_OK then
         return;
      end if;

      declare
         T_Alias : constant Bounded_Ident :=
           (Length => 1, Data => [1 => Character'Pos ('t'), others => 0]);
      begin
         Append_All_Qualified_Columns (Buf, T_Alias, Spec.Base.Entity, Status);
         if Status /= Data_OK then
            return;
         end if;
      end;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Claim_CTE_SQL;

   procedure Encode_Locking_Select
     (Spec   : Lock_Query_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL : Bounded_SQL;
   begin
      Last := 0;
      Build_Locking_Select_SQL (Spec, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Locking_Select;

   procedure Encode_Claim_CTE
     (Spec   : Claim_CTE_Spec;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      SQL : Bounded_SQL;
   begin
      Last := 0;
      Build_Claim_CTE_SQL (Spec, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Claim_CTE;

   package body Typed_Claim_Batch is

      package Batch_Q is new PG_Data.Query.Bounded_Query
        (Row_Type    => Entity_Type,
         Default_Row => Default_Entity,
         Max_Rows    => Max_Batch_Size,
         Map_Row     => Map_Entity);

      procedure Decode_Batch_Response
        (Buffer   : Octet_Array;
         Result   : out Claim_Batch_Result;
         Consumed : out Byte_Count)
      is
         Q_Res : Batch_Q.Query_Result;
      begin
         Batch_Q.Decode_Response
           (Buffer          => Buffer,
            Result          => Q_Res,
            Consumed        => Consumed,
            Expect_Describe => True,
            Overflow_Policy => PG_Data.Query.Reject_Overflow);

         Result :=
           (Outcome       => Q_Res.Outcome,
            Status        => Q_Res.Status,
            Has_Ready     => Q_Res.Has_Ready,
            Tx_Status     => Q_Res.Tx_Status,
            Count         => 0,
            Items         => [others => Default_Entity],
            Backend_Error => Q_Res.Backend_Error);

         if Q_Res.Outcome = Outcome_OK then
            Result.Count := Q_Res.Count;
            for I in 1 .. Q_Res.Count loop
               Result.Items (I) := Q_Res.Rows (I);
            end loop;
         end if;
      end Decode_Batch_Response;

   end Typed_Claim_Batch;

   ---------------------------------------------------------------------------
   --  3. Generalized TTL Cleanup Queries
   ---------------------------------------------------------------------------

   procedure Build_TTL_Cleanup_SQL
     (Spec   : TTL_Cleanup_Spec;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;

      Append_String (Buf, "DELETE FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Schema_Table (Buf, Spec.Schema_Name, Spec.Table_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;

      if not Spec.Batched then
         Append_Quoted_Ident (Buf, Spec.Expiry_Col, Status);
         if Status /= Data_OK then
            return;
         end if;
         if Spec.Comparison = Older_Than then
            Append_String (Buf, " < $1", Status);
         else
            Append_String (Buf, " <= $1", Status);
         end if;
         if Status /= Data_OK then
            return;
         end if;

         if Spec.Has_Scope_Col then
            Append_String (Buf, " AND ", Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_Quoted_Ident (Buf, Spec.Scope_Col, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (Buf, " = $2", Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;
      else
         Append_Quoted_Ident (Buf, Spec.Id_Col, Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_String (Buf, " IN (SELECT ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Quoted_Ident (Buf, Spec.Id_Col, Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_String (Buf, " FROM ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Schema_Table (Buf, Spec.Schema_Name, Spec.Table_Name, Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_String (Buf, " WHERE ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Quoted_Ident (Buf, Spec.Expiry_Col, Status);
         if Status /= Data_OK then
            return;
         end if;
         if Spec.Comparison = Older_Than then
            Append_String (Buf, " < $1", Status);
         else
            Append_String (Buf, " <= $1", Status);
         end if;
         if Status /= Data_OK then
            return;
         end if;

         if Spec.Has_Scope_Col then
            Append_String (Buf, " AND ", Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_Quoted_Ident (Buf, Spec.Scope_Col, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (Buf, " = $2", Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;

         Append_String (Buf, " ORDER BY ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Quoted_Ident (Buf, Spec.Expiry_Col, Status);
         if Status /= Data_OK then
            return;
         end if;

         if Spec.Has_Scope_Col then
            Append_String (Buf, " ASC LIMIT $3", Status);
         else
            Append_String (Buf, " ASC LIMIT $2", Status);
         end if;
         if Status /= Data_OK then
            return;
         end if;

         if Spec.Skip_Locked then
            Append_String (Buf, " FOR UPDATE SKIP LOCKED", Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;

         Append_String (Buf, ")", Status);
         if Status /= Data_OK then
            return;
         end if;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_TTL_Cleanup_SQL;

   procedure Encode_TTL_Cleanup
     (Spec            : TTL_Cleanup_Spec;
      Cutoff_Micros   : Int64;
      Batch_Limit     : Positive;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Data_Status;
      Use_Timestamptz : Boolean := True)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_TTL_Cleanup_SQL (Spec, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      if Use_Timestamptz then
         Bind_Timestamptz (Params, Cutoff_Micros, Status);
      else
         Bind_Timestamp (Params, Cutoff_Micros, Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;

      if Spec.Batched then
         Bind_Int64 (Params, Int64 (Batch_Limit), Status);
         if Status /= Data_OK then
            return;
         end if;
      end if;

      PG_Data.Query.Encode_Command
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_TTL_Cleanup;

   procedure Encode_Scoped_TTL_Cleanup
     (Spec            : TTL_Cleanup_Spec;
      Cutoff_Micros   : Int64;
      Scope_Value     : String;
      Batch_Limit     : Positive;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Data_Status;
      Use_Timestamptz : Boolean := True)
   is
      SQL    : Bounded_SQL;
      Params : Param_List;
   begin
      Last := 0;
      Build_TTL_Cleanup_SQL (Spec, SQL, Status);
      if Status /= Data_OK then
         return;
      end if;

      Clear (Params);
      if Use_Timestamptz then
         Bind_Timestamptz (Params, Cutoff_Micros, Status);
      else
         Bind_Timestamp (Params, Cutoff_Micros, Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;

      Bind_String (Params, Scope_Value, Status);
      if Status /= Data_OK then
         return;
      end if;

      if Spec.Batched then
         Bind_Int64 (Params, Int64 (Batch_Limit), Status);
         if Status /= Data_OK then
            return;
         end if;
      end if;

      PG_Data.Query.Encode_Command
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Scoped_TTL_Cleanup;

   procedure Decode_TTL_Cleanup_Response
     (Buffer   : Octet_Array;
      Result   : out Cleanup_Result;
      Consumed : out Byte_Count)
   is
      Cmd : Command_Result;
   begin
      PG_Data.Query.Decode_Command (Buffer, Cmd, Consumed);
      Result :=
        (Outcome       => Cmd.Outcome,
         Status        => Cmd.Status,
         Has_Ready     => Cmd.Has_Ready,
         Tx_Status     => Cmd.Tx_Status,
         Deleted_Count =>
           (if Cmd.Has_Row_Count then Cmd.Affected_Rows else 0),
         Backend_Error => Cmd.Backend_Error);
   end Decode_TTL_Cleanup_Response;

end PG_Data.Postgres;
