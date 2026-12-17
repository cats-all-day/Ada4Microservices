--  Temporary Milestone 2 entry point (replaced with CLI + server in M3).

with Ada.Text_IO;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Router;
with HTTP2_Webserver.Session;

procedure HTTP2_Webserver.Main
  with SPARK_Mode => Off
is
   Sess : HTTP2_Webserver.Session.Server_Session;
   Len  : constant Natural :=
     HTTP2_Webserver.Router.Static_Body_Length
       (HTTP2_Webserver.Router.Route_Index);
begin
   HTTP2_Webserver.Session.Initialize_Session (Sess);
   Ada.Text_IO.Put_Line
     ("HTTP2_Webserver M2 port="
      & Positive'Image (HTTP2_Webserver.Config.Default_Port)
      & " index_len=" & Natural'Image (Len)
      & " pending="
      & Boolean'Image (HTTP2_Webserver.Session.Has_Pending_Outbound (Sess)));
end HTTP2_Webserver.Main;
