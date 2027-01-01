--  Build-time PostgreSQL query buffer ceiling: 2 KiB (default).

package HTTP2_Webserver.DB_Query_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Query_Bytes : constant Positive := 2_048;
end HTTP2_Webserver.DB_Query_Limits;
