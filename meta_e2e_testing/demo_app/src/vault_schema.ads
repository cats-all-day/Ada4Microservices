--  Pure SPARK Gold schema validation metadata (PG_Data.Schema) and custom
--  parameterized queries for vault_api against PostgreSQL 19.

with Interfaces;
with PG_Wire.Types;
with PG_Data.Types;
with PG_Data.Schema;
with PG_Data.Query;
with One_Time_Code.Types;

package Vault_Schema
  with SPARK_Mode => On
is
   use type PG_Wire.Types.Octet;
   use type PG_Data.Types.Data_Status;

   function Make_Ident (S : String) return PG_Data.Types.Bounded_Ident
     with Pre  => S'Length in 1 .. PG_Data.Types.Max_Ident_Length,
          Post => Make_Ident'Result.Length = S'Length
                  and then
                    (for all K in 1 .. S'Length =>
                       Make_Ident'Result.Data (K) =
                         PG_Wire.Types.Octet
                           (Character'Pos (S (S'First + (K - 1)))));

   function Build_Demo_Expected_Schema return PG_Data.Schema.Expected_Schema
     with Post =>
       PG_Data.Schema.Is_Valid_Expected_Schema
         (Build_Demo_Expected_Schema'Result)
       and then Build_Demo_Expected_Schema'Result.Table_Count = 3;

   procedure Map_Int64_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out Interfaces.Integer_64;
      Status : out PG_Data.Types.Data_Status)
     with Pre => PG_Data.Types.Row_Spans_In_Bounds (Row, Data);

   package Int64_Single_Query is new PG_Data.Query.Single_Query
     (Row_Type    => Interfaces.Integer_64,
      Default_Row => 0,
      Map_Row     => Map_Int64_Row);

   procedure Encode_Find_Latest_OTP_By_Subject
     (Subject : One_Time_Code.Types.Bounded_Subject;
      Output  : in out PG_Wire.Types.Octet_Array;
      Last    : out PG_Wire.Types.Byte_Count;
      Status  : out PG_Data.Types.Data_Status)
     with Pre  => One_Time_Code.Types.Is_Valid_Subject (Subject),
          Post =>
            (if Status = PG_Data.Types.Data_OK then
               Last >= 41 and then Last <= Output'Length
             else
               Last = 0);

   procedure Encode_Insert_Vault_Item
     (Owner          : String;
      Title          : String;
      Body_Text      : String;
      Enrichment_Tag : String;
      Risk_Score     : Interfaces.Integer_32;
      Output         : in out PG_Wire.Types.Octet_Array;
      Last           : out PG_Wire.Types.Byte_Count;
      Status         : out PG_Data.Types.Data_Status)
     with Post =>
       (if Status = PG_Data.Types.Data_OK then
          Last >= 41 and then Last <= Output'Length
        else
          Last = 0);

   procedure Encode_Count_Vault_Items
     (Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
     with Post =>
       (if Status = PG_Data.Types.Data_OK then
          Last >= 41 and then Last <= Output'Length
        else
          Last = 0);

end Vault_Schema;
