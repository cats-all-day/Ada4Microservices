--  Build-time outbound HTTP body payload ceiling: 1 MiB.

package HTTP2_Webserver.HTTP_Limits
  with Pure, SPARK_Mode => On
is
   Max_Outbound_HTTP_Body_Bytes : constant Positive := 1_048_576;
end HTTP2_Webserver.HTTP_Limits;
