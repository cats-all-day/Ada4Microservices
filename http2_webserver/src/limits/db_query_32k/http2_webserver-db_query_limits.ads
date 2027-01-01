--  Build-time PostgreSQL query buffer ceiling: 32 KiB.

package HTTP2_Webserver.DB_Query_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Query_Bytes : constant Positive := 32_768;
end HTTP2_Webserver.DB_Query_Limits;
