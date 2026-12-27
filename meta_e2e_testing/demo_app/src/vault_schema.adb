--  Pure SPARK Gold implementation of Vault_Schema using generated
--  Vault_Tables.Vault_Items_Table.

with JSON_Binder.Types;
with PG_Data.Values;
with PG_Data.CRUD_SQL;
with App_Session_Management_PG.Store;
with One_Time_Code_PG.Store;
with Vault_Tables;

package body Vault_Schema
  with SPARK_Mode => On
is
   use type PG_Data.Types.Bounded_Ident;
   use type PG_Wire.Types.OID;

   function Make_Ident (S : String) return PG_Data.Types.Bounded_Ident is
      Res : PG_Data.Types.Bounded_Ident := PG_Data.Types.Empty_Ident;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         pragma Loop_Invariant (Res.Length = S'Length);
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              Res.Data (K) =
                PG_Wire.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
         Res.Data (I) :=
           PG_Wire.Types.Octet (Character'Pos (S (S'First + (I - 1))));
      end loop;
      return Res;
   end Make_Ident;

   function From_CRUD_Meta
     (Meta : PG_Data.CRUD_SQL.Entity_Metadata)
      return PG_Data.Schema.Expected_Table
     with Pre  => PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata (Meta),
          Post =>
            PG_Data.Schema.Is_Valid_Expected_Table (From_CRUD_Meta'Result);

   function From_CRUD_Meta
     (Meta : PG_Data.CRUD_SQL.Entity_Metadata)
      return PG_Data.Schema.Expected_Table
   is
      T : PG_Data.Schema.Expected_Table;
   begin
      T.Schema_Name  := Meta.Schema_Name;
      T.Table_Name   := Meta.Table_Name;
      T.Column_Count := Meta.Column_Count;
      for I in 1 .. Meta.Column_Count loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              T.Columns (K).Name = Meta.Columns (K).Name
              and then T.Columns (K).Expected_OID =
                         Meta.Columns (K).Expected_OID
              and then T.Columns (K).Nullable = Meta.Columns (K).Nullable);
         T.Columns (I) :=
           (Name         => Meta.Columns (I).Name,
            Expected_OID => Meta.Columns (I).Expected_OID,
            Nullable     => Meta.Columns (I).Nullable);
      end loop;
      return T;
   end From_CRUD_Meta;

   function Build_Demo_Expected_Schema return PG_Data.Schema.Expected_Schema is
      S : PG_Data.Schema.Expected_Schema;
   begin
      S.Table_Count := 3;
      S.Tables (1)  :=
        From_CRUD_Meta
          (App_Session_Management_PG.Store.Session_Table_Metadata);
      S.Tables (2)  :=
        From_CRUD_Meta (One_Time_Code_PG.Store.Challenge_Table_Metadata);
      S.Tables (3)  := Vault_Tables.Vault_Items_Table;
      return S;
   end Build_Demo_Expected_Schema;

   procedure Map_Int64_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out Interfaces.Integer_64;
      Status : out PG_Data.Types.Data_Status)
   is
      Is_Null : Boolean;
   begin
      PG_Data.Values.Read_Int64
        (Row, Data, 1, Allow_Null => False,
         Value => Item, Is_Null => Is_Null, Status => Status);
      if Status = PG_Data.Types.Data_OK and then Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
         Item   := 0;
      end if;
   end Map_Int64_Row;

   procedure Map_Vault_Item_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out Vault_Item_Row;
      Status : out PG_Data.Types.Data_Status)
   is
      Is_Null   : Boolean;
      Owner_Buf : String (1 .. Vault_DTO.Max_Email_Len);
      Owner_Len : Natural;
      Title_Buf : String (1 .. Vault_DTO.Max_Title_Len);
      Title_Len : Natural;
      Tag_Buf   : String (1 .. Vault_DTO.Max_Tag_Len);
      Tag_Len   : Natural;
      B_Stat    : JSON_Binder.Types.Bind_Status;
   begin
      Item := Default_Vault_Item_Row;
      PG_Data.Values.Read_Int64
        (Row, Data, 1, Allow_Null => False,
         Value => Item.ID, Is_Null => Is_Null, Status => Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         if Status = PG_Data.Types.Data_OK then
            Status := PG_Data.Types.Data_Unexpected_Null;
         end if;
         return;
      end if;

      PG_Data.Values.Read_Text
        (Row, Data, 2, Allow_Null => False,
         Dest => Owner_Buf, Len => Owner_Len,
         Is_Null => Is_Null, Status => Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         if Status = PG_Data.Types.Data_OK then
            Status := PG_Data.Types.Data_Unexpected_Null;
         end if;
         return;
      end if;
      Vault_DTO.Email_Strings.From_String
        (Owner_Buf (1 .. Owner_Len), Item.Owner, B_Stat);
      if not JSON_Binder.Types.Is_OK (B_Stat) then
         Status := PG_Data.Types.Data_Buffer_Overflow;
         return;
      end if;

      PG_Data.Values.Read_Text
        (Row, Data, 3, Allow_Null => False,
         Dest => Title_Buf, Len => Title_Len,
         Is_Null => Is_Null, Status => Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         if Status = PG_Data.Types.Data_OK then
            Status := PG_Data.Types.Data_Unexpected_Null;
         end if;
         return;
      end if;
      Vault_DTO.Title_Strings.From_String
        (Title_Buf (1 .. Title_Len), Item.Title, B_Stat);
      if not JSON_Binder.Types.Is_OK (B_Stat) then
         Status := PG_Data.Types.Data_Buffer_Overflow;
         return;
      end if;

      PG_Data.Values.Read_Text
        (Row, Data, 4, Allow_Null => False,
         Dest => Tag_Buf, Len => Tag_Len,
         Is_Null => Is_Null, Status => Status);
      if Status /= PG_Data.Types.Data_OK or else Is_Null then
         if Status = PG_Data.Types.Data_OK then
            Status := PG_Data.Types.Data_Unexpected_Null;
         end if;
         return;
      end if;
      Vault_DTO.Tag_Strings.From_String
        (Tag_Buf (1 .. Tag_Len), Item.Enrichment_Tag, B_Stat);
      if not JSON_Binder.Types.Is_OK (B_Stat) then
         Status := PG_Data.Types.Data_Buffer_Overflow;
         return;
      end if;

      PG_Data.Values.Read_Int32
        (Row, Data, 5, Allow_Null => False,
         Value => Item.Risk_Score, Is_Null => Is_Null, Status => Status);
      if Status = PG_Data.Types.Data_OK and then Is_Null then
         Status := PG_Data.Types.Data_Unexpected_Null;
      end if;
   end Map_Vault_Item_Row;

   procedure Encode_Insert_Vault_Item
     (Owner          : String;
      Title          : String;
      Body_Text      : String;
      Enrichment_Tag : String;
      Risk_Score     : Interfaces.Integer_32;
      Output         : in out PG_Wire.Types.Octet_Array;
      Last           : out PG_Wire.Types.Byte_Count;
      Status         : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String
          ("INSERT INTO ""public"".""vault_items"" "
           & "(""owner"",""title"",""body"",""enrichment_tag"",""risk_score"")"
           & " VALUES ($1,$2,$3,$4,$5) RETURNING ""id""::int8");
      Params  : PG_Data.Values.Param_List;
   begin
      Last := 0;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_String (Params, Owner, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Values.Bind_String (Params, Title, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Values.Bind_String (Params, Body_Text, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Values.Bind_String (Params, Enrichment_Tag, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Values.Bind_Int32 (Params, Risk_Score, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => Output,
         Last          => Last,
         Status        => Status,
         Result_Format => PG_Wire.Types.Format_Binary);
   end Encode_Insert_Vault_Item;

   procedure Encode_Find_Vault_Item_By_ID
     (Item_ID : Interfaces.Integer_64;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String
          ("SELECT ""id""::int8,""owner""::text,""title""::text,"
           & """enrichment_tag""::text,""risk_score""::int4 "
           & "FROM ""public"".""vault_items"" WHERE ""id"" = $1");
      Params  : PG_Data.Values.Param_List;
   begin
      Last := 0;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_Int64 (Params, Item_ID, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => Output,
         Last          => Last,
         Status        => Status,
         Result_Format => PG_Wire.Types.Format_Binary);
   end Encode_Find_Vault_Item_By_ID;

   procedure Encode_Count_Items_Filtered
     (Owner    : String;
      Min_Risk : Interfaces.Integer_32;
      Output   : in out PG_Wire.Types.Octet_Array;
      Last     : out PG_Wire.Types.Byte_Count;
      Status   : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String
          ("SELECT COUNT(*)::int8 FROM ""public"".""vault_items"" "
           & "WHERE ""owner"" = $1 AND ""risk_score"" >= $2");
      Params  : PG_Data.Values.Param_List;
   begin
      Last := 0;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_String (Params, Owner, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Values.Bind_Int32 (Params, Min_Risk, Status);
      if Status /= PG_Data.Types.Data_OK then
         return;
      end if;
      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => Output,
         Last          => Last,
         Status        => Status,
         Result_Format => PG_Wire.Types.Format_Binary);
   end Encode_Count_Items_Filtered;

   procedure Encode_Count_Vault_Items
     (Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String
          ("SELECT COUNT(*)::int8 FROM ""public"".""vault_items""");
      Params  : PG_Data.Values.Param_List;
   begin
      PG_Data.Values.Clear (Params);
      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => Output,
         Last          => Last,
         Status        => Status,
         Result_Format => PG_Wire.Types.Format_Binary);
   end Encode_Count_Vault_Items;

end Vault_Schema;
