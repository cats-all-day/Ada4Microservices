--  Build-time PostgreSQL response payload ceiling: 1 MiB.

package HTTP2_Webserver.DB_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Resp_Bytes : constant Positive := 1_048_576;
end HTTP2_Webserver.DB_Limits;
