--  Thin non-blocking Linux poll(2) outer runtime driving HTTP2_Router.Session,
--  chunked static-file streaming, PG_Driver, and SIGTERM graceful drain
--  (SPARK_Mode => Off).

with HTTP2_Webserver.Config;

package HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   procedure Run
     (Cfg : HTTP2_Webserver.Config.Runtime_Config;
      OK  : out Boolean);
end HTTP2_Webserver.Server;
