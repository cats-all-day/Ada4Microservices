--  Build-time PostgreSQL query buffer ceiling: 8 KiB.

package HTTP2_Webserver.DB_Query_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Query_Bytes : constant Positive := 8_192;
end HTTP2_Webserver.DB_Query_Limits;
