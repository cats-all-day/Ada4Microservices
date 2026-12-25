--  Implementation of App_Session_Management_PG.Store.

with PG_Data.Query;

package body App_Session_Management_PG.Store
  with SPARK_Mode => On
is

   procedure Unix_Seconds_To_PG_Micros
     (Seconds : Timestamp_Seconds;
      Micros  : out Interfaces.Integer_64;
      Status  : out Session_Status)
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
      Status  : out Session_Status)
   is
      Since_Unix_Micros : Interfaces.Integer_64;
   begin
      Seconds := 0;

      if Micros < Min_PG_Micros or else Micros > Max_PG_Micros then
         Status := Status_Timestamp_Overflow;
         return;
      end if;

      --  Add PG_Epoch_Offset_Micros BEFORE dividing so dividend is >= 0.
      Since_Unix_Micros := Micros + PG_Epoch_Offset_Micros;
      if Since_Unix_Micros mod Micros_Per_Second /= 0 then
         Status := Status_Invalid_Argument;
         return;
      end if;

      Seconds := Since_Unix_Micros / Micros_Per_Second;
      Status  := Status_OK;
   end PG_Micros_To_Unix_Seconds;

   function Make_Session_Table_Metadata
     (Schema_Name : PG_Data.Types.Bounded_Ident;
      Table_Name  : PG_Data.Types.Bounded_Ident)
      return PG_Data.CRUD_SQL.Entity_Metadata
   is
      Meta : PG_Data.CRUD_SQL.Entity_Metadata := Session_Table_Metadata;
   begin
      Meta.Schema_Name := Schema_Name;
      Meta.Table_Name  := Table_Name;
      return Meta;
   end Make_Session_Table_Metadata;

   procedure Bind_Session_Hash
     (Id     : Token_Hash;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      PG_Data.Values.Bind_Bytea (Params, Id, Status);
   end Bind_Session_Hash;

   procedure Bind_Non_Id_Fields
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => PG_Data.Values.Is_Valid_Params (Params),
          Post => PG_Data.Values.Is_Valid_Params (Params);

   procedure Bind_Non_Id_Fields
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
      Created_Us  : Interfaces.Integer_64;
      Last_Us     : Interfaces.Integer_64;
      Expires_Us  : Interfaces.Integer_64;
      Abs_Exp_Us  : Interfaces.Integer_64;
      Revoked_Us  : Interfaces.Integer_64;
      T_Stat      : Session_Status;
   begin
      if not Session_Invariant (Entity) then
         Status := PG_Data.Types.Data_Invalid_Metadata;
         return;
      end if;

      Unix_Seconds_To_PG_Micros (Entity.Created_At, Created_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;
      Unix_Seconds_To_PG_Micros (Entity.Last_Seen_At, Last_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;
      Unix_Seconds_To_PG_Micros (Entity.Expires_At, Expires_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;
      Unix_Seconds_To_PG_Micros
        (Entity.Absolute_Expires_At, Abs_Exp_Us, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      PG_Data.Values.Bind_Text
        (Params, Entity.Subject.Data (1 .. Entity.Subject.Length), Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Created_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Last_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Expires_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Timestamptz (Params, Abs_Exp_Us, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      PG_Data.Values.Bind_Bool (Params, Entity.Revoked, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      if Entity.Revoked then
         Unix_Seconds_To_PG_Micros (Entity.Revoked_At, Revoked_Us, T_Stat);
         if T_Stat /= Status_OK then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         PG_Data.Values.Bind_Timestamptz (Params, Revoked_Us, Status);
      else
         PG_Data.Values.Bind_Null
           (Params, PG_Wire.Types.OID_Timestamptz, Status);
      end if;
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;

      if Entity.Has_Metadata then
         PG_Data.Values.Bind_Text
           (Params, Entity.Metadata.Data (1 .. Entity.Metadata.Length),
            Status);
      else
         PG_Data.Values.Bind_Null (Params, PG_Wire.Types.OID_Text, Status);
      end if;
   end Bind_Non_Id_Fields;

   procedure Bind_Session_Insert
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      Bind_Session_Hash (Entity.Token_Hash, Params, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      Bind_Non_Id_Fields (Entity, Params, Status);
   end Bind_Session_Insert;

   procedure Bind_Session_Update
     (Entity : Session_Record;
      Params : in out PG_Data.Values.Param_List;
      Status : out PG_Data.Types.Data_Status)
   is
   begin
      Bind_Non_Id_Fields (Entity, Params, Status);
   end Bind_Session_Update;

   procedure Map_Session_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Entity : out Session_Record;
      Status : out PG_Data.Types.Data_Status)
   is
      Tmp        : Session_Record := Empty_Session;
      Hash_Len   : Natural;
      Subj_Buf   : PG_Wire.Types.Octet_Array (1 .. Max_Subject_Length);
      Subj_Len   : Natural;
      Meta_Buf   : PG_Wire.Types.Octet_Array (1 .. Max_Metadata_Length);
      Meta_Len   : Natural;
      Ts_Us      : Interfaces.Integer_64;
      Is_Null    : Boolean;
      T_Stat     : Session_Status;
   begin
      Entity := Empty_Session;

      --  1: token_hash (BYTEA, exactly 32 bytes, NOT NULL)
      PG_Data.Values.Read_Bytes
        (Row, Data, 1, True, Tmp.Token_Hash, Hash_Len, Is_Null, Status);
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

      --  3: created_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 3, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds (Ts_Us, Tmp.Created_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  4: last_seen_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 4, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds (Ts_Us, Tmp.Last_Seen_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  5: expires_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 5, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds (Ts_Us, Tmp.Expires_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  6: absolute_expires_at (TIMESTAMPTZ, NOT NULL)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 6, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;
      PG_Micros_To_Unix_Seconds (Ts_Us, Tmp.Absolute_Expires_At, T_Stat);
      if T_Stat /= Status_OK then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      --  7: revoked (BOOL, NOT NULL)
      PG_Data.Values.Read_Bool
        (Row, Data, 7, True, Tmp.Revoked, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      elsif Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         return;
      end if;

      --  8: revoked_at (TIMESTAMPTZ, NULLABLE)
      PG_Data.Values.Read_Timestamp
        (Row, Data, 8, True, Ts_Us, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      if Tmp.Revoked then
         if Is_Null then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         PG_Micros_To_Unix_Seconds (Ts_Us, Tmp.Revoked_At, T_Stat);
         if T_Stat /= Status_OK then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
      else
         if not Is_Null then
            Status := PG_Data.Types.Data_Type_Decode_Error;
            return;
         end if;
         Tmp.Revoked_At := 0;
      end if;

      --  9: metadata (TEXT, NULLABLE)
      PG_Data.Values.Read_Bytes
        (Row, Data, 9, True, Meta_Buf, Meta_Len, Is_Null, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      if Is_Null then
         Tmp.Has_Metadata := False;
         Tmp.Metadata     := Empty_Metadata;
      else
         Tmp.Has_Metadata    := True;
         Tmp.Metadata.Length := Meta_Len;
         if Meta_Len > 0 then
            Tmp.Metadata.Data (1 .. Meta_Len) := Meta_Buf (1 .. Meta_Len);
         end if;
      end if;

      if not Session_Invariant (Tmp) then
         Status := PG_Data.Types.Data_Type_Decode_Error;
         return;
      end if;

      Entity := Tmp;
      Status := PG_Data.Types.Data_OK;
   end Map_Session_Row;

   procedure Encode_Delete_Expired_Query
     (Now    : Timestamp_Seconds;
      Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
   is
      Delete_SQL : constant String :=
        "DELETE FROM ""public"".""app_sessions"" " &
        "WHERE ""expires_at"" <= $1 OR ""revoked"" = TRUE";
      Params     : PG_Data.Values.Param_List;
      Now_Us     : Interfaces.Integer_64;
      T_Stat     : Session_Status;
   begin
      Last := 0;
      Unix_Seconds_To_PG_Micros (Now, Now_Us, T_Stat);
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
     (Outcome : PG_Data.Types.Operation_Outcome) return Session_Status
   is
   begin
      case Outcome is
         when PG_Data.Types.Outcome_OK =>
            return Status_OK;
         when PG_Data.Types.Outcome_Not_Found
            | PG_Data.Types.Outcome_Empty =>
            return Status_Cookie_Not_Found;
         when PG_Data.Types.Outcome_Too_Many_Rows
            | PG_Data.Types.Outcome_Constraint_Error
            | PG_Data.Types.Outcome_Backend_Error
            | PG_Data.Types.Outcome_Buffer_Overflow
            | PG_Data.Types.Outcome_Decode_Error
            | PG_Data.Types.Outcome_Protocol_Error =>
            return Status_Store_Error;
      end case;
   end Map_PG_Outcome;

end App_Session_Management_PG.Store;
