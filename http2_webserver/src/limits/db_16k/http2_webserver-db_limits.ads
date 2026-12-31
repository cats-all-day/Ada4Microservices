--  Build-time PostgreSQL response payload ceiling: 16 KiB (default).

package HTTP2_Webserver.DB_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Resp_Bytes : constant Positive := 16_384;
end HTTP2_Webserver.DB_Limits;
