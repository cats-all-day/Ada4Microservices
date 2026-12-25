--  Minimal E2E application linking the http2_webserver library crate.
--  Performs startup configuration, builds the application route table,
--  and hands control to HTTP2_Webserver.Server.Run.

with Ada.Command_Line;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with HTTP2_Webserver.Server;
with E2E_Handlers;
with E2E_Callbacks;

procedure E2E_App
  with SPARK_Mode => Off
is
   use Ada.Command_Line;

   Cfg      : HTTP2_Webserver.Config.Runtime_Config;
   Routes   : HTTP2_Router.Dispatch.Route_Table;
   Handlers : constant HTTP2_Webserver.Server.App_Handlers :=
     (On_Request  => E2E_Callbacks.On_Request'Access,
      On_DB_Reply => E2E_Callbacks.On_DB_Reply'Access);
   OK       : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      Set_Exit_Status (Failure);
      return;
   end if;

   E2E_Handlers.Build_E2E_Routes (Routes);
   HTTP2_Webserver.Server.Run
     (Cfg      => Cfg,
      Routes   => Routes,
      Handlers => Handlers,
      OK       => OK);
   if OK then
      Set_Exit_Status (Success);
   else
      Set_Exit_Status (Failure);
   end if;
end E2E_App;
