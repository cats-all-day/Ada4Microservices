--  SPARK Gold E2E application linking the http2_webserver library crate.
--  Performs startup configuration, builds the application route table,
--  and hands control to E2E_Callbacks.E2E_Server.Run.

with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with HTTP2_Webserver.POSIX;
with E2E_Handlers;
with E2E_Callbacks;

procedure E2E_App
  with SPARK_Mode => On
is
   Cfg    : HTTP2_Webserver.Config.Runtime_Config;
   Routes : HTTP2_Router.Dispatch.Route_Table;
   OK     : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      HTTP2_Webserver.POSIX.Set_Exit_Status (Success => False);
      return;
   end if;

   E2E_Handlers.Build_E2E_Routes (Routes);
   E2E_Callbacks.E2E_Server.Run
     (Cfg    => Cfg,
      Routes => Routes,
      OK     => OK);
   HTTP2_Webserver.POSIX.Set_Exit_Status (Success => OK);
end E2E_App;
