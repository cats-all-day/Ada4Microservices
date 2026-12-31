--  Build-time PostgreSQL response payload ceiling: 64 KiB.

package HTTP2_Webserver.DB_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Resp_Bytes : constant Positive := 65_536;
end HTTP2_Webserver.DB_Limits;
