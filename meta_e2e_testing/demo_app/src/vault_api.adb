--  User-facing Ada4Microservices HTTP/2 API server (vault_api).

with Ada.Command_Line;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with Vault_Handlers;
with Vault_Callbacks;

procedure Vault_API
  with SPARK_Mode => Off
is
   use Ada.Command_Line;

   Cfg      : HTTP2_Webserver.Config.Runtime_Config;
   Routes   : HTTP2_Router.Dispatch.Route_Table;
   Handlers : constant Vault_Callbacks.Vault_Server.App_Handlers :=
     (On_Request      => Vault_Callbacks.On_Request'Access,
      On_DB_Reply     => Vault_Callbacks.On_DB_Reply'Access,
      On_HTTP_Reply   => Vault_Callbacks.On_HTTP_Reply'Access,
      On_Stream_Chunk  =>
        Vault_Callbacks.Vault_Server.Default_On_Stream_Chunk'Access,
      On_Request_Chunk =>
        Vault_Callbacks.Vault_Server.Default_On_Request_Chunk'Access);
   Bookends : constant Vault_Callbacks.Vault_Server.Outer_Bookends :=
     (On_Request_Enter => Vault_Callbacks.On_Request_Enter'Access,
      On_Response_Emit => Vault_Callbacks.On_Response_Emit'Access);
   OK       : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      Set_Exit_Status (Failure);
      return;
   end if;

   Vault_Callbacks.Configure_Upstreams;
   Vault_Handlers.Build_Vault_Routes (Routes);
   Vault_Callbacks.Vault_Server.Run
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
end Vault_API;
