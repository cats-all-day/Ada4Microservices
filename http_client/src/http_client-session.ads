--  Pure SPARK Gold unified Sans-I/O outbound HTTP client session supporting
--  both HTTP/1.1 (RFC 9112) and HTTP/2 (RFC 9113) behind a single API.

with HTTP2.Connection;
with HTTP_Client.Types;         use HTTP_Client.Types;
with HTTP_Client.HTTP1;
with HTTP_Client.HTTP2_Adapter;

package HTTP_Client.Session
  with Pure, SPARK_Mode => On
is
   Min_Out_Buffer_Size : constant Positive :=
     HTTP2.Connection.Max_Outbound_Buffer_Size;

   type Session_State is
     (Session_Idle,
      Session_Active,
      Session_Complete,
      Session_Error);

   type Client_Exchange is record
      Proto        : Protocol_Version                  := Proto_HTTP_1_1;
      State        : Session_State                     := Session_Idle;
      Error_Status : Client_Status                     := Status_OK;
      H1           : HTTP_Client.HTTP1.HTTP1_Parser;
      H2           : HTTP_Client.HTTP2_Adapter.HTTP2_Exchange;
   end record;

   function Exchange_Valid (Exch : Client_Exchange) return Boolean is
     (if Exch.Proto = Proto_HTTP_2 then
        HTTP_Client.HTTP2_Adapter.Exchange_Valid (Exch.H2)
      else True)
     with Ghost;

   function Is_Complete (Exch : Client_Exchange) return Boolean is
     (Exch.State = Session_Complete);

   function Is_Error (Exch : Client_Exchange) return Boolean is
     (Exch.State = Session_Error);

   function Get_Response_Head (Exch : Client_Exchange) return Response_Head is
     (if Exch.Proto = Proto_HTTP_2 then Exch.H2.Resp else Exch.H1.Resp);

   procedure Initialize
     (Exch   : out Client_Exchange;
      Proto  : Protocol_Version;
      Status : out Client_Status)
     with Post => Exchange_Valid (Exch)
                  and then Exch.Proto = Proto;

   --  Begins an outbound HTTP request and emits initial wire bytes into
   --  Out_Buf (1 .. Out_Len) (HTTP/1.1 head+body or HTTP/2 preface+SETTINGS+
   --  HEADERS+DATA).
   procedure Begin_Request
     (Exch     : in out Client_Exchange;
      Req      : Request_Spec;
      Req_Body : Octet_Array;
      Out_Buf  : out Octet_Array;
      Out_Len  : out Natural;
      Status   : out Client_Status)
     with Pre  => Exchange_Valid (Exch)
                  and then Req_Body'Length <= 16_384
                  and then Out_Buf'Length >= Min_Out_Buffer_Size
                  and then Out_Buf'Length <= 65_536,
          Post => Exchange_Valid (Exch)
                  and then Out_Len <= Out_Buf'Length;

   --  Feeds incoming transport bytes into the active exchange, appending
   --  decoded response body octets to Body_Buf and emitting any protocol
   --  control responses (e.g. HTTP/2 SETTINGS ACK / PING ACK / WINDOW_UPDATE)
   --  into Out_Buf (1 .. Out_Len).
   procedure Feed_Response
     (Exch     : in out Client_Exchange;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Out_Buf  : out Octet_Array;
      Out_Len  : out Natural;
      Status   : out Client_Status)
     with Pre  => Exchange_Valid (Exch)
                  and then Body_Len <= Body_Buf'Length
                  and then Input'Length <= 16_384
                  and then Body_Buf'Length <= 1_048_576
                  and then Out_Buf'Length >= Min_Out_Buffer_Size,
          Post => Exchange_Valid (Exch)
                  and then Body_Len <= Body_Buf'Length
                  and then Out_Len <= Out_Buf'Length;

   --  Signals transport EOF from the remote peer.
   procedure Feed_EOF
     (Exch   : in out Client_Exchange;
      Status : out Client_Status)
     with Pre  => Exchange_Valid (Exch),
          Post => Exchange_Valid (Exch);

end HTTP_Client.Session;
