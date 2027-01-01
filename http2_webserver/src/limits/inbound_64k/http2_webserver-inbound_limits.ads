--  Build-time inbound request body payload ceiling: 64 KiB.

package HTTP2_Webserver.Inbound_Limits
  with Pure, SPARK_Mode => On
is
   Max_Inbound_Body_Bytes : constant Positive := 65_536;
end HTTP2_Webserver.Inbound_Limits;
