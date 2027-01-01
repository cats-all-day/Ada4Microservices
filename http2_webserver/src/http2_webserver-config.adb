--  Pure SPARK implementation of HTTP2_Webserver.Config.

package body HTTP2_Webserver.Config
  with SPARK_Mode => On
is
   PG_Socket_Marker : constant String := "/.s.PGSQL.";

   function Make_Config_String (S : String) return Config_String is
      Res : Config_String := Empty_Config_String;
   begin
      for I in 0 .. S'Length - 1 loop
         Res.Data (1 + I) := S (S'First + I);
      end loop;
      Res.Length := S'Length;
      return Res;
   end Make_Config_String;

   function To_String (CS : Config_String) return String is
   begin
      return CS.Data (1 .. CS.Length);
   end To_String;

   function Default_Runtime_Config return Runtime_Config is
   begin
      return
        (Host                => Make_Config_String (Default_Host),
         Port                => Default_Port,
         Shutdown_Timeout_Ms => Default_Shutdown_Timeout_Ms,
         Idle_Timeout_Ms     => Default_Idle_Timeout_Ms,
         Request_Timeout_Ms  => Default_Request_Timeout_Ms,
         PG_Query_Timeout_Ms => Default_PG_Query_Timeout_Ms,
         PG_Tx_Timeout_Ms    => Default_PG_Tx_Timeout_Ms,
         PG_Mode             => PG_Disabled,
         PG_Host             => Empty_Config_String,
         PG_Port             => Default_PG_Port,
         PG_User             => Make_Config_String (Default_PG_User),
         PG_Database         => Make_Config_String (Default_PG_Database),
         PG_Password         => Empty_Config_String,
         PG_Pool_Size        => Default_PG_Pool_Size,
         Rate_Limit_Enabled  => Default_Rate_Limit_Enabled,
         Rate_Limit_Requests => Default_Rate_Limit_Requests,
         Rate_Limit_Window_S => Default_Rate_Limit_Window_S,
         Outbound_DNS_TTL_S  => Default_Outbound_DNS_TTL_S);
   end Default_Runtime_Config;

   procedure Parse_Positive_Bounded
     (Raw   : String;
      Min_V : Positive;
      Max_V : Positive;
      Val   : out Positive;
      OK    : out Boolean)
   is
      Acc   : Long_Long_Integer := 0;
      Limit : constant Long_Long_Integer := Long_Long_Integer (Max_V);
      Digit : Long_Long_Integer;
   begin
      Val := Min_V;
      OK  := False;

      if Raw'Length = 0 then
         return;
      end if;

      for I in Raw'Range loop
         pragma Loop_Invariant (Acc in 0 .. Limit);
         if Raw (I) not in '0' .. '9' then
            return;
         end if;
         Digit := Long_Long_Integer
           (Character'Pos (Raw (I)) - Character'Pos ('0'));
         Acc := Acc * 10 + Digit;
         if Acc > Limit then
            return;
         end if;
      end loop;

      if Acc < Long_Long_Integer (Min_V) then
         return;
      end if;

      Val := Positive (Acc);
      OK  := True;
   end Parse_Positive_Bounded;

   procedure Parse_Port
     (Raw  : String;
      Port : out Port_Number;
      OK   : out Boolean)
   is
      Parsed : Positive;
      Valid  : Boolean;
   begin
      Parse_Positive_Bounded (Raw, 1, 65_535, Parsed, Valid);
      if Valid then
         Port := Port_Number (Parsed);
         OK   := True;
      else
         Port := Default_Port;
         OK   := False;
      end if;
   end Parse_Port;

   function To_Lower_ASCII (Ch : Character) return Character is
     (if Ch in 'A' .. 'Z' then
        Character'Val (Character'Pos (Ch) + 32)
      else Ch);

   function Equals_Ignore_Case (Left : String; Right : String) return Boolean;

   function Equals_Ignore_Case (Left : String; Right : String) return Boolean
   is
   begin
      if Left'Length /= Right'Length then
         return False;
      end if;
      for I in 0 .. Left'Length - 1 loop
         if To_Lower_ASCII (Left (Left'First + I)) /=
           To_Lower_ASCII (Right (Right'First + I))
         then
            return False;
         end if;
      end loop;
      return True;
   end Equals_Ignore_Case;

   procedure Parse_Boolean
     (Raw : String;
      Val : out Boolean;
      OK  : out Boolean)
   is
   begin
      if Equals_Ignore_Case (Raw, "true")
        or else Raw = "1"
        or else Equals_Ignore_Case (Raw, "yes")
        or else Equals_Ignore_Case (Raw, "on")
      then
         Val := True;
         OK  := True;
      elsif Equals_Ignore_Case (Raw, "false")
        or else Raw = "0"
        or else Equals_Ignore_Case (Raw, "no")
        or else Equals_Ignore_Case (Raw, "off")
      then
         Val := False;
         OK  := True;
      else
         Val := False;
         OK  := False;
      end if;
   end Parse_Boolean;

   function Contains_Socket_Marker (CS : Config_String) return Boolean;

   function Contains_Socket_Marker (CS : Config_String) return Boolean is
      M_Len : constant Positive := PG_Socket_Marker'Length;
   begin
      if CS.Length < M_Len then
         return False;
      end if;

      for I in 1 .. CS.Length - M_Len + 1 loop
         declare
            Match : Boolean := True;
         begin
            for J in 0 .. M_Len - 1 loop
               if CS.Data (I + J) /=
                 PG_Socket_Marker (PG_Socket_Marker'First + J)
               then
                  Match := False;
                  exit;
               end if;
            end loop;
            if Match then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Contains_Socket_Marker;

   procedure Format_Port_Digits
     (Port   : Port_Number;
      Output : out String;
      Len    : out Positive)
     with Pre  => Output'Length >= 5,
          Post => Len in 1 .. 5 and then Len <= Output'Length;

   procedure Format_Port_Digits
     (Port   : Port_Number;
      Output : out String;
      Len    : out Positive)
   is
      Tmp : String (1 .. 5) := [others => '0'];
      V   : Natural := Port;
      Cnt : Natural := 0;
   begin
      Output := [others => '0'];
      for I in 1 .. 5 loop
         pragma Loop_Invariant (Cnt = I - 1);
         pragma Loop_Invariant (V > 0);
         Cnt := Cnt + 1;
         Tmp (Cnt) := Character'Val (Character'Pos ('0') + (V mod 10));
         V := V / 10;
         exit when V = 0;
      end loop;

      Len := Cnt;
      for I in 0 .. Cnt - 1 loop
         Output (Output'First + I) := Tmp (Cnt - I);
      end loop;
   end Format_Port_Digits;

   procedure Build_Unix_Socket_Path
     (PG_Host : Config_String;
      PG_Port : Port_Number;
      Path    : out Config_String;
      OK      : out Boolean)
   is
      Trim_Len : Config_Length := PG_Host.Length;
      Digits_B : String (1 .. 5);
      Digits_L : Positive;
      Suffix_L : Positive;
      Total_L  : Natural;
   begin
      Path := Empty_Config_String;
      OK   := False;

      if PG_Host.Length = 0 or else PG_Host.Data (1) /= '/' then
         return;
      end if;

      if Contains_Socket_Marker (PG_Host) then
         if PG_Host.Length > Max_Unix_Socket_Path then
            return;
         end if;
         Path := PG_Host;
         OK   := True;
         return;
      end if;

      while Trim_Len > 1 and then PG_Host.Data (Trim_Len) = '/' loop
         pragma Loop_Variant (Decreases => Trim_Len);
         Trim_Len := Trim_Len - 1;
      end loop;

      Format_Port_Digits (PG_Port, Digits_B, Digits_L);
      Suffix_L := PG_Socket_Marker'Length + Digits_L;

      if Trim_Len > Max_Unix_Socket_Path - Suffix_L then
         return;
      end if;

      Total_L := Trim_Len + Suffix_L;
      for I in 1 .. Trim_Len loop
         Path.Data (I) := PG_Host.Data (I);
      end loop;
      for I in 0 .. PG_Socket_Marker'Length - 1 loop
         Path.Data (Trim_Len + 1 + I) :=
           PG_Socket_Marker (PG_Socket_Marker'First + I);
      end loop;
      for I in 0 .. Digits_L - 1 loop
         Path.Data (Trim_Len + PG_Socket_Marker'Length + 1 + I) :=
           Digits_B (1 + I);
      end loop;

      Path.Length := Total_L;
      OK          := True;
   end Build_Unix_Socket_Path;

end HTTP2_Webserver.Config;
