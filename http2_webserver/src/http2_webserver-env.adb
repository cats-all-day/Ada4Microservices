--  Thin OS environment/CLI shell wrapping pure SPARK Gold
--  HTTP2_Webserver.Env_Logic (SPARK_Mode => Off).

with Ada.Command_Line;
with Ada.Environment_Variables;
with HTTP2_Webserver.Env_Logic;
with HTTP2_Webserver.Logger;

package body HTTP2_Webserver.Env
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Config;
   use HTTP2_Webserver.Env_Logic;

   procedure Load_Config
     (Cfg : out Runtime_Config;
      OK  : out Boolean)
   is
      package EV renames Ada.Environment_Variables;
      package CL renames Ada.Command_Line;

      Err : Env_Error_Kind;

      procedure Load_One_Env
        (Name       : String;
         Allow_Done : out Boolean);

      procedure Load_One_Env
        (Name       : String;
         Allow_Done : out Boolean)
      is
      begin
         Allow_Done := True;
         if not EV.Exists (Name) then
            return;
         end if;
         Apply_Env_Var (Cfg, Name, EV.Value (Name), Err);
         if Err /= Env_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid " & Name);
            Allow_Done := False;
         end if;
      end Load_One_Env;

      Step_OK : Boolean;
      Idx     : Positive := 1;
      Arg_Cnt : constant Natural := CL.Argument_Count;
   begin
      Cfg := Default_Runtime_Config;
      OK  := False;

      Load_One_Env ("HOST", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PORT", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("SHUTDOWN_TIMEOUT_MS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("HTTP2_IDLE_TIMEOUT_MS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("REQUEST_TIMEOUT_MS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PG_QUERY_TIMEOUT_MS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PG_TX_TIMEOUT_MS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("RATE_LIMIT_ENABLED", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("RATE_LIMIT_REQUESTS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("RATE_LIMIT_WINDOW_SECONDS", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("OUTBOUND_DNS_TTL_SECONDS", Step_OK);
      if not Step_OK then
         return;
      end if;

      if EV.Exists ("PG_SOCKET_PATH")
        and then EV.Value ("PG_SOCKET_PATH") /= ""
      then
         Load_One_Env ("PG_SOCKET_PATH", Step_OK);
         if not Step_OK then
            return;
         end if;
      elsif EV.Exists ("PGHOST") and then EV.Value ("PGHOST") /= "" then
         Load_One_Env ("PGHOST", Step_OK);
         if not Step_OK then
            return;
         end if;
      end if;

      Load_One_Env ("PGPORT", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PGUSER", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PGDATABASE", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PGPASSWORD", Step_OK);
      if not Step_OK then
         return;
      end if;
      Load_One_Env ("PG_POOL_SIZE", Step_OK);
      if not Step_OK then
         return;
      end if;

      while Idx <= Arg_Cnt loop
         declare
            Arg : constant String := CL.Argument (Idx);
         begin
            if Idx = Arg_Cnt then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Missing value for option: " & Arg);
               return;
            end if;
            Apply_CLI_Option (Cfg, Arg, CL.Argument (Idx + 1), Err);
            if Err = Err_Unknown_Option then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Unknown option: " & Arg);
               return;
            elsif Err /= Env_OK then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Invalid value for " & Arg);
               return;
            end if;
            exit when Idx > Arg_Cnt - 2;
            Idx := Idx + 2;
         end;
      end loop;

      OK := True;
   end Load_Config;

end HTTP2_Webserver.Env;
