--  SPARK Gold configuration, status, dual-stack DNS endpoint list, and
--  TTL cache types for HTTP_Client_Sync.

with Interfaces;
with TLS_Client.Types;
with TTL_Cache.Table;

package HTTP_Client_Sync.Types
  with SPARK_Mode => On
is
   type Protocol_Preference is
     (Prefer_Auto_ALPN,
      Force_HTTP_1_1,
      Force_HTTP_2);

   type Transport_Status is
     (Transport_OK,
      Transport_Invalid_Request,
      Transport_DNS_Error,
      Transport_Connect_Error,
      Transport_TLS_Error,
      Transport_IO_Error,
      Transport_Timeout,
      Transport_Protocol_Error);

   Max_CA_Len : constant Positive := TLS_Client.Types.Max_CA_Path_Length;
   subtype CA_Len_Type is Natural range 0 .. Max_CA_Len;

   type Client_Config is record
      Timeout_Ms      : Positive                 := 10_000;
      DNS_TTL_Seconds : Positive                 := 60;
      Protocol        : Protocol_Preference      := Prefer_Auto_ALPN;
      CA_File         : String (1 .. Max_CA_Len) := [others => ' '];
      CA_File_Len     : CA_Len_Type              := 0;
   end record;

   Default_Client_Config : constant Client_Config :=
     (Timeout_Ms      => 10_000,
      DNS_TTL_Seconds => 60,
      Protocol        => Prefer_Auto_ALPN,
      CA_File         => [others => ' '],
      CA_File_Len     => 0);

   function To_ALPN (Pref : Protocol_Preference)
     return TLS_Client.Types.ALPN_Preference
   is (case Pref is
         when Prefer_Auto_ALPN => TLS_Client.Types.ALPN_H2_Or_HTTP1_1,
         when Force_HTTP_1_1   => TLS_Client.Types.ALPN_HTTP1_1,
         when Force_HTTP_2     => TLS_Client.Types.ALPN_H2);

   procedure Set_CA_File
     (Cfg  : in out Client_Config;
      Path : String;
      OK   : out Boolean)
     with Post => (if OK then Cfg.CA_File_Len = Path'Length
                   else Cfg.CA_File_Len = 0);

   --  Dual-stack IPv4 + IPv6 resolved endpoint list stored in TTL_Cache.
   Max_DNS_Endpoints : constant Positive := 4;
   subtype DNS_Endpoint_Index is Positive range 1 .. Max_DNS_Endpoints;
   subtype DNS_Endpoint_Count is Natural range 0 .. Max_DNS_Endpoints;

   type Address_Family is (Family_None, Family_IPv4, Family_IPv6);
   type Addr_Bytes_16 is array (1 .. 16) of Interfaces.Unsigned_8;

   type Resolved_Endpoint is record
      Family   : Address_Family         := Family_None;
      Addr     : Addr_Bytes_16          := [others => 0];
      Scope_ID : Interfaces.Unsigned_32 := 0;
   end record;

   Empty_Endpoint : constant Resolved_Endpoint :=
     (Family => Family_None, Addr => [others => 0], Scope_ID => 0);

   type Endpoint_Array is array (DNS_Endpoint_Index) of Resolved_Endpoint;

   type DNS_Address_List is record
      Items : Endpoint_Array     := [others => Empty_Endpoint];
      Count : DNS_Endpoint_Count := 0;
   end record;

   Empty_DNS_List : constant DNS_Address_List :=
     (Items => [others => Empty_Endpoint], Count => 0);

   package DNS_Cache_Table is new TTL_Cache.Table
     (Value_Type  => DNS_Address_List,
      Empty_Value => Empty_DNS_List,
      Max_Entries => 64);

end HTTP_Client_Sync.Types;
