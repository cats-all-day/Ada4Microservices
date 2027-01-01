--  Build-time inbound request body payload ceiling: 1 MiB.

package HTTP2_Webserver.Inbound_Limits
  with Pure, SPARK_Mode => On
is
   Max_Inbound_Body_Bytes : constant Positive := 1_048_576;
end HTTP2_Webserver.Inbound_Limits;
