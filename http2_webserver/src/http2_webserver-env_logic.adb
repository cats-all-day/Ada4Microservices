--  Implementation of HTTP2_Webserver.Env_Logic (SPARK_Mode => On).

package body HTTP2_Webserver.Env_Logic
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Config;

   procedure Set_CS
     (Target : out Config_String;
      Raw    : String;
      OK     : out Boolean)
     with Global => null,
          Post   => (if OK then Target.Length = Raw'Length
                     else Target.Length = 0);

   procedure Set_CS
     (Target : out Config_String;
      Raw    : String;
      OK     : out Boolean)
   is
   begin
      if Raw'Length > Max_Config_Text then
         Target := Empty_Config_String;
         OK     := False;
         return;
      end if;
      Target := Make_Config_String (Raw);
      OK     := True;
   end Set_CS;

   procedure Apply_Env_Var
     (Cfg   : in out Runtime_Config;
      Name  : String;
      Value : String;
      Err   : out Env_Error_Kind)
   is
      Valid : Boolean;
      Flag  : Boolean;
      Port  : Port_Number;
      Num   : Positive;
   begin
      Err := Env_OK;

      if Name = "PGPASSWORD" then
         Set_CS (Cfg.PG_Password, Value, Valid);
         if not Valid then
            Err := Err_Invalid_Length;
         end if;
         return;
      end if;

      if Value'Length = 0 then
         return;
      end if;

      if Name = "HOST" then
         Set_CS (Cfg.Host, Value, Valid);
         if not Valid then
            Err := Err_Invalid_Length;
         end if;
      elsif Name = "PORT" then
         Parse_Port (Value, Port, Valid);
         if Valid then
            Cfg.Port := Port;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "SHUTDOWN_TIMEOUT_MS" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Shutdown_Timeout_Ms := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "HTTP2_IDLE_TIMEOUT_MS" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Idle_Timeout_Ms := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "REQUEST_TIMEOUT_MS" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Request_Timeout_Ms := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "PG_QUERY_TIMEOUT_MS" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.PG_Query_Timeout_Ms := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "PG_TX_TIMEOUT_MS" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.PG_Tx_Timeout_Ms := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "RATE_LIMIT_ENABLED" then
         Parse_Boolean (Value, Flag, Valid);
         if Valid then
            Cfg.Rate_Limit_Enabled := Flag;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "RATE_LIMIT_REQUESTS" then
         Parse_Positive_Bounded
           (Value, 1, Max_Rate_Limit_Requests, Num, Valid);
         if Valid then
            Cfg.Rate_Limit_Requests := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "RATE_LIMIT_WINDOW_SECONDS" then
         Parse_Positive_Bounded
           (Value, 1, Max_Rate_Limit_Window_S, Num, Valid);
         if Valid then
            Cfg.Rate_Limit_Window_S := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "OUTBOUND_DNS_TTL_SECONDS" then
         Parse_Positive_Bounded
           (Value, 1, Max_Outbound_DNS_TTL_S, Num, Valid);
         if Valid then
            Cfg.Outbound_DNS_TTL_S := Num;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "PG_SOCKET_PATH" then
         Set_CS (Cfg.PG_Host, Value, Valid);
         if Valid then
            Cfg.PG_Mode := PG_Unix;
         else
            Err := Err_Invalid_Length;
         end if;
      elsif Name = "PGHOST" then
         Set_CS (Cfg.PG_Host, Value, Valid);
         if Valid then
            Cfg.PG_Mode :=
              (if Value (Value'First) = '/' then PG_Unix else PG_TCP);
         else
            Err := Err_Invalid_Length;
         end if;
      elsif Name = "PGPORT" then
         Parse_Port (Value, Port, Valid);
         if Valid then
            Cfg.PG_Port := Port;
         else
            Err := Err_Invalid_Value;
         end if;
      elsif Name = "PGUSER" then
         Set_CS (Cfg.PG_User, Value, Valid);
         if not Valid then
            Err := Err_Invalid_Length;
         end if;
      elsif Name = "PGDATABASE" then
         Set_CS (Cfg.PG_Database, Value, Valid);
         if not Valid then
            Err := Err_Invalid_Length;
         end if;
      elsif Name = "PG_POOL_SIZE" then
         Parse_Positive_Bounded (Value, 1, Max_PG_Servers, Num, Valid);
         if Valid then
            Cfg.PG_Pool_Size := PG_Pool_Size_Type (Num);
         else
            Err := Err_Invalid_Value;
         end if;
      end if;
   end Apply_Env_Var;

   procedure Apply_CLI_Option
     (Cfg   : in out Runtime_Config;
      Arg   : String;
      Value : String;
      Err   : out Env_Error_Kind)
   is
      Valid : Boolean;
      Flag  : Boolean;
      Port  : Port_Number;
      Num   : Positive;
   begin
      Err := Env_OK;

      if Arg = "--host" then
         Set_CS (Cfg.Host, Value, Valid);
      elsif Arg = "--port" then
         Parse_Port (Value, Port, Valid);
         if Valid then
            Cfg.Port := Port;
         end if;
      elsif Arg = "--pg-host" then
         Set_CS (Cfg.PG_Host, Value, Valid);
         if Valid then
            Cfg.PG_Mode :=
              (if Value'Length > 0 and then Value (Value'First) = '/'
               then PG_Unix else PG_TCP);
         end if;
      elsif Arg = "--pg-unix" then
         Set_CS (Cfg.PG_Host, Value, Valid);
         if Valid then
            Cfg.PG_Mode := PG_Unix;
         end if;
      elsif Arg = "--pg-port" then
         Parse_Port (Value, Port, Valid);
         if Valid then
            Cfg.PG_Port := Port;
         end if;
      elsif Arg = "--pg-user" then
         Set_CS (Cfg.PG_User, Value, Valid);
      elsif Arg = "--pg-database" then
         Set_CS (Cfg.PG_Database, Value, Valid);
      elsif Arg = "--pg-password" then
         Set_CS (Cfg.PG_Password, Value, Valid);
      elsif Arg = "--pg-pool-size" then
         Parse_Positive_Bounded (Value, 1, Max_PG_Servers, Num, Valid);
         if Valid then
            Cfg.PG_Pool_Size := PG_Pool_Size_Type (Num);
         end if;
      elsif Arg = "--shutdown-timeout-ms" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Shutdown_Timeout_Ms := Num;
         end if;
      elsif Arg = "--idle-timeout-ms" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Idle_Timeout_Ms := Num;
         end if;
      elsif Arg = "--request-timeout-ms" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.Request_Timeout_Ms := Num;
         end if;
      elsif Arg = "--pg-query-timeout-ms" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.PG_Query_Timeout_Ms := Num;
         end if;
      elsif Arg = "--pg-tx-timeout-ms" then
         Parse_Positive_Bounded (Value, 1, Max_Timeout_Ms, Num, Valid);
         if Valid then
            Cfg.PG_Tx_Timeout_Ms := Num;
         end if;
      elsif Arg = "--rate-limit-enabled" then
         Parse_Boolean (Value, Flag, Valid);
         if Valid then
            Cfg.Rate_Limit_Enabled := Flag;
         end if;
      elsif Arg = "--rate-limit-requests" then
         Parse_Positive_Bounded
           (Value, 1, Max_Rate_Limit_Requests, Num, Valid);
         if Valid then
            Cfg.Rate_Limit_Requests := Num;
         end if;
      elsif Arg = "--rate-limit-window-seconds" then
         Parse_Positive_Bounded
           (Value, 1, Max_Rate_Limit_Window_S, Num, Valid);
         if Valid then
            Cfg.Rate_Limit_Window_S := Num;
         end if;
      elsif Arg = "--outbound-dns-ttl-seconds" then
         Parse_Positive_Bounded
           (Value, 1, Max_Outbound_DNS_TTL_S, Num, Valid);
         if Valid then
            Cfg.Outbound_DNS_TTL_S := Num;
         end if;
      else
         Err := Err_Unknown_Option;
         return;
      end if;

      if not Valid then
         Err := Err_Invalid_Value;
      end if;
   end Apply_CLI_Option;

end HTTP2_Webserver.Env_Logic;
