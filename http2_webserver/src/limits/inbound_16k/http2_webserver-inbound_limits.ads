--  Build-time inbound request body payload ceiling: 16 KiB (default).

package HTTP2_Webserver.Inbound_Limits
  with Pure, SPARK_Mode => On
is
   Max_Inbound_Body_Bytes : constant Positive := 16_384;
end HTTP2_Webserver.Inbound_Limits;
