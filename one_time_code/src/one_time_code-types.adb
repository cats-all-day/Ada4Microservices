--  Implementation of One_Time_Code.Types.

package body One_Time_Code.Types
  with SPARK_Mode => On
is

   function Make_Secret (S : String) return Bounded_Secret is
      Res : Bounded_Secret := Empty_Secret;
   begin
      Res.Length := S'Length;
      for I in 1 .. S'Length loop
         Res.Data (I) :=
           PG_Wire.Types.Octet (Character'Pos (S (S'First + (I - 1))));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Res.Data (K) =
                PG_Wire.Types.Octet (Character'Pos (S (S'First + (K - 1)))));
      end loop;
      return Res;
   end Make_Secret;

   procedure Int16_To_Kind
     (Raw   : Interfaces.Integer_16;
      Kind  : out Challenge_Kind;
      Valid : out Boolean)
   is
   begin
      case Raw is
         when 1 =>
            Kind  := Kind_Numeric_OTP;
            Valid := True;
         when 2 =>
            Kind  := Kind_Magic_Token;
            Valid := True;
         when others =>
            Kind  := Kind_Numeric_OTP;
            Valid := False;
      end case;
   end Int16_To_Kind;

   procedure Checked_Add_Seconds
     (Base      : Timestamp_Seconds;
      Delta_Sec : Duration_Seconds;
      Result    : out Timestamp_Seconds;
      Status    : out OTP_Status)
   is
      ASM_Status : App_Session_Management.Types.Session_Status;
      use type App_Session_Management.Types.Session_Status;
   begin
      App_Session_Management.Types.Checked_Add_Seconds
        (Base      => Base,
         Delta_Sec => Delta_Sec,
         Result    => Result,
         Status    => ASM_Status);
      if ASM_Status = App_Session_Management.Types.Status_OK then
         Status := Status_OK;
      else
         Result := 0;
         Status := Status_Timestamp_Overflow;
      end if;
   end Checked_Add_Seconds;

end One_Time_Code.Types;
