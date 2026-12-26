--  Pure SPARK Gold RFC 9112 HTTP/1.1 outbound request encoder and zero-heap
--  streaming response parser.

with Interfaces;
with HTTP_Client.Types; use HTTP_Client.Types;

package HTTP_Client.HTTP1
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   Max_Line_Bytes        : constant Positive := 4_608;
   Max_Interim_Responses : constant Positive := 4;

   subtype Line_Length_Type is Natural range 0 .. Max_Line_Bytes;
   subtype Line_Buffer is Octet_Array (1 .. Max_Line_Bytes);

   --  Encodes an HTTP/1.1 request line + headers + terminating CRLF into
   --  Out_Buf. Automatically emits Host (unless supplied) and Content-Length
   --  (when Body_Len > 0 or method is POST/PUT/PATCH and not supplied).
   --  Rejects invalid targets, hosts, CRLF/NUL injection, and framing
   --  conflicts.
   procedure Encode_Request_Head
     (Req     : Request_Spec;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural;
      Status  : out Client_Status)
     with Pre  => Out_Buf'Length <= 65_536,
          Post => (if Status = Status_OK then
                     Out_Len in 1 .. Out_Buf'Length
                   else
                     Out_Len = 0);

   type Parser_State is
     (State_Status_Line,
      State_Headers,
      State_Body_Fixed,
      State_Chunk_Size,
      State_Chunk_Data,
      State_Chunk_CRLF,
      State_Trailers,
      State_Body_EOF,
      State_Complete,
      State_Error);

   type HTTP1_Parser is record
      State                 : Parser_State     := State_Status_Line;
      Request_Method        : HTTP_Method      := Method_GET;
      Resp                  : Response_Head    := Empty_Response_Head;
      Interim_Count         : Natural          := 0;
      Line_Buf              : Line_Buffer      := [others => 0];
      Line_Len              : Line_Length_Type := 0;
      Remaining_Bytes       : UInt32           := 0;
      Chunk_CRLF_Seen_CR    : Boolean          := False;
      HTTP_Version_1_0      : Boolean          := False;
      Has_Keep_Alive        : Boolean          := False;
      Saw_Transfer_Encoding : Boolean          := False;
      Saw_Content_Length    : Boolean          := False;
      Error_Status          : Client_Status    := Status_OK;
   end record;

   procedure Initialize
     (P      : out HTTP1_Parser;
      Method : HTTP_Method)
     with Post => P.State = State_Status_Line
                  and then P.Request_Method = Method;

   --  Streams incoming wire bytes into the HTTP/1.1 parser, appending decoded
   --  response body octets into Body_Buf (starting at Body_Len + 1).
   --  Returns:
   --    Status_OK             when P.State = State_Complete
   --    Status_Need_More_Data when more input bytes (or Feed_EOF) are needed
   --    error Client_Status   when P.State = State_Error
   procedure Feed
     (P        : in out HTTP1_Parser;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Consumed : out Natural;
      Status   : out Client_Status)
     with Pre  => Body_Len <= Body_Buf'Length
                  and then Input'Length <= 65_536
                  and then Body_Buf'Length <= 1_048_576,
          Post => Body_Len <= Body_Buf'Length
                  and then Consumed <= Input'Length
                  and then (if Status = Status_OK then
                              P.State = State_Complete);

   --  Signals transport EOF from the remote peer.
   --  Completes close-delimited (State_Body_EOF) responses cleanly; fails
   --  truncated fixed-length/chunked/header responses.
   procedure Feed_EOF
     (P      : in out HTTP1_Parser;
      Status : out Client_Status)
     with Post => (if Status = Status_OK then P.State = State_Complete);

end HTTP_Client.HTTP1;
