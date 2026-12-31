--  Build-time outbound HTTP body payload ceiling: 16 KiB (default).

package HTTP2_Webserver.HTTP_Limits
  with Pure, SPARK_Mode => On
is
   Max_Outbound_HTTP_Body_Bytes : constant Positive := 16_384;
end HTTP2_Webserver.HTTP_Limits;
