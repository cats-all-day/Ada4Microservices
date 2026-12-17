with Ada.Text_IO;
with HTTP2.Types;            use HTTP2.Types;
with HTTP2.HPACK;            use HTTP2.HPACK;
with HTTP2.Fields;           use HTTP2.Fields;
with HTTP2_Webserver.Router; use HTTP2_Webserver.Router;

procedure Test_HTTP2_Webserver is

   procedure Assert (Cond : Boolean; Msg : String);
   procedure Test_Router;

   procedure Assert (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Assert;

   procedure Test_Router is
      Req     : Field_List := Empty_Field_List;
      Rsp     : Field_List;
      Summary : Request_Summary;
      Buf     : Octet_Array (1 .. 64);
      Len     : Natural;
   begin
      --  GET / -> Route_Index
      Req.Count := 4;
      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (2) := Make_Field_From_String (":scheme", "http");
      Req.Items (3) := Make_Field_From_String (":authority", "localhost");
      Req.Items (4) := Make_Field_From_String (":path", "/");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Index and then not Summary.Is_Head
              and then not Summary.Is_Connect,
              "GET / routes to Route_Index");

      --  HEAD /health -> Route_Health + Is_Head
      Req.Items (1) := Make_Field_From_String (":method", "HEAD");
      Req.Items (4) := Make_Field_From_String (":path", "/health");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Health and then Summary.Is_Head,
              "HEAD /health routes to Route_Health with Is_Head");

      --  POST /echo -> Route_Echo
      Req.Items (1) := Make_Field_From_String (":method", "POST");
      Req.Items (4) := Make_Field_From_String (":path", "/echo");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Echo and then not Summary.Is_Head,
              "POST /echo routes to Route_Echo");

      --  OPTIONS * -> Route_Options
      Req.Items (1) := Make_Field_From_String (":method", "OPTIONS");
      Req.Items (4) := Make_Field_From_String (":path", "*");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Options,
              "OPTIONS * routes to Route_Options");

      --  GET /missing -> Route_Not_Found
      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (4) := Make_Field_From_String (":path", "/missing");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Not_Found,
              "GET /missing routes to Route_Not_Found");

      --  Format_Decimal
      Format_Decimal (0, Buf, Len);
      Assert (Len = 1 and then Octets_Equal_String (Buf (1 .. 1), "0"),
              "Format_Decimal(0) = '0'");
      Format_Decimal (12345, Buf, Len);
      Assert (Len = 5 and then Octets_Equal_String (Buf (1 .. 5), "12345"),
              "Format_Decimal(12345) = '12345'");

      --  Build_Response_Headers & Copy_Static_Body_Chunk
      Build_Response_Headers
        (Route_Index, Static_Body_Length (Route_Index), Rsp);
      Assert (Rsp.Count = 4
              and then Octets_Equal_String
                         (Rsp.Items (1).Value (1 .. Rsp.Items (1).Value_Len),
                          "200")
              and then Octets_Equal_String
                         (Rsp.Items (3).Value (1 .. Rsp.Items (3).Value_Len),
                          "31"),
              "200 OK headers for Route_Index with content-length 31");

      Copy_Static_Body_Chunk
        (Route_Index, 0, Static_Body_Length (Route_Index), Buf);
      Assert (Octets_Equal_String
                (Buf (1 .. Static_Body_Length (Route_Index)),
                 "Hello from SPARK HTTP/2 Server" & ASCII.LF),
              "Copy_Static_Body_Chunk copies Route_Index body");

      Build_Response_Headers
        (Route_Not_Found, Static_Body_Length (Route_Not_Found), Rsp);
      Assert (Octets_Equal_String
                (Rsp.Items (1).Value (1 .. Rsp.Items (1).Value_Len), "404")
              and then Octets_Equal_String
                         (Rsp.Items (3).Value (1 .. Rsp.Items (3).Value_Len),
                          "10"),
              "404 headers for Route_Not_Found");
   end Test_Router;

begin
   Test_Router;
   Ada.Text_IO.Put_Line ("PASS: All HTTP2_Webserver tests passed.");
end Test_HTTP2_Webserver;
