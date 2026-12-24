--  Implementation of Rate_Limiter.Postgres_Store.

package body Rate_Limiter.Postgres_Store
  with SPARK_Mode => On
is
   use PG_Data.CRUD_SQL;

   procedure Unix_Seconds_To_PG_Micros
     (Seconds : Interfaces.Integer_64;
      Micros  : out PG_Wire.Types.Int64;
      OK      : out Boolean)
   is
   begin
      if Seconds < 0 or else Seconds > Max_PG_Unix_Seconds then
         Micros := 0;
         OK     := False;
      else
         Micros := (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second;
         OK     := True;
      end if;
   end Unix_Seconds_To_PG_Micros;

   procedure PG_Micros_To_Unix_Seconds
     (Micros  : PG_Wire.Types.Int64;
      Seconds : out Interfaces.Integer_64;
      OK      : out Boolean)
   is
      Since_Unix_Micros : Interfaces.Integer_64;
   begin
      Seconds := 0;
      OK      := False;

      if Micros < Min_PG_Micros or else Micros > Max_PG_Micros then
         return;
      end if;

      Since_Unix_Micros := Micros + PG_Epoch_Offset_Micros;
      if Since_Unix_Micros mod Micros_Per_Second /= 0 then
         return;
      end if;

      Seconds := Since_Unix_Micros / Micros_Per_Second;
      OK      := True;
   end PG_Micros_To_Unix_Seconds;

   function Make_Window_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
   is
      Meta : PG_Data.CRUD_SQL.Entity_Metadata := Window_Table_Metadata;
   begin
      Meta.Schema_Name := Schema_Name;
      Meta.Table_Name  := Table_Name;
      return Meta;
   end Make_Window_Metadata;

   function Make_Window_Upsert_Spec
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.Postgres.Upsert_Spec
   is
      Spec : PG_Data.Postgres.Upsert_Spec := Window_Upsert_Spec;
   begin
      Spec.Entity := Make_Window_Metadata (Schema_Name, Table_Name);
      return Spec;
   end Make_Window_Upsert_Spec;

   function Make_TTL_Cleanup_Spec
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident;
      Batched     : Boolean := True;
      Skip_Locked : Boolean := True)
      return PG_Data.Postgres.TTL_Cleanup_Spec
   is
      Spec : PG_Data.Postgres.TTL_Cleanup_Spec := Window_TTL_Spec;
   begin
      Spec.Schema_Name := Schema_Name;
      Spec.Table_Name  := Table_Name;
      Spec.Batched     := Batched;
      Spec.Skip_Locked := Skip_Locked;
      return Spec;
   end Make_TTL_Cleanup_Spec;

   procedure Copy_Key_To_Wire
     (Key  : Rate_Key;
      Dest : out PG_Wire.Types.Octet_Array)
     with Pre => Key_Valid (Key) and then Dest'Length = Key.Length;

   procedure Copy_Key_To_Wire
     (Key  : Rate_Key;
      Dest : out PG_Wire.Types.Octet_Array)
   is
   begin
      Dest := [others => 0];
      for I in 0 .. Key.Length - 1 loop
         Dest (Dest'First + I) := PG_Wire.Types.Octet (Key.Data (1 + I));
      end loop;
   end Copy_Key_To_Wire;

   procedure Copy_Wire_To_Key
     (Src : PG_Wire.Types.Octet_Array;
      Len : Natural;
      Key : out Rate_Key)
     with Pre  => Len <= Max_Key_Length and then Len <= Src'Length,
          Post => Key.Length = Len;

   procedure Copy_Wire_To_Key
     (Src : PG_Wire.Types.Octet_Array;
      Len : Natural;
      Key : out Rate_Key)
   is
   begin
      Key := Empty_Key;
      for I in 0 .. Len - 1 loop
         Key.Data (1 + I) := Rate_Limiter.Types.Octet (Src (Src'First + I));
      end loop;
      Key.Length := Len;
   end Copy_Wire_To_Key;

   procedure Bind_Window_Insert
     (Entity : Window_Row;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
      WS_Micros  : PG_Wire.Types.Int64;
      Exp_Micros : PG_Wire.Types.Int64;
      OK_WS      : Boolean;
      OK_Exp     : Boolean;
   begin
      if not Window_Row_Valid (Entity) then
         Status := PG_Data.Types.Data_Invalid_Metadata;
         return;
      end if;

      Unix_Seconds_To_PG_Micros (Entity.Window_Start_Sec, WS_Micros, OK_WS);
      Unix_Seconds_To_PG_Micros (Entity.Expires_At_Sec, Exp_Micros, OK_Exp);
      if not OK_WS or else not OK_Exp then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      declare
         Key_Bytes : PG_Wire.Types.Octet_Array (1 .. Entity.Key.Length);
      begin
         Copy_Key_To_Wire (Entity.Key, Key_Bytes);
         PG_Data.Values.Bind_Bytea (Params, Key_Bytes, Status);
         if Status /= PG_Data.Types.Data_OK then
            return;
         end if;
      end;

      PG_Data.Values.Bind_Timestamptz (Params, WS_Micros, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Exp_Micros, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int64 (Params, Entity.Used_Count, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Bool (Params, Entity.Last_Allowed, Status);
   end Bind_Window_Insert;

   procedure Map_Window_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Window_Row;
      Status : out PG_Data.Types.Data_Status)
   is
      Id_Val     : PG_Wire.Types.Int64;
      Key_Buf    : PG_Wire.Types.Octet_Array (1 .. Max_Key_Length);
      Key_Len    : Natural;
      WS_Micros  : PG_Wire.Types.Int64;
      Exp_Micros : PG_Wire.Types.Int64;
      WS_Sec     : Interfaces.Integer_64;
      Exp_Sec    : Interfaces.Integer_64;
      Used_Val   : PG_Wire.Types.Int64;
      Allowed    : Boolean;
      Is_Null    : Boolean;
      OK_WS      : Boolean;
      OK_Exp     : Boolean;
      Key_Val    : Rate_Key;
   begin
      Entity := Empty_Window_Row;

      if Row.Column_Count /= 6 then
         Status := PG_Data.Types.Data_Column_Out_Of_Range;
         return;
      end if;

      PG_Data.Values.Read_Int64
        (Row, Data, Idx_Id, False, Id_Val, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;

      PG_Data.Values.Read_Bytes
        (Row, Data, Idx_Rate_Key, False, Key_Buf, Key_Len, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;
      if Key_Len = 0 then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Values.Read_Timestamp
        (Row, Data, Idx_Window_Start, False, WS_Micros, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;

      PG_Data.Values.Read_Timestamp
        (Row, Data, Idx_Expires_At, False, Exp_Micros, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;

      PG_Data.Values.Read_Int64
        (Row, Data, Idx_Used_Count, False, Used_Val, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;

      PG_Data.Values.Read_Bool
        (Row, Data, Idx_Last_Allowed, False, Allowed, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         return;
      end if;

      PG_Micros_To_Unix_Seconds (WS_Micros, WS_Sec, OK_WS);
      PG_Micros_To_Unix_Seconds (Exp_Micros, Exp_Sec, OK_Exp);
      if not OK_WS or else not OK_Exp then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      if WS_Sec >= Exp_Sec then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      if Used_Val < 0
        or else Used_Val > PG_Wire.Types.Int64 (Max_Limit_Quota)
      then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      Copy_Wire_To_Key (Key_Buf, Key_Len, Key_Val);
      Entity :=
        (Id               => Id_Val,
         Key              => Key_Val,
         Window_Start_Sec => WS_Sec,
         Expires_At_Sec   => Exp_Sec,
         Used_Count       => Used_Val,
         Last_Allowed     => Allowed);
      Status := PG_Data.Types.Data_OK;
   end Map_Window_Row;

   procedure Append_Table_Column
     (SQL    : in out PG_Data.Types.Bounded_SQL;
      Meta   : PG_Data.CRUD_SQL.Entity_Metadata;
      Col    : PG_Data.Types.Column_Index;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta)
                  and then Col <= Meta.Column_Count,
          Post => (if Status = PG_Data.Types.Data_OK then
                     SQL.Length >= SQL.Length'Old + 11
                   else
                     Status = PG_Data.Types.Data_Buffer_Overflow);

   procedure Append_Table_Column
     (SQL    : in out PG_Data.Types.Bounded_SQL;
      Meta   : PG_Data.CRUD_SQL.Entity_Metadata;
      Col    : PG_Data.Types.Column_Index;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      Append_Table_Ref (SQL, Meta, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (SQL, ".", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (SQL, Meta.Columns (Col).Name, Status);
   end Append_Table_Column;

   procedure Build_Atomic_Check_SQL
     (Spec   : PG_Data.Postgres.Upsert_Spec;
      SQL    : out PG_Data.Types.Bounded_SQL;
      Status : out PG_Data.Types.Data_Status)
   is
      Buf  : PG_Data.Types.Bounded_SQL := PG_Data.Types.Empty_SQL;
      Meta : PG_Data.CRUD_SQL.Entity_Metadata renames Spec.Entity;
   begin
      SQL := PG_Data.Types.Empty_SQL;

      Append_String (Buf, "INSERT INTO ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " (", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Rate_Key).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Window_Start).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Expires_At).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Used_Count).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Last_Allowed).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      Append_String
        (Buf,
         ") VALUES ($1, $2, $3, CASE WHEN $4 <= $5 THEN $4 ELSE 0 END, " &
         "$4 <= $5) ON CONFLICT (",
         Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Rate_Key).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Window_Start).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ") DO UPDATE SET ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Used_Count).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " = CASE WHEN ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Column (Buf, Meta, Idx_Used_Count, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " + $4 <= $5 THEN ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Column (Buf, Meta, Idx_Used_Count, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " + $4 ELSE ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Column (Buf, Meta, Idx_Used_Count, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " END, ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Last_Allowed).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " = (", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Column (Buf, Meta, Idx_Used_Count, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " + $4 <= $5), ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Expires_At).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, " = GREATEST(", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Table_Column (Buf, Meta, Idx_Expires_At, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ", EXCLUDED.", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Idx_Expires_At).Name, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_String (Buf, ") RETURNING ", Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Meta, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := PG_Data.Types.Data_OK;
   end Build_Atomic_Check_SQL;

   procedure Encode_Check_Upsert
     (Spec              : PG_Data.Postgres.Upsert_Spec;
      Request           : Check_Request;
      Output            : in out PG_Wire.Types.Octet_Array;
      Last              : out PG_Wire.Types.Byte_Count;
      Status            : out PG_Data.Types.Data_Status;
      Validation_Status : out Decision_Status)
   is
      SQL        : PG_Data.Types.Bounded_SQL;
      Params     : PG_Data.Values.Param_List;
      Win_Start  : Interfaces.Integer_64;
      Reset_At   : Interfaces.Integer_64;
      WS_Micros  : PG_Wire.Types.Int64;
      Exp_Micros : PG_Wire.Types.Int64;
      OK_WS      : Boolean;
      OK_Exp     : Boolean;
   begin
      Last := 0;
      Validate_Request (Request, Validation_Status);
      if Validation_Status /= Status_OK then
         Status := PG_Data.Types.Data_Invalid_SQL;
         return;
      end if;

      Compute_Window_Bounds
        (Now_Seconds    => Request.Now_Seconds,
         Window_Seconds => Request.Rule.Window_Seconds,
         Window_Start   => Win_Start,
         Reset_At       => Reset_At);

      Unix_Seconds_To_PG_Micros (Win_Start, WS_Micros, OK_WS);
      Unix_Seconds_To_PG_Micros (Reset_At, Exp_Micros, OK_Exp);
      if not OK_WS or else not OK_Exp then
         Validation_Status := Status_Overflow;
         Status            := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      Build_Atomic_Check_SQL (Spec, SQL, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Clear (Params);
      declare
         Key_Bytes : PG_Wire.Types.Octet_Array (1 .. Request.Key.Length);
      begin
         Copy_Key_To_Wire (Request.Key, Key_Bytes);
         PG_Data.Values.Bind_Bytea (Params, Key_Bytes, Status);
         if Status /= PG_Data.Types.Data_OK then
            return;
         end if;
      end;

      PG_Data.Values.Bind_Timestamptz (Params, WS_Micros, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Exp_Micros, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int64
        (Params, PG_Wire.Types.Int64 (Request.Cost), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int64
        (Params, PG_Wire.Types.Int64 (Request.Rule.Limit), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => SQL.Data (1 .. SQL.Length),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Check_Upsert;

   procedure Map_Upsert_To_Decision
     (Request  : Check_Request;
      Row      : Window_Row;
      Outcome  : PG_Data.Types.Operation_Outcome;
      Decision : out Rate_Decision)
   is
      V         : Decision_Status;
      Win_Start : Interfaces.Integer_64;
      Reset_At  : Interfaces.Integer_64;
      Used_Nat  : Natural;
      Diff      : Interfaces.Integer_64;
   begin
      Validate_Request (Request, V);
      if V /= Status_OK then
         Decision := Error_Decision (V);
         return;
      end if;

      if Outcome /= PG_Data.Types.Outcome_OK then
         Decision := Error_Decision (Status_Backend_Error);
         return;
      end if;

      if Row.Used_Count < 0
        or else Row.Used_Count > PG_Wire.Types.Int64 (Max_Limit_Quota)
      then
         Decision := Error_Decision (Status_Backend_Error);
         return;
      end if;

      Compute_Window_Bounds
        (Now_Seconds    => Request.Now_Seconds,
         Window_Seconds => Request.Rule.Window_Seconds,
         Window_Start   => Win_Start,
         Reset_At       => Reset_At);
      pragma Unreferenced (Win_Start);

      Used_Nat := Natural (Row.Used_Count);

      if Row.Last_Allowed then
         if Used_Nat > Request.Rule.Limit then
            Decision := Error_Decision (Status_Backend_Error);
            return;
         end if;

         Decision :=
           (Outcome             => Outcome_Allowed,
            Status              => Status_OK,
            Limit               => Request.Rule.Limit,
            Used                => Used_Nat,
            Remaining           => Request.Rule.Limit - Used_Nat,
            Reset_At_Seconds    => Reset_At,
            Retry_After_Seconds => 0,
            Evicted_Existing    => False);
      else
         Diff := Reset_At - Request.Now_Seconds;
         Decision :=
           (Outcome             => Outcome_Throttled,
            Status              => Status_Throttled,
            Limit               => Request.Rule.Limit,
            Used                => Used_Nat,
            Remaining           =>
              (if Used_Nat >= Request.Rule.Limit then 0
               else Request.Rule.Limit - Used_Nat),
            Reset_At_Seconds    => Reset_At,
            Retry_After_Seconds => Natural (Diff),
            Evicted_Existing    => False);
      end if;
   end Map_Upsert_To_Decision;

   procedure Decode_Check_Response
     (Request    : Check_Request;
      Buffer     : PG_Wire.Types.Octet_Array;
      Decision   : out Rate_Decision;
      Consumed   : out PG_Wire.Types.Byte_Count;
      PG_Outcome : out PG_Data.Types.Operation_Outcome;
      Has_Ready  : out Boolean;
      Tx_Status  : out PG_Wire.Types.Transaction_Status)
   is
      Res : Window_Single_Query.Single_Result;
   begin
      Window_Single_Query.Decode_Response
        (Buffer          => Buffer,
         Result          => Res,
         Consumed        => Consumed,
         Expect_Describe => True);

      PG_Outcome := Res.Outcome;
      Has_Ready  := Res.Has_Ready;
      Tx_Status  := Res.Tx_Status;

      Map_Upsert_To_Decision
        (Request  => Request,
         Row      => Res.Item,
         Outcome  => Res.Outcome,
         Decision => Decision);
   end Decode_Check_Response;

   procedure Encode_TTL_Cleanup
     (Spec        : PG_Data.Postgres.TTL_Cleanup_Spec;
      Now_Seconds : Interfaces.Integer_64;
      Batch_Limit : Positive;
      Output      : in out PG_Wire.Types.Octet_Array;
      Last        : out PG_Wire.Types.Byte_Count;
      Status      : out PG_Data.Types.Data_Status)
   is
      Cutoff_Micros : PG_Wire.Types.Int64;
      OK            : Boolean;
   begin
      Last := 0;
      Unix_Seconds_To_PG_Micros (Now_Seconds, Cutoff_Micros, OK);
      if not OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Postgres.Encode_TTL_Cleanup
        (Spec            => Spec,
         Cutoff_Micros   => Cutoff_Micros,
         Batch_Limit     => Batch_Limit,
         Output          => Output,
         Last            => Last,
         Status          => Status,
         Use_Timestamptz => True);
   end Encode_TTL_Cleanup;

   procedure Decode_TTL_Cleanup_Response
     (Buffer   : PG_Wire.Types.Octet_Array;
      Result   : out PG_Data.Postgres.Cleanup_Result;
      Consumed : out PG_Wire.Types.Byte_Count)
   is
   begin
      PG_Data.Postgres.Decode_TTL_Cleanup_Response
        (Buffer   => Buffer,
         Result   => Result,
         Consumed => Consumed);
   end Decode_TTL_Cleanup_Response;

end Rate_Limiter.Postgres_Store;
