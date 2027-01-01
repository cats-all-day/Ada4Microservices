--  Internal/upstream Ada4Microservices HTTP/2 server (vault_enrichment).

with Ada.Command_Line;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with Enrichment_Handlers;
with Enrichment_Callbacks;

procedure Vault_Enrichment
  with SPARK_Mode => Off
is
   use Ada.Command_Line;

   Cfg      : HTTP2_Webserver.Config.Runtime_Config;
   Routes   : HTTP2_Router.Dispatch.Route_Table;
   Handlers : constant Enrichment_Callbacks.Enrichment_Server.App_Handlers :=
     (On_Request      => Enrichment_Callbacks.On_Request'Access,
      On_DB_Reply     =>
        Enrichment_Callbacks.Enrichment_Server.Default_On_DB_Reply'Access,
      On_HTTP_Reply   =>
        Enrichment_Callbacks.Enrichment_Server.Default_On_HTTP_Reply'Access,
      On_Stream_Chunk  =>
        Enrichment_Callbacks.Enrichment_Server.Default_On_Stream_Chunk'Access,
      On_Request_Chunk =>
        Enrichment_Callbacks.Enrichment_Server
          .Default_On_Request_Chunk'Access);
   Bookends : constant Enrichment_Callbacks.Enrichment_Server.Outer_Bookends :=
     (On_Request_Enter => Enrichment_Callbacks.On_Request_Enter'Access,
      On_Response_Emit => Enrichment_Callbacks.On_Response_Emit'Access);
   OK       : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      Set_Exit_Status (Failure);
      return;
   end if;

   Enrichment_Handlers.Build_Enrichment_Routes (Routes);
   Enrichment_Callbacks.Enrichment_Server.Run
     (Cfg      => Cfg,
      Routes   => Routes,
      Handlers => Handlers,
      OK       => OK,
      Bookends => Bookends);
   if OK then
      Set_Exit_Status (Success);
   else
      Set_Exit_Status (Failure);
   end if;
end Vault_Enrichment;
