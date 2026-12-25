--  Implementation of Spark_TTL_Cache_Verify.

package body Spark_TTL_Cache_Verify
  with SPARK_Mode => On
is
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
   is
      K       : Cache_Key;
      OK      : Boolean;
      Removed : Boolean;
   begin
      Make_Key_From_String (Key_Text, K, OK);
      if not OK then
         P_Stat := Put_Invalid_Input;
         G_Stat := Lookup_Invalid_Input;
         G_Val  := 0;
         Purged := 0;
         return;
      end if;

      Small_Int_Cache.Put (C, K, Val, Now_Seconds, TTL_Seconds, P_Stat);
      Small_Int_Cache.Peek (C, K, Now_Seconds, G_Val, G_Stat);
      if G_Stat = Lookup_Hit and then G_Val = Val then
         Small_Int_Cache.Get (C, K, Now_Seconds, G_Val, G_Stat);
      end if;
      Small_Int_Cache.Delete (C, K, Removed);
      Small_Int_Cache.Purge_Expired (C, Now_Seconds, Purged);
      if Removed then
         Small_Int_Cache.Clear (C);
      end if;
   end Exercise_Small;

   procedure Exercise_DNS
     (C           : in out DNS_Cache.Cache_Table;
      Host        : String;
      Addr        : Interfaces.Unsigned_32;
      Now_Seconds : Interfaces.Integer_64;
      Out_Rec     : out DNS_IPv4_Record;
      G_Stat      : out Lookup_Status)
   is
      K      : Cache_Key;
      OK     : Boolean;
      P_Stat : Put_Status;
   begin
      Make_Key_From_String (Host, K, OK);
      if not OK then
         Out_Rec := Empty_DNS_Record;
         G_Stat  := Lookup_Invalid_Input;
         return;
      end if;

      DNS_Cache.Put (C, K, (Addr => Addr), Now_Seconds, 60, P_Stat);
      if P_Stat = Put_Invalid_Input then
         Out_Rec := Empty_DNS_Record;
         G_Stat  := Lookup_Invalid_Input;
         return;
      end if;

      DNS_Cache.Get (C, K, Now_Seconds, Out_Rec, G_Stat);
   end Exercise_DNS;

end Spark_TTL_Cache_Verify;
