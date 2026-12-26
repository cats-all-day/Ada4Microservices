--  SPARK_Mode => On verification harness instantiating TTL_Cache.Table so
--  GNATprove formally proves every VC inside the generic body.

with Interfaces;
with TTL_Cache.Types; use TTL_Cache.Types;
with TTL_Cache.Table;

package Spark_TTL_Cache_Verify
  with SPARK_Mode => On
is
   type DNS_IPv4_Record is record
      Addr : Interfaces.Unsigned_32 := 0;
   end record;

   Empty_DNS_Record : constant DNS_IPv4_Record := (Addr => 0);

   package Small_Int_Cache is new TTL_Cache.Table
     (Value_Type  => Natural,
      Empty_Value => 0,
      Max_Entries => 4);

   package DNS_Cache is new TTL_Cache.Table
     (Value_Type  => DNS_IPv4_Record,
      Empty_Value => Empty_DNS_Record,
      Max_Entries => 64);

   procedure Exercise_Small
     (C           : in out Small_Int_Cache.Cache_Table;
      Key_Text    : String;
      Val         : Natural;
      Now_Seconds : Interfaces.Integer_64;
      TTL_Seconds : Interfaces.Integer_64;
      P_Stat      : out Put_Status;
      G_Stat      : out Lookup_Status;
      G_Val       : out Natural;
      Purged      : out Small_Int_Cache.Entry_Count)
     with Pre => Small_Int_Cache.Table_Invariant (C)
                 and then Now_Seconds in 0 .. Max_Timestamp_Seconds;

   procedure Exercise_DNS
     (C           : in out DNS_Cache.Cache_Table;
      Host        : String;
      Addr        : Interfaces.Unsigned_32;
      Now_Seconds : Interfaces.Integer_64;
      Out_Rec     : out DNS_IPv4_Record;
      G_Stat      : out Lookup_Status)
     with Pre => DNS_Cache.Table_Invariant (C)
                 and then Now_Seconds in 0 .. Max_Timestamp_Seconds;

end Spark_TTL_Cache_Verify;
