--  Standalone synchronous outbound HTTP/1.1 & HTTP/2 client driver over TCP
--  and TLS (with ALPN negotiation and TTL DNS caching) for jobs and workers.
--  Formally verified at SPARK Gold over the SPARK-contracted POSIX and
--  TLS_Client.Shim boundaries.

with HTTP_Client.Types;
with TLS_Client.Shim;
with HTTP_Client_Sync.Types; use HTTP_Client_Sync.Types;
with HTTP_Client_Sync.POSIX;

package HTTP_Client_Sync.Client
  with SPARK_Mode => On
is
   type Sync_Client is record
      DNS_Cache : DNS_Cache_Table.Cache_Table;
   end record;

   function Client_Valid (C : Sync_Client) return Boolean is
     (DNS_Cache_Table.Table_Invariant (C.DNS_Cache))
     with Ghost;

   procedure Initialize (C : out Sync_Client)
     with Global => null,
          Post   => Client_Valid (C);

   procedure Clear_DNS_Cache (C : in out Sync_Client)
     with Global => null,
          Pre    => Client_Valid (C),
          Post   => Client_Valid (C);

   procedure Execute
     (C             : in out Sync_Client;
      Req           : HTTP_Client.Types.Request_Spec;
      Req_Body      : HTTP_Client.Types.Octet_Array;
      Cfg           : Client_Config;
      Resp_Head     : out HTTP_Client.Types.Response_Head;
      Resp_Body     : out HTTP_Client.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      Net_Status    : out Transport_Status;
      Proto_Status  : out HTTP_Client.Types.Client_Status)
     with Global => (Input  => HTTP_Client_Sync.POSIX.Monotonic_Clock,
                     In_Out => (HTTP_Client_Sync.POSIX.POSIX_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Client_Valid (C),
          Post   => Client_Valid (C)
                    and then Resp_Body_Len <= Resp_Body'Length;

end HTTP_Client_Sync.Client;
