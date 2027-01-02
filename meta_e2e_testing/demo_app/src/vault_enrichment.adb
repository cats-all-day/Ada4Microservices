--  SPARK Gold internal/upstream Ada4Microservices HTTP/2 server
--  (vault_enrichment).

with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with HTTP2_Webserver.POSIX;
with Enrichment_Handlers;
with Enrichment_Callbacks;

procedure Vault_Enrichment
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

   Enrichment_Handlers.Build_Enrichment_Routes (Routes);
   Enrichment_Callbacks.Enrichment_Server.Run
     (Cfg    => Cfg,
      Routes => Routes,
      OK     => OK);
   HTTP2_Webserver.POSIX.Set_Exit_Status (Success => OK);
end Vault_Enrichment;
