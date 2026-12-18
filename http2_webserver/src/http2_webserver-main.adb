with Ada.Command_Line;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Env;
with HTTP2_Webserver.Server;

procedure HTTP2_Webserver.Main
  with SPARK_Mode => Off
is
   use Ada.Command_Line;
   Cfg : HTTP2_Webserver.Config.Runtime_Config;
   OK  : Boolean;
begin
   HTTP2_Webserver.Env.Load_Config (Cfg, OK);
   if not OK then
      Set_Exit_Status (Failure);
      return;
   end if;

   HTTP2_Webserver.Server.Run (Cfg, OK);
   if OK then
      Set_Exit_Status (Success);
   else
      Set_Exit_Status (Failure);
   end if;
end HTTP2_Webserver.Main;
