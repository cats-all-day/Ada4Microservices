--  Non-SPARK TCP I/O shell driving HTTP2_Webserver.Session over GNAT.Sockets.

package HTTP2_Webserver.Net
  with SPARK_Mode => Off
is
   procedure Run_Server
     (Host : String;
      Port : Positive);
end HTTP2_Webserver.Net;
