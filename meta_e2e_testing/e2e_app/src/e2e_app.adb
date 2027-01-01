--  Minimal E2E application linking the http2_webserver library crate.
--  Performs startup configuration, builds the application route table,
--  and hands control to E2E_Callbacks.E2E_Server.Run.

with Ada.Command_Line;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with E2E_Handlers;
with E2E_Callbacks;

procedure E2E_App
  with SPARK_Mode => Off
is
   use Ada.Command_Line;

   Cfg      : HTTP2_Webserver.Config.Runtime_Config;
   Routes   : HTTP2_Router.Dispatch.Route_Table;
   Handlers : constant E2E_Callbacks.E2E_Server.App_Handlers :=
     (On_Request      => E2E_Callbacks.On_Request'Access,
      On_DB_Reply     => E2E_Callbacks.On_DB_Reply'Access,
      On_HTTP_Reply   =>
        E2E_Callbacks.E2E_Server.Default_On_HTTP_Reply'Access,
      On_Stream_Chunk  =>
        E2E_Callbacks.E2E_Server.Default_On_Stream_Chunk'Access,
      On_Request_Chunk =>
        E2E_Callbacks.E2E_Server.Default_On_Request_Chunk'Access);
   OK       : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      Set_Exit_Status (Failure);
      return;
   end if;

   E2E_Handlers.Build_E2E_Routes (Routes);
   E2E_Callbacks.E2E_Server.Run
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
