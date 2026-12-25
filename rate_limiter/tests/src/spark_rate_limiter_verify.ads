--  SPARK_Mode => On verification unit instantiating Rate_Limiter generics so
--  GNATprove proves every VC inside generic bodies (Memory_Table and Limiter).

with Interfaces;
with Rate_Limiter.Types; use Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;

package Spark_Rate_Limiter_Verify
  with SPARK_Mode => On
is
   package Small_Table is new Rate_Limiter.Memory_Table (Max_Entries => 4);
   package Large_Table is new Rate_Limiter.Memory_Table (Max_Entries => 256);

   package Small_Limiter is new Rate_Limiter.Limiter
     (Backend_State => Small_Table.Rate_Table,
      State_Valid   => Small_Table.Table_Invariant,
      Execute_Check => Small_Table.Check_And_Record);

   package Large_Limiter is new Rate_Limiter.Limiter
     (Backend_State => Large_Table.Rate_Table,
      State_Valid   => Large_Table.Table_Invariant,
      Execute_Check => Large_Table.Check_And_Record);

   procedure Exercise_Small
     (T           : in out Small_Table.Rate_Table;
      Key_Text    : String;
      Scope       : String;
      Subject     : String;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      D1          : out Rate_Decision;
      D2          : out Rate_Decision;
      D3          : out Rate_Decision;
      Purged      : out Small_Table.Entry_Count)
     with Pre => Small_Table.Table_Invariant (T)
                 and then Now_Seconds in 0 .. Max_Timestamp_Seconds;

   procedure Exercise_Large
     (T           : in out Large_Table.Rate_Table;
      Key         : Rate_Key;
      Rule        : Rate_Policy;
      Now_Seconds : Interfaces.Integer_64;
      Decision    : out Rate_Decision)
     with Pre => Large_Table.Table_Invariant (T);

end Spark_Rate_Limiter_Verify;
