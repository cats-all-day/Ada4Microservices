--  Pure SPARK static configuration types, defaults, and parsing helpers for
--  the thin serverless Ada4Microservices outer runtime.

with HTTP2_Webserver.HTTP_Limits;
with HTTP2_Webserver.DB_Limits;
with HTTP2_Webserver.DB_Query_Limits;
with HTTP2_Webserver.Inbound_Limits;

package HTTP2_Webserver.Config
  with Pure, SPARK_Mode => On
is
   Default_Host                : constant String   := "0.0.0.0";
   Default_Port                : constant Positive := 8080;
   Default_Shutdown_Timeout_Ms : constant Positive := 9_000;
   Default_Idle_Timeout_Ms     : constant Positive := 2_000;
   Default_Request_Timeout_Ms  : constant Positive := 30_000;
   Default_PG_Query_Timeout_Ms : constant Positive := 5_000;
   Default_PG_Tx_Timeout_Ms    : constant Positive := 15_000;
   Default_PG_Port             : constant Positive := 5432;
   Default_PG_User             : constant String   := "postgres";
   Default_PG_Database         : constant String   := "postgres";
   Default_PG_Pool_Size        : constant Positive := 4;
   Default_Rate_Limit_Enabled  : constant Boolean  := True;
   Default_Rate_Limit_Requests : constant Positive := 100;
   Default_Rate_Limit_Window_S : constant Positive := 60;

   Max_HTTP_Connections    : constant Positive := 32;
   Max_PG_Servers          : constant Positive := 8;
   Max_PG_Clients          : constant Positive := 32;
   Max_Config_Text         : constant Positive := 256;
   Max_Unix_Socket_Path    : constant Positive := 107;
   Max_Timeout_Ms          : constant Positive := 600_000;
   Max_DB_Query_Bytes           : constant Positive :=
     HTTP2_Webserver.DB_Query_Limits.Max_DB_Query_Bytes;
   Max_DB_Resp_Bytes            : constant Positive :=
     HTTP2_Webserver.DB_Limits.Max_DB_Resp_Bytes;
   Max_Rate_Limit_Requests      : constant Positive := 1_000_000;
   Max_Rate_Limit_Window_S      : constant Positive := 86_400;
   Max_Rate_Limit_Entries       : constant Positive := 256;
   Max_Outbound_HTTP_Requests   : constant Positive := 16;
   Max_Outbound_HTTP_Body_Bytes : constant Positive :=
     HTTP2_Webserver.HTTP_Limits.Max_Outbound_HTTP_Body_Bytes;
   Max_Inbound_Body_Bytes       : constant Positive :=
     HTTP2_Webserver.Inbound_Limits.Max_Inbound_Body_Bytes;
   subtype Inbound_Body_Len_Type is Natural range 0 .. Max_Inbound_Body_Bytes;
   Max_Outbound_DNS_Entries     : constant Positive := 64;
   Default_Outbound_DNS_TTL_S   : constant Positive := 60;
   Max_Outbound_DNS_TTL_S       : constant Positive := 86_400;
   Default_Outbound_Timeout_Ms  : constant Positive := 5_000;

   subtype Port_Number is Positive range 1 .. 65_535;
   subtype PG_Pool_Size_Type is Positive range 1 .. Max_PG_Servers;
   subtype Config_Length is Natural range 0 .. Max_Config_Text;

   type PG_Transport_Kind is (PG_Disabled, PG_TCP, PG_Unix);

   type Config_String is record
      Data   : String (1 .. Max_Config_Text) := [others => ' '];
      Length : Config_Length                 := 0;
   end record;

   Empty_Config_String : constant Config_String :=
     (Data => [others => ' '], Length => 0);

   function Make_Config_String (S : String) return Config_String
     with Pre  => S'Length <= Max_Config_Text,
          Post => Make_Config_String'Result.Length = S'Length;

   function To_String (CS : Config_String) return String
     with Post => To_String'Result'First = 1
                  and then To_String'Result'Length = CS.Length;

   type Runtime_Config is record
      Host                : Config_String     := Empty_Config_String;
      Port                : Port_Number       := Default_Port;
      Shutdown_Timeout_Ms : Positive          := Default_Shutdown_Timeout_Ms;
      Idle_Timeout_Ms     : Positive          := Default_Idle_Timeout_Ms;
      Request_Timeout_Ms  : Positive          := Default_Request_Timeout_Ms;
      PG_Query_Timeout_Ms : Positive          := Default_PG_Query_Timeout_Ms;
      PG_Tx_Timeout_Ms    : Positive          := Default_PG_Tx_Timeout_Ms;
      PG_Mode             : PG_Transport_Kind := PG_Disabled;
      PG_Host             : Config_String     := Empty_Config_String;
      PG_Port             : Port_Number       := Default_PG_Port;
      PG_User             : Config_String     := Empty_Config_String;
      PG_Database         : Config_String     := Empty_Config_String;
      PG_Password         : Config_String     := Empty_Config_String;
      PG_Pool_Size        : PG_Pool_Size_Type := Default_PG_Pool_Size;
      Rate_Limit_Enabled  : Boolean           := Default_Rate_Limit_Enabled;
      Rate_Limit_Requests : Positive          := Default_Rate_Limit_Requests;
      Rate_Limit_Window_S : Positive          := Default_Rate_Limit_Window_S;
      Outbound_DNS_TTL_S  : Positive          := Default_Outbound_DNS_TTL_S;
   end record;

   function Default_Runtime_Config return Runtime_Config;

   procedure Parse_Positive_Bounded
     (Raw   : String;
      Min_V : Positive;
      Max_V : Positive;
      Val   : out Positive;
      OK    : out Boolean)
     with Pre  => Min_V <= Max_V,
          Post => (if OK then Val in Min_V .. Max_V else Val = Min_V);

   procedure Parse_Port
     (Raw  : String;
      Port : out Port_Number;
      OK   : out Boolean)
     with Post => (if not OK then Port = Default_Port);

   procedure Parse_Boolean
     (Raw : String;
      Val : out Boolean;
      OK  : out Boolean)
     with Post => (if not OK then not Val);

   --  Builds a Linux AF_UNIX socket path for PostgreSQL.
   --  Accepts either a direct socket path containing "/.s.PGSQL."
   --  (e.g. "/cloudsql/proj:region:inst/.s.PGSQL.5432") or a directory path
   --  (e.g. "/cloudsql/proj:region:inst"), appending "/.s.PGSQL.<PG_Port>".
   procedure Build_Unix_Socket_Path
     (PG_Host : Config_String;
      PG_Port : Port_Number;
      Path    : out Config_String;
      OK      : out Boolean)
     with Post => (if OK then Path.Length in 1 .. Max_Unix_Socket_Path
                   else Path.Length = 0);

end HTTP2_Webserver.Config;
