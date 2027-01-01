--  Build-time PostgreSQL query buffer ceiling: 128 KiB.

package HTTP2_Webserver.DB_Query_Limits
  with Pure, SPARK_Mode => On
is
   Max_DB_Query_Bytes : constant Positive := 131_072;
end HTTP2_Webserver.DB_Query_Limits;
