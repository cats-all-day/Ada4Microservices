--  Pure SPARK Gold implementation of Vault_Schema.

with PG_Data.Values;
with PG_Data.CRUD_SQL;
with App_Session_Management_PG.Store;
with One_Time_Code_PG.Store;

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

   Col_Id : constant PG_Data.Types.Bounded_Ident :=
     (Length => 2,
      Data   => [1 => Character'Pos ('i'), 2 => Character'Pos ('d'),
                 others => 0]);

   Col_Owner : constant PG_Data.Types.Bounded_Ident :=
     (Length => 5,
      Data   =>
        [1 => Character'Pos ('o'), 2 => Character'Pos ('w'),
         3 => Character'Pos ('n'), 4 => Character'Pos ('e'),
         5 => Character'Pos ('r'), others => 0]);

   Col_Title : constant PG_Data.Types.Bounded_Ident :=
     (Length => 5,
      Data   =>
        [1 => Character'Pos ('t'), 2 => Character'Pos ('i'),
         3 => Character'Pos ('t'), 4 => Character'Pos ('l'),
         5 => Character'Pos ('e'), others => 0]);

   Col_Body : constant PG_Data.Types.Bounded_Ident :=
     (Length => 4,
      Data   =>
        [1 => Character'Pos ('b'), 2 => Character'Pos ('o'),
         3 => Character'Pos ('d'), 4 => Character'Pos ('y'),
         others => 0]);

   Col_Enrichment_Tag : constant PG_Data.Types.Bounded_Ident :=
     (Length => 14,
      Data   =>
        [1  => Character'Pos ('e'), 2  => Character'Pos ('n'),
         3  => Character'Pos ('r'), 4  => Character'Pos ('i'),
         5  => Character'Pos ('c'), 6  => Character'Pos ('h'),
         7  => Character'Pos ('m'), 8  => Character'Pos ('e'),
         9  => Character'Pos ('n'), 10 => Character'Pos ('t'),
         11 => Character'Pos ('_'), 12 => Character'Pos ('t'),
         13 => Character'Pos ('a'), 14 => Character'Pos ('g'),
         others => 0]);

   Col_Risk_Score : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('r'), 2  => Character'Pos ('i'),
         3  => Character'Pos ('s'), 4  => Character'Pos ('k'),
         5  => Character'Pos ('_'), 6  => Character'Pos ('s'),
         7  => Character'Pos ('c'), 8  => Character'Pos ('o'),
         9  => Character'Pos ('r'), 10 => Character'Pos ('e'),
         others => 0]);

   Col_Created_At : constant PG_Data.Types.Bounded_Ident :=
     (Length => 10,
      Data   =>
        [1  => Character'Pos ('c'), 2  => Character'Pos ('r'),
         3  => Character'Pos ('e'), 4  => Character'Pos ('a'),
         5  => Character'Pos ('t'), 6  => Character'Pos ('e'),
         7  => Character'Pos ('d'), 8  => Character'Pos ('_'),
         9  => Character'Pos ('a'), 10 => Character'Pos ('t'),
         others => 0]);

   Table_Vault_Items : constant PG_Data.Types.Bounded_Ident :=
     (Length => 11,
      Data   =>
        [1  => Character'Pos ('v'), 2  => Character'Pos ('a'),
         3  => Character'Pos ('u'), 4  => Character'Pos ('l'),
         5  => Character'Pos ('t'), 6  => Character'Pos ('_'),
         7  => Character'Pos ('i'), 8  => Character'Pos ('t'),
         9  => Character'Pos ('e'), 10 => Character'Pos ('m'),
         11 => Character'Pos ('s'), others => 0]);

   Vault_Items_Table : constant PG_Data.Schema.Expected_Table :=
     (Schema_Name  => App_Session_Management_PG.Store.Default_Schema_Name,
      Table_Name   => Table_Vault_Items,
      Column_Count => 7,
      Columns      =>
        [1 => (Name         => Col_Id,
               Expected_OID => PG_Wire.Types.OID_Int8,
               Nullable     => False),
         2 => (Name         => Col_Owner,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => False),
         3 => (Name         => Col_Title,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => False),
         4 => (Name         => Col_Body,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => False),
         5 => (Name         => Col_Enrichment_Tag,
               Expected_OID => PG_Wire.Types.OID_Text,
               Nullable     => False),
         6 => (Name         => Col_Risk_Score,
               Expected_OID => PG_Wire.Types.OID_Int4,
               Nullable     => False),
         7 => (Name         => Col_Created_At,
               Expected_OID => PG_Wire.Types.OID_Timestamptz,
               Nullable     => False),
         others =>
           (Name         => PG_Data.Types.Empty_Ident,
            Expected_OID => PG_Wire.Types.OID_Unspecified,
            Nullable     => False)]);

   function Build_Demo_Expected_Schema return PG_Data.Schema.Expected_Schema is
      S : PG_Data.Schema.Expected_Schema;
   begin
      S.Table_Count := 3;
      S.Tables (1)  :=
        From_CRUD_Meta
          (App_Session_Management_PG.Store.Session_Table_Metadata);
      S.Tables (2)  :=
        From_CRUD_Meta (One_Time_Code_PG.Store.Challenge_Table_Metadata);
      S.Tables (3)  := Vault_Items_Table;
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

   procedure Encode_Find_Latest_OTP_By_Subject
     (Subject : One_Time_Code.Types.Bounded_Subject;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String
          ("SELECT ""id"",""subject"",""kind"",""code_hash"",""created_at"","
           & """expires_at"",""attempt_count"",""max_attempts"",""consumed"","
           & """consumed_at"" FROM ""public"".""otp_challenges"" "
           & "WHERE ""subject"" = $1 ORDER BY ""created_at"" DESC LIMIT 1");
      Params  : PG_Data.Values.Param_List;
      Sub_Str : String (1 .. Subject.Length) := [others => ' '];
   begin
      Last := 0;
      for I in 1 .. Subject.Length loop
         Sub_Str (I) := Character'Val (Subject.Data (I));
      end loop;
      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_String (Params, Sub_Str, Status);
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
   end Encode_Find_Latest_OTP_By_Subject;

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
