--  Pure SPARK Gold outbound HTTP/2 client adapter reusing HTTP2.Connection,
--  HTTP2.Frames, HTTP2.HPACK, and HTTP2.Fields without modifying http2/.

with HTTP2.Types;
with HTTP2.Connection;
with HTTP_Client.Types; use HTTP_Client.Types;

package HTTP_Client.HTTP2_Adapter
  with Pure, SPARK_Mode => On
is
   use type HTTP2.Types.Endpoint_Role;
   Max_H2_Rx_Buf : constant Positive := 32_768;
   subtype H2_Rx_Len_Type is Natural range 0 .. Max_H2_Rx_Buf;
   subtype H2_Rx_Buffer is Octet_Array (1 .. Max_H2_Rx_Buf);

   type H2_State is
     (H2_Idle,
      H2_Awaiting_Response,
      H2_Receiving_Body,
      H2_Complete,
      H2_Error);

   type HTTP2_Exchange is record
      Conn          : HTTP2.Connection.Connection;
      State         : H2_State                        := H2_Idle;
      Stream        : HTTP2.Types.Non_Zero_Stream_ID  := 1;
      Resp          : Response_Head                   := Empty_Response_Head;
      Interim_Count : Natural                         := 0;
      Rx_Buf        : H2_Rx_Buffer                    := [others => 0];
      Rx_Len        : H2_Rx_Len_Type                  := 0;
      Error_Status  : Client_Status                   := Status_OK;
   end record;

   function Exchange_Valid (Exch : HTTP2_Exchange) return Boolean is
     (HTTP2.Connection.Connection_Valid (Exch.Conn)
      and then Exch.Conn.Role = HTTP2.Types.Client)
     with Ghost;

   --  Initializes a client-role HTTP/2 connection and queues the 24-byte
   --  client connection preface + initial SETTINGS (ENABLE_PUSH = 0).
   procedure Initialize
     (Exch   : out HTTP2_Exchange;
      Status : out Client_Status)
     with Post => Exchange_Valid (Exch);

   --  Encodes and queues an outbound HTTP/2 request (pseudo-headers,
   --  validated lowercase headers, and optional DATA frames with END_STREAM).
   procedure Start_Request
     (Exch     : in out HTTP2_Exchange;
      Req      : Request_Spec;
      Req_Body : Octet_Array;
      Status   : out Client_Status)
     with Pre  => Exchange_Valid (Exch)
                  and then Req_Body'Length <= 16_384,
          Post => Exchange_Valid (Exch);

   --  Feeds incoming HTTP/2 wire bytes, processes complete frames via
   --  HTTP2.Connection.Process_Frame, appends DATA payload to Body_Buf, and
   --  replenishes flow-control windows automatically.
   procedure Feed_Bytes
     (Exch     : in out HTTP2_Exchange;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Status   : out Client_Status)
     with Pre  => Exchange_Valid (Exch)
                  and then Body_Len <= Body_Buf'Length
                  and then Input'Length <= 16_384
                  and then Body_Buf'Length <= 1_048_576,
          Post => Exchange_Valid (Exch)
                  and then Body_Len <= Body_Buf'Length;

   --  Drains queued outbound HTTP/2 wire bytes (preface, SETTINGS, HEADERS,
   --  DATA, ACKs, WINDOW_UPDATEs).
   procedure Drain_Outbound
     (Exch    : in out HTTP2_Exchange;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Exchange_Valid (Exch)
                  and then
                    Out_Buf'Length >=
                      HTTP2.Connection.Max_Outbound_Buffer_Size,
          Post => Exchange_Valid (Exch)
                  and then Out_Len <= Out_Buf'Length;

end HTTP_Client.HTTP2_Adapter;
