--  SPARK Gold OS environment/CLI loader wrapping pure SPARK Gold
--  HTTP2_Webserver.Env_Logic over the SPARK-contracted POSIX boundary.

with HTTP2_Webserver.Env_Logic;
with HTTP2_Webserver.Logger;

package body HTTP2_Webserver.Env
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Config;
   use HTTP2_Webserver.Env_Logic;

   Max_Env_Value_Len : constant Positive := 512;

   procedure Load_Config
     (Cfg : out Runtime_Config;
      OK  : out Boolean)
   is
      procedure Load_One_Env
        (Name       : String;
         Allow_Done : out Boolean)
        with Global => (Input  => POSIX.Monotonic_Clock,
                        In_Out => (Cfg, POSIX.OS_Runtime)),
             Pre    => Name'Length <= 64;

      procedure Load_One_Env
        (Name       : String;
         Allow_Done : out Boolean)
      is
         Val_Buf : String (1 .. Max_Env_Value_Len);
         Val_Len : Natural;
         Found   : Boolean;
         Err     : Env_Error_Kind;
      begin
         Allow_Done := True;
         POSIX.Get_Env_Var (Name, Val_Buf, Val_Len, Found);
         if not Found then
            return;
         end if;
         Apply_Env_Var (Cfg, Name, Val_Buf (1 .. Val_Len), Err);
         if Err /= Env_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid " & Name);
            Allow_Done := False;
         end if;
      end Load_One_Env;

      Step_OK : Boolean;
      Probe_B : String (1 .. Max_Env_Value_Len);
      Probe_L : Natural;
      Probe_F : Boolean;
      Idx     : Positive := 1;
      Arg_Cnt : Natural;
      Arg_Buf : String (1 .. Max_Env_Value_Len);
      Arg_Len : Natural;
      Arg_OK  : Boolean;
      Opt_Buf : String (1 .. Max_Env_Value_Len);
      Opt_Len : Natural;
      Opt_OK  : Boolean;
      CLI_Err : Env_Error_Kind;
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

      POSIX.Get_Env_Var ("PG_SOCKET_PATH", Probe_B, Probe_L, Probe_F);
      if Probe_F and then Probe_L > 0 then
         Apply_Env_Var
           (Cfg, "PG_SOCKET_PATH", Probe_B (1 .. Probe_L), CLI_Err);
         if CLI_Err /= Env_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid PG_SOCKET_PATH");
            return;
         end if;
      else
         POSIX.Get_Env_Var ("PGHOST", Probe_B, Probe_L, Probe_F);
         if Probe_F and then Probe_L > 0 then
            Apply_Env_Var (Cfg, "PGHOST", Probe_B (1 .. Probe_L), CLI_Err);
            if CLI_Err /= Env_OK then
               Logger.Log_Event
                 (Logger.Severity_ERROR, "config_error",
                  "Invalid PGHOST");
               return;
            end if;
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

      POSIX.Get_Arg_Count (Arg_Cnt);
      while Idx <= Arg_Cnt loop
         POSIX.Get_Arg (Idx, Arg_Buf, Arg_Len, Arg_OK);
         if not Arg_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "CLI argument exceeds maximum length");
            return;
         end if;
         if Idx = Arg_Cnt then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Missing value for option: " & Arg_Buf (1 .. Arg_Len));
            return;
         end if;
         POSIX.Get_Arg (Idx + 1, Opt_Buf, Opt_Len, Opt_OK);
         if not Opt_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid value for " & Arg_Buf (1 .. Arg_Len));
            return;
         end if;
         Apply_CLI_Option
           (Cfg, Arg_Buf (1 .. Arg_Len), Opt_Buf (1 .. Opt_Len), CLI_Err);
         if CLI_Err = Err_Unknown_Option then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Unknown option: " & Arg_Buf (1 .. Arg_Len));
            return;
         elsif CLI_Err /= Env_OK then
            Logger.Log_Event
              (Logger.Severity_ERROR, "config_error",
               "Invalid value for " & Arg_Buf (1 .. Arg_Len));
            return;
         end if;
         exit when Idx > Arg_Cnt - 2;
         Idx := Idx + 2;
      end loop;

      OK := True;
   end Load_Config;

end HTTP2_Webserver.Env;
