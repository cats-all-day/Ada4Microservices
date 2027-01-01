--  Implementation of HTTP2_Webserver.Env (SPARK_Mode => Off).

with Ada.Command_Line;
with Ada.Environment_Variables;
with HTTP2_Webserver.Logger;

package body HTTP2_Webserver.Env
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Config;

   procedure Set_CS
     (Target : out Config_String;
      Raw    : String;
      OK     : out Boolean);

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

   procedure Load_Config
     (Cfg : out Runtime_Config;
      OK  : out Boolean)
   is
      package EV renames Ada.Environment_Variables;
      package CL renames Ada.Command_Line;

      Valid  : Boolean;
      Flag   : Boolean;
      Port   : Port_Number;
      Num    : Positive;
      Idx    : Positive := 1;
   begin
      Cfg := Default_Runtime_Config;
      OK  := False;

      if EV.Exists ("HOST") and then EV.Value ("HOST") /= "" then
         Set_CS (Cfg.Host, EV.Value ("HOST"), Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error", "Invalid HOST length");
            return;
         end if;
      end if;

      if EV.Exists ("PORT") and then EV.Value ("PORT") /= "" then
         Parse_Port (EV.Value ("PORT"), Port, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PORT: " & EV.Value ("PORT"));
            return;
         end if;
         Cfg.Port := Port;
      end if;

      if EV.Exists ("SHUTDOWN_TIMEOUT_MS")
        and then EV.Value ("SHUTDOWN_TIMEOUT_MS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("SHUTDOWN_TIMEOUT_MS"), 1, Max_Timeout_Ms, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid SHUTDOWN_TIMEOUT_MS");
            return;
         end if;
         Cfg.Shutdown_Timeout_Ms := Num;
      end if;

      if EV.Exists ("HTTP2_IDLE_TIMEOUT_MS")
        and then EV.Value ("HTTP2_IDLE_TIMEOUT_MS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("HTTP2_IDLE_TIMEOUT_MS"), 1, Max_Timeout_Ms, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid HTTP2_IDLE_TIMEOUT_MS");
            return;
         end if;
         Cfg.Idle_Timeout_Ms := Num;
      end if;

      if EV.Exists ("REQUEST_TIMEOUT_MS")
        and then EV.Value ("REQUEST_TIMEOUT_MS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("REQUEST_TIMEOUT_MS"), 1, Max_Timeout_Ms, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid REQUEST_TIMEOUT_MS");
            return;
         end if;
         Cfg.Request_Timeout_Ms := Num;
      end if;

      if EV.Exists ("PG_QUERY_TIMEOUT_MS")
        and then EV.Value ("PG_QUERY_TIMEOUT_MS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("PG_QUERY_TIMEOUT_MS"), 1, Max_Timeout_Ms, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PG_QUERY_TIMEOUT_MS");
            return;
         end if;
         Cfg.PG_Query_Timeout_Ms := Num;
      end if;

      if EV.Exists ("PG_TX_TIMEOUT_MS")
        and then EV.Value ("PG_TX_TIMEOUT_MS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("PG_TX_TIMEOUT_MS"), 1, Max_Timeout_Ms, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PG_TX_TIMEOUT_MS");
            return;
         end if;
         Cfg.PG_Tx_Timeout_Ms := Num;
      end if;

      if EV.Exists ("RATE_LIMIT_ENABLED")
        and then EV.Value ("RATE_LIMIT_ENABLED") /= ""
      then
         Parse_Boolean (EV.Value ("RATE_LIMIT_ENABLED"), Flag, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid RATE_LIMIT_ENABLED");
            return;
         end if;
         Cfg.Rate_Limit_Enabled := Flag;
      end if;

      if EV.Exists ("RATE_LIMIT_REQUESTS")
        and then EV.Value ("RATE_LIMIT_REQUESTS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("RATE_LIMIT_REQUESTS"),
            1, Max_Rate_Limit_Requests, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid RATE_LIMIT_REQUESTS");
            return;
         end if;
         Cfg.Rate_Limit_Requests := Num;
      end if;

      if EV.Exists ("RATE_LIMIT_WINDOW_SECONDS")
        and then EV.Value ("RATE_LIMIT_WINDOW_SECONDS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("RATE_LIMIT_WINDOW_SECONDS"),
            1, Max_Rate_Limit_Window_S, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid RATE_LIMIT_WINDOW_SECONDS");
            return;
         end if;
         Cfg.Rate_Limit_Window_S := Num;
      end if;

      if EV.Exists ("OUTBOUND_DNS_TTL_SECONDS")
        and then EV.Value ("OUTBOUND_DNS_TTL_SECONDS") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("OUTBOUND_DNS_TTL_SECONDS"),
            1, Max_Outbound_DNS_TTL_S, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid OUTBOUND_DNS_TTL_SECONDS");
            return;
         end if;
         Cfg.Outbound_DNS_TTL_S := Num;
      end if;

      if EV.Exists ("PG_SOCKET_PATH")
        and then EV.Value ("PG_SOCKET_PATH") /= ""
      then
         Set_CS (Cfg.PG_Host, EV.Value ("PG_SOCKET_PATH"), Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PG_SOCKET_PATH length");
            return;
         end if;
         Cfg.PG_Mode := PG_Unix;
      elsif EV.Exists ("PGHOST") and then EV.Value ("PGHOST") /= "" then
         declare
            H : constant String := EV.Value ("PGHOST");
         begin
            Set_CS (Cfg.PG_Host, H, Valid);
            if not Valid then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Invalid PGHOST length");
               return;
            end if;
            Cfg.PG_Mode :=
              (if H (H'First) = '/' then PG_Unix else PG_TCP);
         end;
      end if;

      if EV.Exists ("PGPORT") and then EV.Value ("PGPORT") /= "" then
         Parse_Port (EV.Value ("PGPORT"), Port, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error", "Invalid PGPORT");
            return;
         end if;
         Cfg.PG_Port := Port;
      end if;

      if EV.Exists ("PGUSER") and then EV.Value ("PGUSER") /= "" then
         Set_CS (Cfg.PG_User, EV.Value ("PGUSER"), Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error", "Invalid PGUSER length");
            return;
         end if;
      end if;

      if EV.Exists ("PGDATABASE") and then EV.Value ("PGDATABASE") /= "" then
         Set_CS (Cfg.PG_Database, EV.Value ("PGDATABASE"), Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PGDATABASE length");
            return;
         end if;
      end if;

      if EV.Exists ("PGPASSWORD") then
         Set_CS (Cfg.PG_Password, EV.Value ("PGPASSWORD"), Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PGPASSWORD length");
            return;
         end if;
      end if;

      if EV.Exists ("PG_POOL_SIZE")
        and then EV.Value ("PG_POOL_SIZE") /= ""
      then
         Parse_Positive_Bounded
           (EV.Value ("PG_POOL_SIZE"), 1, Max_PG_Servers, Num, Valid);
         if not Valid then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error", "Invalid PG_POOL_SIZE");
            return;
         end if;
         Cfg.PG_Pool_Size := PG_Pool_Size_Type (Num);
      end if;

      while Idx <= CL.Argument_Count loop
         declare
            Arg : constant String := CL.Argument (Idx);
         begin
            if Idx = CL.Argument_Count then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Missing value for option: " & Arg);
               return;
            end if;
            declare
               Val : constant String := CL.Argument (Idx + 1);
            begin
               if Arg = "--host" then
                  Set_CS (Cfg.Host, Val, Valid);
               elsif Arg = "--port" then
                  Parse_Port (Val, Port, Valid);
                  if Valid then
                     Cfg.Port := Port;
                  end if;
               elsif Arg = "--pg-host" then
                  Set_CS (Cfg.PG_Host, Val, Valid);
                  if Valid then
                     Cfg.PG_Mode :=
                       (if Val'Length > 0 and then Val (Val'First) = '/'
                        then PG_Unix else PG_TCP);
                  end if;
               elsif Arg = "--pg-unix" then
                  Set_CS (Cfg.PG_Host, Val, Valid);
                  if Valid then
                     Cfg.PG_Mode := PG_Unix;
                  end if;
               elsif Arg = "--pg-port" then
                  Parse_Port (Val, Port, Valid);
                  if Valid then
                     Cfg.PG_Port := Port;
                  end if;
               elsif Arg = "--pg-user" then
                  Set_CS (Cfg.PG_User, Val, Valid);
               elsif Arg = "--pg-database" then
                  Set_CS (Cfg.PG_Database, Val, Valid);
               elsif Arg = "--pg-password" then
                  Set_CS (Cfg.PG_Password, Val, Valid);
               elsif Arg = "--pg-pool-size" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_PG_Servers, Num, Valid);
                  if Valid then
                     Cfg.PG_Pool_Size := PG_Pool_Size_Type (Num);
                  end if;
               elsif Arg = "--shutdown-timeout-ms" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Timeout_Ms, Num, Valid);
                  if Valid then
                     Cfg.Shutdown_Timeout_Ms := Num;
                  end if;
               elsif Arg = "--idle-timeout-ms" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Timeout_Ms, Num, Valid);
                  if Valid then
                     Cfg.Idle_Timeout_Ms := Num;
                  end if;
               elsif Arg = "--request-timeout-ms" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Timeout_Ms, Num, Valid);
                  if Valid then
                     Cfg.Request_Timeout_Ms := Num;
                  end if;
               elsif Arg = "--pg-query-timeout-ms" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Timeout_Ms, Num, Valid);
                  if Valid then
                     Cfg.PG_Query_Timeout_Ms := Num;
                  end if;
               elsif Arg = "--pg-tx-timeout-ms" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Timeout_Ms, Num, Valid);
                  if Valid then
                     Cfg.PG_Tx_Timeout_Ms := Num;
                  end if;
               elsif Arg = "--rate-limit-enabled" then
                  Parse_Boolean (Val, Flag, Valid);
                  if Valid then
                     Cfg.Rate_Limit_Enabled := Flag;
                  end if;
               elsif Arg = "--rate-limit-requests" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Rate_Limit_Requests, Num, Valid);
                  if Valid then
                     Cfg.Rate_Limit_Requests := Num;
                  end if;
               elsif Arg = "--rate-limit-window-seconds" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Rate_Limit_Window_S, Num, Valid);
                  if Valid then
                     Cfg.Rate_Limit_Window_S := Num;
                  end if;
               elsif Arg = "--outbound-dns-ttl-seconds" then
                  Parse_Positive_Bounded
                    (Val, 1, Max_Outbound_DNS_TTL_S, Num, Valid);
                  if Valid then
                     Cfg.Outbound_DNS_TTL_S := Num;
                  end if;
               else
                  Logger.Log_Event
                    (Logger.Severity_ERROR, "config_error",
                     "Unknown option: " & Arg);
                  return;
               end if;

               if not Valid then
                  Logger.Log_Event
                    (Logger.Severity_ERROR, "config_error",
                     "Invalid value for " & Arg);
                  return;
               end if;
               Idx := Idx + 2;
            end;
         end;
      end loop;

      OK := True;
   end Load_Config;

end HTTP2_Webserver.Env;
