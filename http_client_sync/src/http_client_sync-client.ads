--  Standalone synchronous outbound HTTP/1.1 & HTTP/2 client driver over TCP
--  and TLS (with ALPN negotiation and TTL DNS caching) for jobs and workers.
--  (SPARK_Mode => Off at the I/O boundary).

with HTTP_Client.Types;
with HTTP_Client_Sync.Types; use HTTP_Client_Sync.Types;

package HTTP_Client_Sync.Client
  with SPARK_Mode => Off
is
   type Sync_Client is record
      DNS_Cache : DNS_Cache_Table.Cache_Table;
   end record;

   procedure Initialize (C : out Sync_Client);

   procedure Clear_DNS_Cache (C : in out Sync_Client);

   procedure Execute
     (C             : in out Sync_Client;
      Req           : HTTP_Client.Types.Request_Spec;
      Req_Body      : HTTP_Client.Types.Octet_Array;
      Cfg           : Client_Config;
      Resp_Head     : out HTTP_Client.Types.Response_Head;
      Resp_Body     : out HTTP_Client.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      Net_Status    : out Transport_Status;
      Proto_Status  : out HTTP_Client.Types.Client_Status);

end HTTP_Client_Sync.Client;
