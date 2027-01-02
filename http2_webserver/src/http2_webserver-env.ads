--  SPARK Gold environment variable ($PORT, PG*, rate limit, timeouts) and
--  optional CLI override loader for the thin serverless runtime.

with HTTP2_Webserver.Config;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.Env
  with SPARK_Mode => On
is
   procedure Load_Config
     (Cfg : out HTTP2_Webserver.Config.Runtime_Config;
      OK  : out Boolean)
     with Global => (Input  => HTTP2_Webserver.POSIX.Monotonic_Clock,
                     In_Out => HTTP2_Webserver.POSIX.OS_Runtime);
end HTTP2_Webserver.Env;
