--  Temporary Milestone 1 entry point (replaced with CLI + server in M3).

with Ada.Text_IO;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Router;

procedure HTTP2_Webserver.Main
  with SPARK_Mode => Off
is
   Len : constant Natural :=
     HTTP2_Webserver.Router.Static_Body_Length
       (HTTP2_Webserver.Router.Route_Index);
begin
   Ada.Text_IO.Put_Line
     ("HTTP2_Webserver M1 port="
      & Positive'Image (HTTP2_Webserver.Config.Default_Port)
      & " index_len=" & Natural'Image (Len));
end HTTP2_Webserver.Main;
