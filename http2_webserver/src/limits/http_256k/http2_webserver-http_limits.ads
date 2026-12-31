--  Build-time outbound HTTP body payload ceiling: 256 KiB.

package HTTP2_Webserver.HTTP_Limits
  with Pure, SPARK_Mode => On
is
   Max_Outbound_HTTP_Body_Bytes : constant Positive := 262_144;
end HTTP2_Webserver.HTTP_Limits;
