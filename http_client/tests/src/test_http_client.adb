--  Comprehensive unit & Sans-I/O protocol tests for http_client
--  (RFC 9112 HTTP/1.1 + RFC 9113 HTTP/2 against HTTP2.Connection server).

with Ada.Command_Line;
with Ada.Text_IO;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.HPACK;
with HTTP2.Connection;
with HTTP_Client.Types;   use HTTP_Client.Types;
with HTTP_Client.HTTP1;
with HTTP_Client.Session; use HTTP_Client.Session;

procedure Test_HTTP_Client is
   use Ada.Text_IO;
   use type HTTP2.Connection.Event_Kind;

   Passed : Natural := 0;
   Failed : Natural := 0;

   procedure Check (Name : String; Cond : Boolean);
   function To_Octets (S : String) return Octet_Array;
   function To_Str (B : Octet_Array) return String;
   procedure Test_URL_And_Validation;
   procedure Test_HTTP1_Encode_And_Parse;
   procedure Test_HTTP1_Security_Rejections;
   procedure Test_HTTP2_In_Memory_Loopback;

   procedure Check (Name : String; Cond : Boolean) is
   begin
      if Cond then
         Passed := Passed + 1;
      else
         Failed := Failed + 1;
         Put_Line ("FAIL: " & Name);
      end if;
   end Check;

   function To_Octets (S : String) return Octet_Array is
      Res : Octet_Array (1 .. S'Length);
   begin
      for I in 0 .. S'Length - 1 loop
         Res (1 + I) := Octet (Character'Pos (S (S'First + I)));
      end loop;
      return Res;
   end To_Octets;

   function To_Str (B : Octet_Array) return String is
      Res : String (1 .. B'Length);
   begin
      for I in 0 .. B'Length - 1 loop
         Res (1 + I) := Character'Val (Natural (B (B'First + I)));
      end loop;
      return Res;
   end To_Str;

   procedure Test_URL_And_Validation is
      Scheme : Scheme_Kind;
      Host   : Bounded_Host;
      Port   : Port_Number;
      Target : Bounded_Target;
      St     : Client_Status;
      Req    : Request_Spec := Empty_Request;
   begin
      Parse_URL ("https://api.example.com/v1/items?a=1",
                 Scheme, Host, Port, Target, St);
      Check ("parse https url ok",
             St = Status_OK and then Scheme = Scheme_HTTPS
             and then Port = 443
             and then Host.Data (1 .. Host.Length) = "api.example.com"
             and then Target.Data (1 .. Target.Length) = "/v1/items?a=1");

      Parse_URL ("http://127.0.0.1:8080", Scheme, Host, Port, Target, St);
      Check ("parse http port default target",
             St = Status_OK and then Scheme = Scheme_HTTP
             and then Port = 8080
             and then Host.Data (1 .. Host.Length) = "127.0.0.1"
             and then Target.Data (1 .. Target.Length) = "/");

      Parse_URL ("http://[::1]:8080/v2?x=1", Scheme, Host, Port, Target, St);
      Check ("parse ipv6 literal with port",
             St = Status_OK and then Scheme = Scheme_HTTP
             and then Port = 8080
             and then Host.Data (1 .. Host.Length) = "[::1]"
             and then Unbracket_Host (Host) = "::1"
             and then Target.Data (1 .. Target.Length) = "/v2?x=1");

      Parse_URL ("https://[2001:db8::1]/", Scheme, Host, Port, Target, St);
      Check ("parse ipv6 literal default port",
             St = Status_OK and then Scheme = Scheme_HTTPS
             and then Port = 443
             and then Host.Data (1 .. Host.Length) = "[2001:db8::1]"
             and then Unbracket_Host (Host) = "2001:db8::1");

      Parse_URL ("http://[::1/bad", Scheme, Host, Port, Target, St);
      Check ("reject unclosed ipv6 bracket", St = Status_Invalid_URL);

      Parse_URL ("http://[not-ipv6]/", Scheme, Host, Port, Target, St);
      Check ("reject invalid ipv6 literal", St = Status_Invalid_URL);

      Parse_URL ("http://user:pass@example.com/",
                 Scheme, Host, Port, Target, St);
      Check ("reject userinfo in url", St = Status_Invalid_URL);

      Parse_URL ("http://example.com/a" & ASCII.CR & ASCII.LF & "b",
                 Scheme, Host, Port, Target, St);
      Check ("reject CRLF in url", St = Status_Invalid_URL);

      Parse_URL ("ftp://example.com/", Scheme, Host, Port, Target, St);
      Check ("reject unsupported scheme", St = Status_Invalid_URL);

      --  CRLF and NUL header injection rejection
      Add_Header (Req, "X-Good", "ok-value", St);
      Check ("accept valid header", St = Status_OK);
      Add_Header (Req, "X-Bad", "val" & ASCII.CR & ASCII.LF & "Injected: 1",
                  St);
      Check ("reject CRLF in header value", St = Status_Invalid_Header);
      Add_Header (Req, "X-Bad", "val" & ASCII.NUL & "x", St);
      Check ("reject NUL in header value", St = Status_Invalid_Header);
      Add_Header (Req, "Bad Name", "val", St);
      Check ("reject space in header name", St = Status_Invalid_Header);
   end Test_URL_And_Validation;

   procedure Test_HTTP1_Encode_And_Parse is
      Exch     : Client_Exchange;
      Req      : Request_Spec := Empty_Request;
      Out_Buf  : Octet_Array (1 .. Min_Out_Buffer_Size);
      Out_Len  : Natural;
      Body_Buf : Octet_Array (1 .. 4_096) := [others => 0];
      Body_Len : Natural := 0;
      St       : Client_Status;
      CRLF     : constant String := ASCII.CR & ASCII.LF;
   begin
      --  1. POST request encoding + Content-Length response (byte-by-byte)
      Make_Host ("example.com", Req.Host, St);
      Check ("make host", St = Status_OK);
      Make_Target ("/submit", Req.Target, St);
      Check ("make target", St = Status_OK);
      Req.Method   := Method_POST;
      Req.Scheme   := Scheme_HTTP;
      Req.Port     := 8080;
      Req.Body_Len := 5;
      Add_Header (Req, "Content-Type", "text/plain", St);
      Check ("add content-type", St = Status_OK);

      Initialize (Exch, Proto_HTTP_1_1, St);
      Check ("init h1", St = Status_OK);
      Begin_Request (Exch, Req, To_Octets ("hello"), Out_Buf, Out_Len, St);
      Check ("begin h1 post", St = Status_OK);
      Check ("encoded request exact",
             To_Str (Out_Buf (1 .. Out_Len)) =
               "POST /submit HTTP/1.1" & CRLF
               & "Host: example.com:8080" & CRLF
               & "Content-Length: 5" & CRLF
               & "Content-Type: text/plain" & CRLF
               & CRLF & "hello");

      --  Feed interim 100 Continue + 200 OK with Content-Length byte-by-byte
      declare
         Raw : constant Octet_Array := To_Octets
           ("HTTP/1.1 100 Continue" & CRLF & CRLF
            & "HTTP/1.1 200 OK" & CRLF
            & "Content-Length: 7" & CRLF
            & "X-Test: yes" & CRLF
            & CRLF & "payload");
      begin
         Body_Len := 0;
         for I in Raw'Range loop
            Feed_Response
              (Exch, Raw (I .. I), Body_Buf, Body_Len, Out_Buf, Out_Len, St);
            if I < Raw'Last then
               Check ("trickle need more", St = Status_Need_More_Data);
            else
               Check ("trickle complete", St = Status_OK);
            end if;
         end loop;
         Check ("100+200 status 200",
                Is_Complete (Exch)
                and then Get_Response_Head (Exch).Status_Code = 200);
         Check ("100+200 body exact",
                To_Str (Body_Buf (1 .. Body_Len)) = "payload");
      end;

      --  2. Chunked transfer encoding with extension and trailer
      Req := Empty_Request;
      Make_Host ("example.com", Req.Host, St);
      Initialize (Exch, Proto_HTTP_1_1, St);
      Begin_Request (Exch, Req, To_Octets (""), Out_Buf, Out_Len, St);
      Check ("begin chunked test", St = Status_OK);
      Body_Len := 0;
      Feed_Response
        (Exch,
         To_Octets
           ("HTTP/1.1 200 OK" & CRLF
            & "Transfer-Encoding: chunked" & CRLF & CRLF
            & "4;ext=1" & CRLF & "Wiki" & CRLF
            & "5" & CRLF & "pedia" & CRLF
            & "0" & CRLF
            & "X-Checksum: abc" & CRLF
            & CRLF),
         Body_Buf, Body_Len, Out_Buf, Out_Len, St);
      Check ("chunked complete", St = Status_OK and then Is_Complete (Exch));
      Check ("chunked body exact",
             To_Str (Body_Buf (1 .. Body_Len)) = "Wikipedia");

      --  3. HEAD bodyless response (even with Content-Length: 500)
      Req := Empty_Request;
      Make_Host ("example.com", Req.Host, St);
      Req.Method := Method_HEAD;
      Initialize (Exch, Proto_HTTP_1_1, St);
      Begin_Request (Exch, Req, To_Octets (""), Out_Buf, Out_Len, St);
      Body_Len := 0;
      Feed_Response
        (Exch,
         To_Octets ("HTTP/1.1 200 OK" & CRLF & "Content-Length: 500"
                    & CRLF & CRLF),
         Body_Buf, Body_Len, Out_Buf, Out_Len, St);
      Check ("HEAD completes immediately with 0 body",
             St = Status_OK and then Body_Len = 0);

      --  4. 204 No Content bodyless response
      Req := Empty_Request;
      Make_Host ("example.com", Req.Host, St);
      Initialize (Exch, Proto_HTTP_1_1, St);
      Begin_Request (Exch, Req, To_Octets (""), Out_Buf, Out_Len, St);
      Body_Len := 0;
      Feed_Response
        (Exch,
         To_Octets ("HTTP/1.1 204 No Content" & CRLF & CRLF),
         Body_Buf, Body_Len, Out_Buf, Out_Len, St);
      Check ("204 completes immediately",
             St = Status_OK
             and then Get_Response_Head (Exch).Status_Code = 204
             and then Body_Len = 0);

      --  5. EOF-delimited body
      Req := Empty_Request;
      Make_Host ("example.com", Req.Host, St);
      Initialize (Exch, Proto_HTTP_1_1, St);
      Begin_Request (Exch, Req, To_Octets (""), Out_Buf, Out_Len, St);
      Body_Len := 0;
      Feed_Response
        (Exch,
         To_Octets ("HTTP/1.1 200 OK" & CRLF & CRLF & "until-eof"),
         Body_Buf, Body_Len, Out_Buf, Out_Len, St);
      Check ("EOF body waits for EOF", St = Status_Need_More_Data);
      Feed_EOF (Exch, St);
      Check ("EOF completes body",
             St = Status_OK
             and then To_Str (Body_Buf (1 .. Body_Len)) = "until-eof");
   end Test_HTTP1_Encode_And_Parse;

   procedure Test_HTTP1_Security_Rejections is
      P        : HTTP_Client.HTTP1.HTTP1_Parser;
      Body_Buf : Octet_Array (1 .. 256) := [others => 0];
      Body_Len : Natural := 0;
      Consumed : Natural;
      St       : Client_Status;
      CRLF     : constant String := ASCII.CR & ASCII.LF;
   begin
      --  Conflicting Transfer-Encoding + Content-Length
      HTTP_Client.HTTP1.Initialize (P, Method_GET);
      HTTP_Client.HTTP1.Feed
        (P,
         To_Octets ("HTTP/1.1 200 OK" & CRLF
                    & "Transfer-Encoding: chunked" & CRLF
                    & "Content-Length: 5" & CRLF & CRLF),
         Body_Buf, Body_Len, Consumed, St);
      Check ("reject TE+CL conflict", St = Status_Invalid_Response);

      --  Conflicting duplicate Content-Length
      HTTP_Client.HTTP1.Initialize (P, Method_GET);
      HTTP_Client.HTTP1.Feed
        (P,
         To_Octets ("HTTP/1.1 200 OK" & CRLF
                    & "Content-Length: 5" & CRLF
                    & "Content-Length: 6" & CRLF & CRLF),
         Body_Buf, Body_Len, Consumed, St);
      Check ("reject differing duplicate CL", St = Status_Invalid_Response);

      --  Obs-fold header rejection
      HTTP_Client.HTTP1.Initialize (P, Method_GET);
      HTTP_Client.HTTP1.Feed
        (P,
         To_Octets ("HTTP/1.1 200 OK" & CRLF
                    & "X-A: 1" & CRLF
                    & " folded" & CRLF & CRLF),
         Body_Buf, Body_Len, Consumed, St);
      Check ("reject obs-fold", St = Status_Invalid_Header);

      --  Bare LF rejection
      HTTP_Client.HTTP1.Initialize (P, Method_GET);
      HTTP_Client.HTTP1.Feed
        (P,
         To_Octets ("HTTP/1.1 200 OK" & ASCII.LF & ASCII.LF),
         Body_Buf, Body_Len, Consumed, St);
      Check ("reject bare LF", St = Status_Invalid_Response);

      --  Truncated fixed-length body on EOF
      HTTP_Client.HTTP1.Initialize (P, Method_GET);
      HTTP_Client.HTTP1.Feed
        (P,
         To_Octets ("HTTP/1.1 200 OK" & CRLF
                    & "Content-Length: 10" & CRLF & CRLF & "short"),
         Body_Buf, Body_Len, Consumed, St);
      Check ("truncated waits before EOF", St = Status_Need_More_Data);
      HTTP_Client.HTTP1.Feed_EOF (P, St);
      Check ("truncated fails on EOF", St = Status_Invalid_Response);
   end Test_HTTP1_Security_Rejections;

   procedure Test_HTTP2_In_Memory_Loopback is
      Client_Exch : Client_Exchange;
      Srv_Conn    : HTTP2.Connection.Connection;
      Req         : Request_Spec := Empty_Request;
      C_Out       : Octet_Array (1 .. Min_Out_Buffer_Size);
      C_Out_Len   : Natural;
      S_Out       : Octet_Array (1 .. Min_Out_Buffer_Size);
      S_Out_Len   : Natural;
      Body_Buf    : Octet_Array (1 .. 4_096) := [others => 0];
      Body_Len    : Natural := 0;
      St          : Client_Status;
      H2_St       : HTTP2.Types.Protocol_Status;
      Consumed    : Natural;
      Pos         : Natural;
      Hdr         : HTTP2.Frames.Frame_Header;
      Evt         : HTTP2.Connection.Inbound_Event;
      Got_Req_Hdr : Boolean := False;
      Got_Req_Dat : Boolean := False;
      Resp_Fields : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
   begin
      HTTP2.Connection.Initialize (Srv_Conn, HTTP2.Types.Server);

      Make_Host ("svc.internal", Req.Host, St);
      Make_Target ("/api/echo", Req.Target, St);
      Req.Method   := Method_POST;
      Req.Scheme   := Scheme_HTTPS;
      Req.Port     := 443;
      Req.Body_Len := 6;
      Add_Header (Req, "X-Client", "ada4m", St);

      Initialize (Client_Exch, Proto_HTTP_2, St);
      Check ("init h2 client", St = Status_OK);
      Begin_Request (Client_Exch, Req, To_Octets ("ping!!"),
                     C_Out, C_Out_Len, St);
      Check ("begin h2 request", St = Status_OK and then C_Out_Len > 24);

      --  Feed client bytes into HTTP2.Connection (Server role)
      HTTP2.Connection.Consume_Client_Preface
        (Srv_Conn, C_Out (1 .. C_Out_Len), Consumed, H2_St);
      Check ("server consumed client preface",
             HTTP2.Types.Is_OK (H2_St) and then Consumed = 24);

      Pos := Consumed + 1;
      while Pos + HTTP2.Types.Frame_Header_Size - 1 <= C_Out_Len loop
         Hdr := HTTP2.Frames.Decode_Header
           (C_Out (Pos .. Pos + HTTP2.Types.Frame_Header_Size - 1));
         declare
            P_First : constant Positive := Pos + HTTP2.Types.Frame_Header_Size;
            P_Last  : constant Natural  := P_First + Natural (Hdr.Length) - 1;
         begin
            HTTP2.Connection.Process_Frame
              (Srv_Conn, Hdr, C_Out (P_First .. P_Last), Evt);
            if Evt.Kind = HTTP2.Connection.Event_Headers_Received then
               Got_Req_Hdr := True;
            elsif Evt.Kind = HTTP2.Connection.Event_Data_Received then
               Got_Req_Dat := True;
            end if;
            Pos := P_Last + 1;
         end;
      end loop;
      Check ("server received H2 HEADERS and DATA",
             Got_Req_Hdr and then Got_Req_Dat);

      --  Server queues 200 OK response + DATA
      Resp_Fields.Count := 2;
      Resp_Fields.Items (1) :=
        HTTP2.HPACK.Make_Field_From_String (":status", "200");
      Resp_Fields.Items (2) :=
        HTTP2.HPACK.Make_Field_From_String ("content-type", "text/plain");
      HTTP2.Connection.Queue_Response_Headers
        (Srv_Conn, 1, Resp_Fields, False, True, H2_St);
      Check ("server queued H2 response headers", HTTP2.Types.Is_OK (H2_St));
      HTTP2.Connection.Queue_Data
        (Srv_Conn, 1, To_Octets ("pong-h2!"), True, H2_St);
      Check ("server queued H2 response data", HTTP2.Types.Is_OK (H2_St));
      HTTP2.Connection.Drain_Outbound (Srv_Conn, S_Out, S_Out_Len);

      --  Feed server bytes back to Client_Exchange
      Feed_Response (Client_Exch, S_Out (1 .. S_Out_Len),
                     Body_Buf, Body_Len, C_Out, C_Out_Len, St);
      Check ("h2 client exchange complete",
             St = Status_OK and then Is_Complete (Client_Exch));
      Check ("h2 status 200",
             Get_Response_Head (Client_Exch).Status_Code = 200);
      Check ("h2 body exact",
             To_Str (Body_Buf (1 .. Body_Len)) = "pong-h2!");
   end Test_HTTP2_In_Memory_Loopback;

begin
   Test_URL_And_Validation;
   Test_HTTP1_Encode_And_Parse;
   Test_HTTP1_Security_Rejections;
   Test_HTTP2_In_Memory_Loopback;

   Put_Line ("http_client tests: " & Passed'Image & " passed," &
               Failed'Image & " failed.");
   if Failed > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_HTTP_Client;
