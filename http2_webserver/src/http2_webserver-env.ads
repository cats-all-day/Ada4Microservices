--  Environment variable ($PORT, PG*, STATIC_ROOT, timeouts) and optional CLI
--  override loader for the thin serverless runtime (SPARK_Mode => Off).

with HTTP2_Webserver.Config;

package HTTP2_Webserver.Env
  with SPARK_Mode => Off
is
   procedure Load_Config
     (Cfg : out HTTP2_Webserver.Config.Runtime_Config;
      OK  : out Boolean);
end HTTP2_Webserver.Env;
