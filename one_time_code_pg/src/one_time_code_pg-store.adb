--  Implementation of One_Time_Code_PG.Store.

package body One_Time_Code_PG.Store
  with SPARK_Mode => On
is
   use type Interfaces.Integer_32;

   Select_Columns_SQL : constant String :=
     "SELECT ""id"", ""subject"", ""kind"", ""code_hash"", ""created_at"", " &
     """expires_at"", ""attempt_count"", ""max_attempts"", ""consumed"", " &
     """consumed_at"" FROM ""public"".""otp_challenges"" ";

   procedure Bind_Non_Id_Fields
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Unix_Seconds_To_PG_Micros
     (Seconds : Timestamp_Seconds;
      Micros  : out Interfaces.Integer_64;
      Status  : out OTP_Status)
   is
   begin
      if Seconds > Max_PG_Unix_Seconds then
         Micros := 0;
         Status := Status_Timestamp_Overflow;
      else
         Micros := (Seconds - PG_Epoch_Offset_Seconds) * Micros_Per_Second;
         Status := Status_OK;
      end if;
   end Unix_Seconds_To_PG_Micros;

   procedure PG_Micros_To_Unix_Seconds
     (Micros  : Interfaces.Integer_64;
      Seconds : out Timestamp_Seconds;
      Status  : out OTP_Status)
   is
      Since_Unix_Micros : Interfaces.Integer_64;
   begin
      Seconds := 0;
      Status  := Status_Timestamp_Overflow;

      if Micros < Min_PG_Micros or else Micros > Max_PG_Micros then
         return;
      end if;

      Since_Unix_Micros := Micros + PG_Epoch_Offset_Micros;
      if Since_Unix_Micros mod Micros_Per_Second /= 0 then
         return;
      end if;

      Seconds := Since_Unix_Micros / Micros_Per_Second;
      Status  := Status_OK;
   end PG_Micros_To_Unix_Seconds;

   function Make_Challenge_Table_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
   is
      Meta : PG_Data.CRUD_SQL.Entity_Metadata := Challenge_Table_Metadata;
   begin
      Meta.Schema_Name := Schema_Name;
      Meta.Table_Name  := Table_Name;
      return Meta;
   end Make_Challenge_Table_Metadata;

   procedure Bind_Challenge_Id
     (Id     : Challenge_Id;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      PG_Data.Values.Bind_UUID (Params, Id, Status);
   end Bind_Challenge_Id;

   procedure Bind_Non_Id_Fields
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
      Created_Us  : Interfaces.Integer_64;
      Expires_Us  : Interfaces.Integer_64;
      Consumed_Us : Interfaces.Integer_64;
      T_Stat      : OTP_Status;
   begin
      if not Challenge_Invariant (Entity) then
         Status := PG_Data.Types.Data_Invalid_Metadata;
         return;
      end if;

      Unix_Seconds_To_PG_Micros
        (Entity.Created_At, Created_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      Unix_Seconds_To_PG_Micros
        (Entity.Expires_At, Expires_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Values.Bind_Text
        (Params, Entity.Subject.Data (1 .. Entity.Subject.Length), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int16
        (Params, Kind_To_Int16 (Entity.Kind), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Bytea (Params, Entity.Code_Hash, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Created_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Expires_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int32
        (Params, Interfaces.Integer_32 (Entity.Attempt_Count), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Int32
        (Params, Interfaces.Integer_32 (Entity.Max_Attempts), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Bool (Params, Entity.Consumed, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      if Entity.Consumed then
         Unix_Seconds_To_PG_Micros
           (Entity.Consumed_At, Consumed_Us, T_Stat);
         if T_Stat /= Status_OK then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         PG_Data.Values.Bind_Timestamptz (Params, Consumed_Us, Status);
      else
         PG_Data.Values.Bind_Null
           (Params, PG_Wire.Types.OID_Timestamptz, Status);
      end if;
   end Bind_Non_Id_Fields;

   procedure Bind_Challenge_Insert
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      Bind_Challenge_Id (Entity.Id, Params, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Bind_Non_Id_Fields (Entity, Params, Status);
   end Bind_Challenge_Insert;

   procedure Bind_Challenge_Update
     (Entity : Challenge_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      Bind_Non_Id_Fields (Entity, Params, Status);
   end Bind_Challenge_Update;

   procedure Map_Challenge_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Challenge_Record;
      Status : out PG_Data.Types.Data_Status)
   is
      Tmp        : Challenge_Record := Empty_Challenge;
      Subj_Buf   : PG_Wire.Types.Octet_Array
        (1 .. Max_Subject_Length);
      Subj_Len   : Natural;
      Kind_Raw   : Interfaces.Integer_16;
      Kind_OK    : Boolean;
      Hash_Len   : Natural;
      Ts_Us      : Interfaces.Integer_64;
      Attempt_I  : Interfaces.Integer_32;
      Max_Att_I  : Interfaces.Integer_32;
      Is_Null    : Boolean;
      T_Stat     : OTP_Status;
   begin
      Entity := Empty_Challenge;

      --  1: id (UUID, NOT NULL)
      PG_Data.Values.Read_UUID
        (Row, Data, 1, True, Tmp.Id, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;

      --  2: subject (TEXT, NOT NULL)
      PG_Data.Values.Read_Bytes
        (Row, Data, 2, True, Subj_Buf, Subj_Len, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      Tmp.Subject.Length := Subj_Len;
      if Subj_Len > 0 then
         Tmp.Subject.Data (1 .. Subj_Len) := Subj_Buf (1 .. Subj_Len);
      end if;

      --  3: kind (INT2, NOT NULL)
      PG_Data.Values.Read_Int16
        (Row, Data, 3, True, Kind_Raw, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      Int16_To_Kind (Kind_Raw, Tmp.Kind, Kind_OK);
      if not Kind_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  4: code_hash (BYTEA, exactly 32 bytes, NOT NULL)
      PG_Data.Values.Read_Bytes
        (Row, Data, 4, True, Tmp.Code_Hash, Hash_Len, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      if Hash_Len /= Hash_Digest_Bytes then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  5: created_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 5, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds
        (Ts_Us, Tmp.Created_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  6: expires_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 6, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds
        (Ts_Us, Tmp.Expires_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  7: attempt_count (INT4, NOT NULL)
      PG_Data.Values.Read_Int32
        (Row, Data, 7, True, Attempt_I, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      if Attempt_I < 0
        or else Attempt_I > Interfaces.Integer_32 (Max_Allowed_Attempts)
      then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;
      Tmp.Attempt_Count := Attempt_Count_Type (Attempt_I);

      --  8: max_attempts (INT4, NOT NULL)
      PG_Data.Values.Read_Int32
        (Row, Data, 8, True, Max_Att_I, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      if Max_Att_I < 1
        or else Max_Att_I > Interfaces.Integer_32 (Max_Allowed_Attempts)
      then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;
      Tmp.Max_Attempts := Max_Attempts_Type (Max_Att_I);

      --  9: consumed (BOOL, NOT NULL)
      PG_Data.Values.Read_Bool
        (Row, Data, 9, True, Tmp.Consumed, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;

      --  10: consumed_at (TIMESTAMPTZ, NULLABLE)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 10, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      if Tmp.Consumed then
         if Is_Null then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         PG_Micros_To_Unix_Seconds
           (Ts_Us, Tmp.Consumed_At, T_Stat);
         if T_Stat /= Status_OK then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
      else
         if not Is_Null then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         Tmp.Consumed_At := 0;
      end if;

      if not Challenge_Invariant (Tmp) then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      Entity := Tmp;
      Status := PG_Data.Types.Data_OK;
   end Map_Challenge_Row;

   procedure Encode_Find_Active_By_Subject
     (Subject : Bounded_Subject;
      Now     : Timestamp_Seconds;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
   is
      Query_SQL : constant String :=
        Select_Columns_SQL &
        "WHERE ""subject"" = $1 AND ""consumed"" = FALSE " &
        "AND ""attempt_count"" < ""max_attempts"" " &
        "AND ""expires_at"" > $2 " &
        "ORDER BY ""created_at"" DESC LIMIT 1";
      Params : PG_Data.Values.Param_List;
      Now_Us : Interfaces.Integer_64;
      T_Stat : OTP_Status;
   begin
      Last := 0;
      Unix_Seconds_To_PG_Micros
        (Now, Now_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_Text
        (Params, Subject.Data (1 .. Subject.Length), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Now_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => PG_Wire.Types.From_String (Query_SQL),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Find_Active_By_Subject;

   procedure Encode_Find_Latest_By_Subject
     (Subject : Bounded_Subject;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
   is
      Query_SQL : constant String :=
        Select_Columns_SQL &
        "WHERE ""subject"" = $1 " &
        "ORDER BY ""created_at"" DESC LIMIT 1";
      Params : PG_Data.Values.Param_List;
   begin
      Last := 0;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_Text
        (Params, Subject.Data (1 .. Subject.Length), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => PG_Wire.Types.From_String (Query_SQL),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Find_Latest_By_Subject;

   procedure Encode_Find_By_Code_Hash
     (Hash   : Code_Hash;
      Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
   is
      Query_SQL : constant String :=
        Select_Columns_SQL & "WHERE ""code_hash"" = $1 LIMIT 1";
      Params : PG_Data.Values.Param_List;
   begin
      Last := 0;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_Bytea (Params, Hash, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL    => PG_Wire.Types.From_String (Query_SQL),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Find_By_Code_Hash;

   procedure Encode_Delete_Expired_Query
     (Now    : Timestamp_Seconds;
      Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
   is
      Delete_SQL : constant String :=
        "DELETE FROM ""public"".""otp_challenges"" " &
        "WHERE ""expires_at"" <= $1 OR ""consumed"" = TRUE";
      Params : PG_Data.Values.Param_List;
      Now_Us : Interfaces.Integer_64;
      T_Stat : OTP_Status;
   begin
      Last := 0;
      Unix_Seconds_To_PG_Micros
        (Now, Now_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_Timestamptz (Params, Now_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Query.Encode_Command
        (SQL    => PG_Wire.Types.From_String (Delete_SQL),
         Params => Params,
         Output => Output,
         Last   => Last,
         Status => Status);
   end Encode_Delete_Expired_Query;

   function Map_PG_Outcome
     (Outcome : PG_Data.Types.Operation_Outcome) return OTP_Status
   is
   begin
      case Outcome is
         when PG_Data.Types.Outcome_OK =>
            return Status_OK;
         when PG_Data.Types.Outcome_Not_Found
            | PG_Data.Types.Outcome_Empty =>
            return Status_Challenge_Not_Found;
         when PG_Data.Types.Outcome_Too_Many_Rows
            | PG_Data.Types.Outcome_Constraint_Error
            | PG_Data.Types.Outcome_Backend_Error
            | PG_Data.Types.Outcome_Buffer_Overflow
            | PG_Data.Types.Outcome_Decode_Error
            | PG_Data.Types.Outcome_Protocol_Error =>
            return Status_Store_Error;
      end case;
   end Map_PG_Outcome;

end One_Time_Code_PG.Store;
