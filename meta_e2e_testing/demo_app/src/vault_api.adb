--  SPARK Gold user-facing Ada4Microservices HTTP/2 API server (vault_api).

with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with HTTP2_Webserver.POSIX;
with Vault_Handlers;
with Vault_Callbacks;

procedure Vault_API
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

   Vault_Callbacks.Configure_Upstreams;
   Vault_Handlers.Build_Vault_Routes (Routes);
   Vault_Callbacks.Vault_Server.Run
     (Cfg    => Cfg,
      Routes => Routes,
      OK     => OK);
   HTTP2_Webserver.POSIX.Set_Exit_Status (Success => OK);
end Vault_API;
