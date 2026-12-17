--  Static configuration bounds and server defaults.

with HTTP2.Types; use HTTP2.Types;

package HTTP2_Webserver.Config
  with Pure, SPARK_Mode => On
is
   Default_Port : constant Positive := 8080;

   --  Bounded within HTTP2.Streams.Max_Tracked_Streams (128).
   Server_Max_Concurrent_Streams : constant UInt32 := 100;

   --  Larger than Default_Max_Frame_Size (16_384) + Frame_Header_Size (9)
   --  so oversized frames (e.g. 16_385 bytes) reach Process_Frame cleanly.
   Max_Rx_Buffer_Size  : constant := 32_768;
   Max_Rx_Payload_Size : constant := Max_Rx_Buffer_Size - Frame_Header_Size;

   --  Maximum buffered request body bytes for /echo responses.
   Max_Echo_Body_Size : constant := 64;

end HTTP2_Webserver.Config;
