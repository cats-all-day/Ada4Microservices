--  Jakarta Data CrudRepository-equivalent generic Sans-I/O repository for
--  PostgreSQL using pooler-safe unnamed Extended Query framing, statically
--  bounded pagination, and strict ReadyForQuery transaction status surfacing.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Data.Types;    use PG_Data.Types;
with PG_Data.Values;   use PG_Data.Values;
with PG_Data.Schema;   use PG_Data.Schema;
with PG_Data.CRUD_SQL; use PG_Data.CRUD_SQL;

generic
   type Entity_Type is private;
   Default_Entity : Entity_Type;
   type Id_Type is private;
   Max_Page_Size  : Positive;
   Metadata       : Entity_Metadata;
   with procedure Bind_Id
     (Id     : Id_Type;
      Params : in out Param_List;
      Status : out Data_Status);
   with procedure Bind_Insert_Params
     (Entity : Entity_Type;
      Params : in out Param_List;
      Status : out Data_Status);
   with procedure Bind_Update_Params
     (Entity : Entity_Type;
      Params : in out Param_List;
      Status : out Data_Status);
   with procedure Map_Entity
     (Row    : Row_View;
      Data   : Octet_Array;
      Entity : out Entity_Type;
      Status : out Data_Status);
package PG_Data.Repository
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   subtype Page_Size_Type is Positive range 1 .. Max_Page_Size;
   subtype Page_Count_Type is Natural range 0 .. Max_Page_Size;
   subtype Page_Index is Positive range 1 .. Max_Page_Size;
   type Page_Item_Array is array (Page_Index) of Entity_Type;

   type Entity_Result is record
      Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
      Status        : Data_Status        := Data_Incomplete_Response;
      Has_Ready     : Boolean            := False;
      Tx_Status     : Transaction_Status := Tx_Idle;
      Entity        : Entity_Type        := Default_Entity;
      Backend_Error : Backend_Error_Info :=
        (Has_Error       => False,
         SQLSTATE        => Empty_SQLSTATE,
         Constraint_Kind => Constraint_None,
         Severity        => (Length => 0, Data => [others => 0]),
         Message         => (Length => 0, Data => [others => 0]),
         Detail          => (Length => 0, Data => [others => 0]),
         Constraint_Name => (Length => 0, Data => [others => 0]),
         Table_Name      => (Length => 0, Data => [others => 0]),
         Column_Name     => (Length => 0, Data => [others => 0]),
         Truncated       => False);
   end record;

   type Delete_Result is record
      Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
      Status        : Data_Status        := Data_Incomplete_Response;
      Has_Ready     : Boolean            := False;
      Tx_Status     : Transaction_Status := Tx_Idle;
      Deleted_Count : UInt64             := 0;
      Backend_Error : Backend_Error_Info :=
        (Has_Error       => False,
         SQLSTATE        => Empty_SQLSTATE,
         Constraint_Kind => Constraint_None,
         Severity        => (Length => 0, Data => [others => 0]),
         Message         => (Length => 0, Data => [others => 0]),
         Detail          => (Length => 0, Data => [others => 0]),
         Constraint_Name => (Length => 0, Data => [others => 0]),
         Table_Name      => (Length => 0, Data => [others => 0]),
         Column_Name     => (Length => 0, Data => [others => 0]),
         Truncated       => False);
   end record;

   type Page_Result is record
      Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
      Status        : Data_Status        := Data_Incomplete_Response;
      Has_Ready     : Boolean            := False;
      Tx_Status     : Transaction_Status := Tx_Idle;
      Page_Number   : Positive           := 1;
      Page_Size     : Page_Size_Type     := 1;
      Item_Count    : Page_Count_Type    := 0;
      Items         : Page_Item_Array    := [others => Default_Entity];
      Has_Next      : Boolean            := False;
      Has_Previous  : Boolean            := False;
      Backend_Error : Backend_Error_Info :=
        (Has_Error       => False,
         SQLSTATE        => Empty_SQLSTATE,
         Constraint_Kind => Constraint_None,
         Severity        => (Length => 0, Data => [others => 0]),
         Message         => (Length => 0, Data => [others => 0]),
         Detail          => (Length => 0, Data => [others => 0]),
         Constraint_Name => (Length => 0, Data => [others => 0]),
         Table_Name      => (Length => 0, Data => [others => 0]),
         Column_Name     => (Length => 0, Data => [others => 0]),
         Truncated       => False);
   end record;

   --  Read-only schema validation against Metadata.
   procedure Encode_Validate_Schema
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Validate_Schema_Response
     (Buffer   : Octet_Array;
      Result   : out Schema_Validation_Result;
      Consumed : out Byte_Count)
     with Pre  => Is_Valid_Entity_Metadata (Metadata),
          Post =>
            (Result.Kind /= Schema_Protocol_Error) = Result.Has_Ready
            and then Consumed <= Buffer'Length;

   --  Insert (explicit or auto-generated ID via RETURNING).
   procedure Encode_Insert
     (Entity : Entity_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Insert_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

   --  Find_By_Id.
   procedure Encode_Find_By_Id
     (Id     : Id_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Find_By_Id_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

   --  Update (WHERE <id> = $1 SET non-id cols = $2..$N RETURNING all cols).
   procedure Encode_Update
     (Id     : Id_Type;
      Entity : Entity_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata)
                  and then Metadata.Column_Count >= 2,
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Update_Response
     (Buffer   : Octet_Array;
      Result   : out Entity_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

   --  Delete by ID.
   procedure Encode_Delete
     (Id     : Id_Type;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata),
          Post =>
            (if Status = Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Delete_Response
     (Buffer   : Octet_Array;
      Result   : out Delete_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

   --  Paginated Find_All with statically bounded page size.
   procedure Encode_Find_All
     (Req    : Page_Request;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Metadata)
                  and then Is_Valid_Page_Request (Req, Max_Page_Size),
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Find_All_Response
     (Req      : Page_Request;
      Buffer   : Octet_Array;
      Result   : out Page_Result;
      Consumed : out Byte_Count)
     with Pre  => Is_Valid_Page_Request (Req, Max_Page_Size),
          Post =>
            (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
            and then Consumed <= Buffer'Length
            and then (if Result.Outcome = Outcome_Empty then
                        Result.Item_Count = 0)
            and then (if Result.Outcome = Outcome_OK then
                        Result.Item_Count >= 1);

end PG_Data.Repository;
