--  Implementation of parameterized CRUD SQL builders for PG_Data.

package body PG_Data.CRUD_SQL
  with SPARK_Mode => On
is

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

   procedure Append_Octets
     (SQL    : in out Bounded_SQL;
      Bytes  : Octet_Array;
      Status : out Data_Status)
   is
   begin
      if Bytes'Length > Max_SQL_Length - SQL.Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      for K in 0 .. Bytes'Length - 1 loop
         SQL.Data (SQL.Length + 1 + K) := Bytes (Bytes'First + K);
      end loop;
      SQL.Length := SQL.Length + Bytes'Length;
      Status     := Data_OK;
   end Append_Octets;

   procedure Append_String
     (SQL    : in out Bounded_SQL;
      Text   : String;
      Status : out Data_Status)
   is
   begin
      if Text'Length > Max_SQL_Length - SQL.Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      for K in 0 .. Text'Length - 1 loop
         SQL.Data (SQL.Length + 1 + K) :=
           Octet (Character'Pos (Text (Text'First + K)));
      end loop;
      SQL.Length := SQL.Length + Text'Length;
      Status     := Data_OK;
   end Append_String;

   procedure Append_Quoted_Ident
     (SQL    : in out Bounded_SQL;
      Id     : Bounded_Ident;
      Status : out Data_Status)
   is
   begin
      if Id.Length + 2 > Max_SQL_Length - SQL.Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      SQL.Data (SQL.Length + 1) := Character'Pos ('"');
      SQL.Length                := SQL.Length + 1;
      Append_Octets (SQL, Id.Data (1 .. Id.Length), Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, """", Status);
   end Append_Quoted_Ident;

   procedure Append_Placeholder
     (SQL    : in out Bounded_SQL;
      Index  : Positive;
      Status : out Data_Status)
   is
      Tens : constant Natural := Index / 10;
      Ones : constant Natural := Index mod 10;
   begin
      if Index >= 10 then
         declare
            Buf : constant String (1 .. 3) :=
              [1 => '$',
               2 => Character'Val (Character'Pos ('0') + Tens),
               3 => Character'Val (Character'Pos ('0') + Ones)];
         begin
            Append_String (SQL, Buf, Status);
         end;
      else
         declare
            Buf : constant String (1 .. 2) :=
              [1 => '$',
               2 => Character'Val (Character'Pos ('0') + Ones)];
         begin
            Append_String (SQL, Buf, Status);
         end;
      end if;
   end Append_Placeholder;

   procedure Append_Table_Ref
     (SQL    : in out Bounded_SQL;
      Meta   : Entity_Metadata;
      Status : out Data_Status)
   is
   begin
      Append_Quoted_Ident (SQL, Meta.Schema_Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (SQL, ".", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (SQL, Meta.Table_Name, Status);
   end Append_Table_Ref;

   procedure Append_All_Columns
     (SQL    : in out Bounded_SQL;
      Meta   : Entity_Metadata;
      Status : out Data_Status)
   is
      Init_Len : constant SQL_Length := SQL.Length with Ghost;
   begin
      Append_Quoted_Ident (SQL, Meta.Columns (1).Name, Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 2 .. Meta.Column_Count loop
         pragma Loop_Invariant (SQL.Length >= Init_Len + 3);
         Append_String (SQL, ", ", Status);
         if Status /= Data_OK then
            return;
         end if;
         Append_Quoted_Ident (SQL, Meta.Columns (I).Name, Status);
         if Status /= Data_OK then
            return;
         end if;
      end loop;
      Status := Data_OK;
   end Append_All_Columns;

   procedure Build_Insert_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf        : Bounded_SQL := Empty_SQL;
      Param_Ord  : Natural := 0;
      First_Col  : Boolean := True;
   begin
      SQL := Empty_SQL;
      Append_String (Buf, "INSERT INTO ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " (", Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 1 .. Meta.Column_Count loop
         pragma Loop_Invariant (Buf.Length >= 1);
         if not (Meta.Auto_Generated_Id and then I = Meta.Id_Index) then
            if not First_Col then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            First_Col := False;
            Append_Quoted_Ident (Buf, Meta.Columns (I).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;
      end loop;

      Append_String (Buf, ") VALUES (", Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 1 .. Meta.Column_Count loop
         pragma Loop_Invariant (Param_Ord < I);
         pragma Loop_Invariant (Buf.Length >= 1);
         if not (Meta.Auto_Generated_Id and then I = Meta.Id_Index) then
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

      Append_String (Buf, ") RETURNING ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Insert_SQL;

   procedure Build_Find_By_Id_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;
      Append_String (Buf, "SELECT ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Meta.Id_Index).Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = $1", Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Find_By_Id_SQL;

   procedure Build_Update_SQL
     (Meta   : Entity_Metadata;
      SQL    : out Bounded_SQL;
      Status : out Data_Status)
   is
      Buf       : Bounded_SQL := Empty_SQL;
      Param_Ord : Positive := 1;
      First_Set : Boolean := True;
   begin
      SQL := Empty_SQL;
      if Meta.Column_Count < 2 then
         Status := Data_Invalid_Metadata;
         return;
      end if;

      Append_String (Buf, "UPDATE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " SET ", Status);
      if Status /= Data_OK then
         return;
      end if;

      for I in 1 .. Meta.Column_Count loop
         pragma Loop_Invariant
           (if I <= Meta.Id_Index then Param_Ord = I
            else Param_Ord = I - 1);
         pragma Loop_Invariant (Buf.Length >= 1);
         if I /= Meta.Id_Index then
            if not First_Set then
               Append_String (Buf, ", ", Status);
               if Status /= Data_OK then
                  return;
               end if;
            end if;
            First_Set := False;
            Append_Quoted_Ident (Buf, Meta.Columns (I).Name, Status);
            if Status /= Data_OK then
               return;
            end if;
            Append_String (Buf, " = ", Status);
            if Status /= Data_OK then
               return;
            end if;
            Param_Ord := Param_Ord + 1;
            Append_Placeholder (Buf, Param_Ord, Status);
            if Status /= Data_OK then
               return;
            end if;
         end if;
      end loop;

      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Meta.Id_Index).Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = $1 RETURNING ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Update_SQL;

   procedure Build_Delete_SQL
     (Meta   : Entity_Metadata;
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
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " WHERE ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Meta.Id_Index).Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " = $1", Status);
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Delete_SQL;

   procedure Build_Find_All_SQL
     (Meta      : Entity_Metadata;
      Direction : Sort_Direction;
      SQL       : out Bounded_SQL;
      Status    : out Data_Status)
   is
      Buf : Bounded_SQL := Empty_SQL;
   begin
      SQL := Empty_SQL;
      Append_String (Buf, "SELECT ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_All_Columns (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " FROM ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Table_Ref (Buf, Meta, Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_String (Buf, " ORDER BY ", Status);
      if Status /= Data_OK then
         return;
      end if;
      Append_Quoted_Ident (Buf, Meta.Columns (Meta.Id_Index).Name, Status);
      if Status /= Data_OK then
         return;
      end if;
      if Direction = Sort_Asc then
         Append_String (Buf, " ASC LIMIT $1 OFFSET $2", Status);
      else
         Append_String (Buf, " DESC LIMIT $1 OFFSET $2", Status);
      end if;
      if Status /= Data_OK then
         return;
      end if;

      SQL    := Buf;
      Status := Data_OK;
   end Build_Find_All_SQL;

end PG_Data.CRUD_SQL;
