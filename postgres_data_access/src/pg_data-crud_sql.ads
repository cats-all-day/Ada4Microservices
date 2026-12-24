--  Entity metadata, bounded pagination requests, and parameterized CRUD SQL
--  builders using validated quoted identifiers and $1..$N placeholders.

with PG_Wire.Types; use PG_Wire.Types;
with PG_Data.Types;  use PG_Data.Types;
with PG_Data.Schema; use PG_Data.Schema;

package PG_Data.CRUD_SQL
  with Pure, SPARK_Mode => On
is

   Max_Allowed_Page_Size   : constant := 10_000;
   Max_Allowed_Page_Number : constant := 1_000_000;

   type Entity_Metadata is record
      Schema_Name       : Bounded_Ident :=
        (Length => 0, Data => [others => 0]);
      Table_Name        : Bounded_Ident :=
        (Length => 0, Data => [others => 0]);
      Column_Count      : Column_Count_Type := 0;
      Columns           : Expected_Column_Array :=
        [others =>
           (Name         => (Length => 0, Data => [others => 0]),
            Expected_OID => OID_Unspecified,
            Nullable     => False)];
      Id_Index          : Column_Index := 1;
      Auto_Generated_Id : Boolean      := False;
   end record;

   function To_Expected_Table (Meta : Entity_Metadata) return Expected_Table is
     ((Schema_Name  => Meta.Schema_Name,
       Table_Name   => Meta.Table_Name,
       Column_Count => Meta.Column_Count,
       Columns      => Meta.Columns));

   function Is_Valid_Entity_Metadata (Meta : Entity_Metadata) return Boolean
   is
     (Is_Valid_Expected_Table (To_Expected_Table (Meta))
      and then Meta.Id_Index <= Meta.Column_Count
      and then (if Meta.Auto_Generated_Id then Meta.Column_Count >= 2));

   type Sort_Direction is (Sort_Asc, Sort_Desc);

   type Page_Request is record
      Page_Number : Positive       := 1;
      Page_Size   : Positive       := 10;
      Direction   : Sort_Direction := Sort_Asc;
   end record;

   function Is_Valid_Page_Request
     (Req           : Page_Request;
      Max_Page_Size : Positive) return Boolean
   is
     (Max_Page_Size <= Max_Allowed_Page_Size
      and then Req.Page_Size <= Max_Page_Size
      and then Req.Page_Number <= Max_Allowed_Page_Number);

   --  Reusable bounded SQL fragment builders with validated identifiers.
   procedure Append_Octets
     (SQL    : in out Bounded_SQL;
      Bytes  : Octet_Array;
      Status : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          SQL.Length = SQL.Length'Old + Bytes'Length
        else
          Status = Data_Buffer_Overflow);

   procedure Append_String
     (SQL    : in out Bounded_SQL;
      Text   : String;
      Status : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          SQL.Length = SQL.Length'Old + Text'Length
        else
          Status = Data_Buffer_Overflow);

   procedure Append_Quoted_Ident
     (SQL    : in out Bounded_SQL;
      Id     : Bounded_Ident;
      Status : out Data_Status)
     with Pre  => Is_Valid_Ident (Id),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 3
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Placeholder
     (SQL    : in out Bounded_SQL;
      Index  : Positive;
      Status : out Data_Status)
     with Pre  => Index <= Max_Params,
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 2
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Schema_Table
     (SQL         : in out Bounded_SQL;
      Schema_Name : Bounded_Ident;
      Table_Name  : Bounded_Ident;
      Status      : out Data_Status)
     with Pre  => Is_Valid_Ident (Schema_Name)
                  and then Is_Valid_Ident (Table_Name),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 7
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Table_Ref
     (SQL    : in out Bounded_SQL;
      Meta   : Entity_Metadata;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 7
             else
               Status = Data_Buffer_Overflow);

   procedure Append_Qualified_Column
     (SQL      : in out Bounded_SQL;
      Alias    : Bounded_Ident;
      Col_Name : Bounded_Ident;
      Status   : out Data_Status)
     with Pre  => Is_Valid_Ident (Alias) and then Is_Valid_Ident (Col_Name),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 7
             else
               Status = Data_Buffer_Overflow);

   procedure Append_All_Columns
     (SQL    : in out Bounded_SQL;
      Meta   : Entity_Metadata;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 3
             else
               Status = Data_Buffer_Overflow);

   procedure Append_All_Qualified_Columns
     (SQL    : in out Bounded_SQL;
      Alias  : Bounded_Ident;
      Meta   : Entity_Metadata;
      Status : out Data_Status)
     with Pre  => Is_Valid_Ident (Alias)
                  and then Is_Valid_Entity_Metadata (Meta),
          Post =>
            (if Status = Data_OK then
               SQL.Length >= SQL.Length'Old + 7
             else
               Status = Data_Buffer_Overflow);

   procedure Build_Insert_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   procedure Build_Find_By_Id_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   procedure Build_Update_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post => (if Status = Data_OK then
                     SQL.Length >= 1 and then Meta.Column_Count >= 2
                   else
                     SQL.Length = 0);

   procedure Build_Delete_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

   procedure Build_Find_All_SQL
     (Meta      : Entity_Metadata;
      Direction : Sort_Direction;
      SQL       : out Bounded_SQL;
      Status    : out Data_Status)
     with Pre  => Is_Valid_Entity_Metadata (Meta),
          Post => (if Status = Data_OK then SQL.Length >= 1
                   else SQL.Length = 0);

end PG_Data.CRUD_SQL;
