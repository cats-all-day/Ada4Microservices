with Ada.Command_Line;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Net;

procedure HTTP2_Webserver.Main
  with SPARK_Mode => Off
is
   use Ada.Command_Line;
   use Ada.Strings.Unbounded;

   Host : Unbounded_String := To_Unbounded_String ("127.0.0.1");
   Port : Positive := HTTP2_Webserver.Config.Default_Port;
   Idx  : Positive := 1;
begin
   while Idx <= Argument_Count loop
      declare
         Arg : constant String := Argument (Idx);
      begin
         if Arg = "--host" and then Idx < Argument_Count then
            Host := To_Unbounded_String (Argument (Idx + 1));
            Idx  := Idx + 2;
         elsif Arg = "--port" and then Idx < Argument_Count then
            Port := Positive'Value (Argument (Idx + 1));
            Idx  := Idx + 2;
         else
            Ada.Text_IO.Put_Line
              ("Usage: http2_webserver [--host <addr>] [--port <num>]");
            Set_Exit_Status (Failure);
            return;
         end if;
      end;
   end loop;

   HTTP2_Webserver.Net.Run_Server (To_String (Host), Port);
end HTTP2_Webserver.Main;
