--  Test suite for HTTP2_Router.

with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2.Connection;
with JSON_Binder.Types;
with App_Auth.Types;
with App_Auth.Principal;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Params;       use HTTP2_Router.Params;
with HTTP2_Router.Auth;         use HTTP2_Router.Auth;
with HTTP2_Router.Pipeline;     use HTTP2_Router.Pipeline;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;       use HTTP2_Router.Health;
with HTTP2_Router.JSON_Glue;
with HTTP2_Router.Session;
with Spark_Router_Verify;

procedure Test_HTTP2_Router is
   use type Interfaces.Unsigned_32;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Test_Types_And_Head;
   procedure Test_Dispatch;
   procedure Test_Health;
   procedure Test_JSON_Glue;
   procedure Test_Auth_Policy_And_Dispatch;
   procedure Test_Path_And_Query_Params;
   procedure Test_Three_Phase_Pipeline;
   procedure Test_Session_E2E;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   procedure Test_Types_And_Head is
      Allow_Buf : HTTP2.Types.Octet_Array (1 .. 64);
      Allow_Len : Natural;
      Num_Buf   : HTTP2.Types.Octet_Array (1 .. 20);
      Num_Len   : Natural;
      Fields    : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Head      : Request_Head;
   begin
      Check (Parse_Method (HTTP2.HPACK.Make_Field_From_String
               (":method", "GET").Value (1 .. 3)) = Method_GET,
             "Parse_Method GET");
      Check (Parse_Method (HTTP2.HPACK.Make_Field_From_String
               (":method", "DELETE").Value (1 .. 6)) = Method_DELETE,
             "Parse_Method DELETE");
      Check (Parse_Method (HTTP2.HPACK.Make_Field_From_String
               (":method", "TRACE").Value (1 .. 5)) = Method_Unknown,
             "Parse_Method TRACE unknown");

      Format_Allow_Header
        (Union_Methods (GET_And_HEAD, Single_Method (Method_POST)),
         Allow_Buf, Allow_Len);
      Check (HTTP2.Fields.Octets_Equal_String
               (Allow_Buf (1 .. Allow_Len), "GET, HEAD, POST"),
             "Format_Allow_Header GET, HEAD, POST");

      Format_UInt64_Decimal (0, Num_Buf, Num_Len);
      Check (HTTP2.Fields.Octets_Equal_String (Num_Buf (1 .. Num_Len), "0"),
             "Format_UInt64_Decimal 0");
      Format_UInt64_Decimal (Interfaces.Unsigned_64'Last, Num_Buf, Num_Len);
      Check (HTTP2.Fields.Octets_Equal_String
               (Num_Buf (1 .. Num_Len), "18446744073709551615"),
             "Format_UInt64_Decimal max");

      Check (Format_Status_Code (Status_405_Method_Not_Allowed) = "405",
             "Format_Status_Code 405");

      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items?verbose=1&dry=true");
      Append_Header
        (Fields, "content-type", "application/json; charset=utf-8");
      Append_Header (Fields, "content-length", "42");
      Extract_Request_Head (Fields, Head);

      Check (Head.Method = Method_POST, "Head method POST");
      Check (Head.Has_Query, "Head Has_Query");
      Check (not Head.Path_Too_Long, "Head path not too long");
      Check (Paths_Equal (Head.Path, Make_Path ("/api/items")),
             "Head stripped query string");
      Check (Head.Has_Content_Type and then not Head.Content_Type_Too_Long,
             "Head content-type extracted");
      Check (Head.Has_Content_Length and then not Head.Content_Length_Bad
               and then Head.Content_Length = 42,
             "Head content-length 42");

      --  Bad content-length detection
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-length", "12x");
      Extract_Request_Head (Fields, Head);
      Check (Head.Content_Length_Bad, "Head bad content-length");

      --  Conflicting content-length headers
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-length", "10");
      Append_Header (Fields, "content-length", "12");
      Extract_Request_Head (Fields, Head);
      Check (Head.Content_Length_Bad, "Head conflicting content-length");

      --  Overlong path detection
      declare
         Long_Path : constant String (1 .. Max_Path_Length + 1) :=
           [others => 'a'];
      begin
         Fields := HTTP2.HPACK.Empty_Field_List;
         Append_Header (Fields, ":method", "GET");
         Append_Header (Fields, ":path", Long_Path);
         Extract_Request_Head (Fields, Head);
         Check (Head.Path_Too_Long, "Head path too long");
      end;

      Ada.Text_IO.Put_Line ("PASS: Test_Types_And_Head");
   end Test_Types_And_Head;

   procedure Test_Dispatch is
      Table   : Route_Table := Empty_Route_Table;
      OK      : Boolean;
      Res     : Match_Result;
      Headers : HTTP2.HPACK.Field_List;
      Body_B  : HTTP2.Types.Octet_Array (1 .. Max_Dispatch_Error_Body_Size);
      Body_L  : Natural;
   begin
      Add_Route
        (Table,
         Make_Route
           ("/api/items", Single_Method (Method_GET),
            Target_Handler, Handler => 1),
         OK);
      Check (OK, "Add GET /api/items");

      Add_Route
        (Table,
         Make_Route
           ("/api/items", Single_Method (Method_POST),
            Target_Handler, Handler => 2, Max_Body_Bytes => 512),
         OK);
      Check (OK, "Add POST /api/items");

      Add_Route
        (Table,
         Make_Route
           ("/healthz", GET_And_HEAD, Target_Health_Live),
         OK);
      Check (OK, "Add /healthz");

      Add_Route
        (Table,
         Make_Route
           ("/api/v1", GET_And_HEAD, Target_Handler, Handler => 3,
            Match_Kind => Match_Prefix),
         OK);
      Check (OK, "Add /api/v1 prefix");

      --  Exact matches across multiple routes sharing a path
      Match_Route
        (Table, Method_GET, Make_Path ("/api/items"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 1,
             "Match GET /api/items");

      Match_Route
        (Table, Method_POST, Make_Path ("/api/items"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 2
               and then Res.Max_Body_Bytes = 512,
             "Match POST /api/items");

      --  405 with exact union of methods on matched path
      Match_Route
        (Table, Method_DELETE, Make_Path ("/api/items"), False, Res);
      Check (Res.Outcome = Match_Method_Not_Allowed
               and then Res.HTTP_Status = Status_405_Method_Not_Allowed
               and then Res.Allowed_Methods (Method_GET)
               and then Res.Allowed_Methods (Method_POST)
               and then not Res.Allowed_Methods (Method_DELETE),
             "405 union GET+POST for DELETE /api/items");

      Build_Dispatch_Error_Response
        (Res, Method_DELETE, Headers, Body_B, Body_L);
      Check (Headers.Count = 5 and then Body_L > 0,
             "405 response headers & body");
      Check (HTTP2.Fields.Octets_Equal_String
               (HTTP2.HPACK.Field_Value (Headers, 1), "405"),
             "405 :status header");
      Check (HTTP2.Fields.Octets_Equal_String
               (HTTP2.HPACK.Field_Name (Headers, 2), "allow")
               and then HTTP2.Fields.Octets_Equal_String
                 (HTTP2.HPACK.Field_Value (Headers, 2), "GET, POST"),
             "405 allow header GET, POST");

      --  HEAD 405 suppresses body bytes
      Build_Dispatch_Error_Response
        (Res, Method_HEAD, Headers, Body_B, Body_L);
      Check (Headers.Count = 5 and then Body_L = 0,
             "HEAD 405 empty body");

      --  404 for unmatched path
      Match_Route (Table, Method_GET, Make_Path ("/nope"), False, Res);
      Check (Res.Outcome = Match_Not_Found
               and then Res.HTTP_Status = Status_404_Not_Found
               and then Res.Allowed_Methods = No_Methods,
             "404 unmatched path");

      --  Segment-safe prefix matching
      Match_Route
        (Table, Method_GET, Make_Path ("/api/v1/items"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 3,
             "Prefix matches /api/v1/items");

      Match_Route
        (Table, Method_GET, Make_Path ("/api/v1"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 3,
             "Prefix matches /api/v1");

      Match_Route
        (Table, Method_GET, Make_Path ("/api/v1_evil/items"), False, Res);
      Check (Res.Outcome = Match_Not_Found,
             "Prefix rejects /api/v1_evil/items");

      --  Removed static paths return clean 404 Not Found
      Match_Route
        (Table, Method_GET, Make_Path ("/static/app.js"), False, Res);
      Check (Res.Outcome = Match_Not_Found
               and then Res.HTTP_Status = Status_404_Not_Found,
             "404 on removed /static/app.js");

      --  414 URI too long
      Match_Route (Table, Method_GET, Empty_Path, True, Res);
      Check (Res.Outcome = Match_URI_Too_Long
               and then Res.HTTP_Status = Status_414_URI_Too_Long,
             "414 URI too long");

      Build_Dispatch_Error_Response (Res, Method_GET, Headers, Body_B, Body_L);
      Check (Headers.Count = 4
               and then HTTP2.Fields.Octets_Equal_String
                 (HTTP2.HPACK.Field_Value (Headers, 1), "414"),
             "414 response headers");

      Ada.Text_IO.Put_Line ("PASS: Test_Dispatch");
   end Test_Dispatch;

   procedure Test_Health is
      Headers : HTTP2.HPACK.Field_List;
      Body_B  : HTTP2.Types.Octet_Array (1 .. Max_Health_Body_Size);
      Body_L  : Natural;
      Code    : HTTP_Status_Code;
      Ready_S : Readiness_State := Default_Readiness;
   begin
      Handle_Liveness (Method_GET, Headers, Body_B, Body_L, Code);
      Check (Code = Status_200_OK and then Headers.Count = 5
               and then HTTP2.Fields.Octets_Equal_String
                 (Body_B (1 .. Body_L), "{""status"":""alive""}"),
             "GET /healthz 200 alive");

      Handle_Liveness (Method_HEAD, Headers, Body_B, Body_L, Code);
      Check (Code = Status_200_OK and then Body_L = 0,
             "HEAD /healthz 200 empty body");

      Handle_Liveness (Method_POST, Headers, Body_B, Body_L, Code);
      Check (Code = Status_405_Method_Not_Allowed and then Headers.Count = 6,
             "POST /healthz 405");

      --  Readiness: all healthy
      Ready_S.Available_Pool_Slots := 7;
      Handle_Readiness (Method_GET, Ready_S, Headers, Body_B, Body_L, Code);
      Check (Code = Status_200_OK and then Body_L > 0,
             "GET /readyz 200 ready");

      --  Readiness: pool down -> 503
      Ready_S.Pool_Ready := False;
      Handle_Readiness (Method_GET, Ready_S, Headers, Body_B, Body_L, Code);
      Check (Code = Status_503_Service_Unavailable and then Body_L > 0,
             "GET /readyz 503 pool down");

      --  Readiness: backend down -> 503
      Ready_S.Pool_Ready    := True;
      Ready_S.Backend_Ready := False;
      Handle_Readiness (Method_HEAD, Ready_S, Headers, Body_B, Body_L, Code);
      Check (Code = Status_503_Service_Unavailable and then Body_L = 0,
             "HEAD /readyz 503 backend down empty body");

      --  Readiness: shutting down -> 503
      Ready_S.Backend_Ready := True;
      Ready_S.Shutting_Down := True;
      Handle_Readiness (Method_GET, Ready_S, Headers, Body_B, Body_L, Code);
      Check (Code = Status_503_Service_Unavailable,
             "GET /readyz 503 shutting down");

      --  Readiness: POST -> 405
      Handle_Readiness (Method_POST, Ready_S, Headers, Body_B, Body_L, Code);
      Check (Code = Status_405_Method_Not_Allowed,
             "POST /readyz 405");

      Ada.Text_IO.Put_Line ("PASS: Test_Health");
   end Test_Health;

   procedure Test_JSON_Glue is
      use Spark_Router_Verify;
      use HTTP2_Router.JSON_Glue;

      function To_Octets (S : String) return HTTP2.Types.Octet_Array;

      function To_Octets (S : String) return HTTP2.Types.Octet_Array is
         Res : HTTP2.Types.Octet_Array (1 .. S'Length);
      begin
         Copy_String_To_HTTP2 (S, Res);
         return Res;
      end To_Octets;

      Fields  : HTTP2.HPACK.Field_List;
      R_Hdrs  : HTTP2.HPACK.Field_List;
      R_Body  : HTTP2.Types.Octet_Array (1 .. 1_024);
      R_Len   : Natural;
      Code    : HTTP_Status_Code;
      B_St    : JSON_Binder.Types.Bind_Status;
      Item    : Create_Item_Response;
      S_St    : JSON_Binder.Types.Bind_Status;
   begin
      --  1. Valid POST -> 201 Created
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-type", "application/json");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      =>
           To_Octets ("{""name"":""widget"",""quantity"":5}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_201_Created
               and then JSON_Binder.Types.Is_OK (B_St)
               and then HTTP2.Fields.Octets_Equal_String
                 (R_Body (1 .. R_Len),
                  "{""accepted"":true,""item_id"":5,""name"":""widget""}"),
             "Valid JSON POST 201");

      --  2. Mixed-case Content-Type with charset parameter
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header
        (Fields, "content-type", "APPLICATION/JSON; charset=utf-8");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""ok"",""quantity"":1}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_201_Created, "Mixed-case JSON Content-Type 201");

      --  3. HEAD suppresses body bytes
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "HEAD");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-type", "application/json");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""ok"",""quantity"":1}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_201_Created and then R_Len = 0,
             "HEAD JSON endpoint empty body");

      --  4. Malformed JSON -> 400
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-type", "application/json");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""broken"""),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_400_Bad_Request
               and then not JSON_Binder.Types.Is_OK (B_St),
             "Malformed JSON 400");

      --  5. Integer range overflow -> 400 (default) and 422 (opt-in)
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      =>
           To_Octets ("{""name"":""big"",""quantity"":99999}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_400_Bad_Request, "Range overflow 400");

      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      =>
           To_Octets ("{""name"":""big"",""quantity"":99999}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St,
         Map_Schema_To_400 => False);
      Check (Code = Status_422_Unprocessable_Entity, "Range overflow 422");

      --  6. Missing required field -> 400
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""only""}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_400_Bad_Request, "Missing required field 400");

      --  7. Unknown field -> 400
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets
           ("{""name"":""a"",""quantity"":1,""extra"":true}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_400_Bad_Request, "Unknown field 400");

      --  8. Oversized body (length > limit) -> 413
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      =>
           To_Octets ("{""name"":""toolong"",""quantity"":1}"),
         Body_Overflowed   => False,
         Max_Body_Bytes    => 10,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_413_Payload_Too_Large, "Body > Max_Body_Bytes 413");

      --  9. Body_Overflowed flag -> 413
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{}"),
         Body_Overflowed   => True,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_413_Payload_Too_Large, "Body_Overflowed 413");

      --  10. Oversized Content-Length header -> 413
      Append_Header (Fields, "content-length", "9999");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""a"",""quantity"":1}"),
         Body_Overflowed   => False,
         Max_Body_Bytes    => 100,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_413_Payload_Too_Large,
             "Content-Length > limit 413");

      --  11. Missing & text/plain Content-Type -> 415
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""a"",""quantity"":1}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_415_Unsupported_Media_Type,
             "Missing Content-Type 415");

      Append_Header (Fields, "content-type", "text/plain");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""a"",""quantity"":1}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_415_Unsupported_Media_Type,
             "text/plain Content-Type 415");

      --  12. Direct Build_JSON_Error_Response check (body and HEAD)
      Build_JSON_Error_Response
        (Status_400_Bad_Request,
         JSON_Binder.Types.Make_Error
           (JSON_Binder.Types.Error_Malformed_JSON, Offset => 3),
         Head_Only => False,
         Headers   => R_Hdrs,
         Body_Buf  => R_Body,
         Body_Len  => R_Len);
      Check (R_Hdrs.Count = 4 and then R_Len > 0,
             "Build_JSON_Error_Response body");

      Build_JSON_Error_Response
        (Status_400_Bad_Request,
         JSON_Binder.Types.Make_Error
           (JSON_Binder.Types.Error_Malformed_JSON, Offset => 3),
         Head_Only => True,
         Headers   => R_Hdrs,
         Body_Buf  => R_Body,
         Body_Len  => R_Len);
      Check (R_Hdrs.Count = 4 and then R_Len = 0,
             "Build_JSON_Error_Response HEAD empty body");

      --  13. Bad Content-Length -> 400
      Fields := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Fields, ":method", "POST");
      Append_Header (Fields, ":path", "/api/items");
      Append_Header (Fields, "content-type", "application/json");
      Append_Header (Fields, "content-length", "nope");
      Create_Item_Endpoint.Invoke
        (Request_Fields    => Fields,
         Request_Body      => To_Octets ("{""name"":""a"",""quantity"":1}"),
         Body_Overflowed   => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Bind_Result       => B_St);
      Check (Code = Status_400_Bad_Request, "Bad Content-Length 400");

      --  14. Typed GET response encoder
      Name_Strings.From_String ("gizmo", Item.Name, S_St);
      Check (JSON_Binder.Types.Is_OK (S_St), "Build gizmo string");
      Item.Accepted := True;
      Item.Item_Id  := 42;
      Encode_Item_GET_Response
        (Value             => Item,
         Status_Code       => Status_200_OK,
         Head_Only         => False,
         Response_Headers  => R_Hdrs,
         Response_Body     => R_Body,
         Response_Body_Len => R_Len,
         HTTP_Status       => Code,
         Encode_Status     => B_St);
      Check (Code = Status_200_OK
               and then JSON_Binder.Types.Is_OK (B_St)
               and then HTTP2.Fields.Octets_Equal_String
                 (R_Body (1 .. R_Len),
                  "{""accepted"":true,""item_id"":42,""name"":""gizmo""}"),
             "Encode_Item_GET_Response 200");

      --  15. Map_Bind_Error_To_HTTP direct check
      Check (Map_Bind_Error_To_HTTP (JSON_Binder.Types.Error_Buffer_Exhausted)
               = Status_413_Payload_Too_Large,
             "Error_Buffer_Exhausted -> 413");
      Check (Map_Bind_Error_To_HTTP (JSON_Binder.Types.Error_Invalid_State)
               = Status_500_Internal_Server_Error,
             "Error_Invalid_State -> 500");

      Ada.Text_IO.Put_Line ("PASS: Test_JSON_Glue");
   end Test_JSON_Glue;

   procedure Test_Session_E2E is
      use HTTP2.Connection;
      use HTTP2_Router.Session;
      use Spark_Router_Verify;

      Cli     : Connection;
      Server  : Routed_Session;
      Table   : Route_Table := Empty_Route_Table;
      Ready   : Readiness_State := Default_Readiness;
      Out_Buf : HTTP2.Types.Octet_Array (1 .. Max_Outbound_Buffer_Size);
      Out_Len : Natural;
      Cons    : Natural;
      OK      : Boolean;
      Stat    : HTTP2.Types.Protocol_Status;

      Last_Hdrs     : HTTP2.HPACK.Field_List;
      Last_Body     : HTTP2.Types.Octet_Array (1 .. 16_384) := [others => 0];
      Last_Body_Len : Natural := 0;
      Last_End      : Boolean := False;

      procedure To_Octets
        (S : String; Dst : out HTTP2.Types.Octet_Array);
      procedure Pump_Client_To_Server;
      procedure Pump_Server_To_Client;
      procedure Reset_Captured;
      function Header_Value
        (Hdrs : HTTP2.HPACK.Field_List; Name : String) return String;
      procedure Send_Request
        (SID    : HTTP2.Types.Non_Zero_Stream_ID;
         Method : String;
         Path   : String;
         CT     : String := "";
         Body_S : String := "");
      procedure Serve_Pending_App;

      procedure To_Octets
        (S : String; Dst : out HTTP2.Types.Octet_Array)
      is
      begin
         Copy_String_To_HTTP2 (S, Dst);
      end To_Octets;

      procedure Reset_Captured is
      begin
         Last_Hdrs     := HTTP2.HPACK.Empty_Field_List;
         Last_Body     := [others => 0];
         Last_Body_Len := 0;
         Last_End      := False;
      end Reset_Captured;

      function Header_Value
        (Hdrs : HTTP2.HPACK.Field_List; Name : String) return String
      is
      begin
         for I in 1 .. Hdrs.Count loop
            declare
               Hdr_Name : constant HTTP2.Types.Octet_Array :=
                 HTTP2.HPACK.Field_Name (Hdrs, I);
               Val      : constant HTTP2.Types.Octet_Array :=
                 HTTP2.HPACK.Field_Value (Hdrs, I);
            begin
               if HTTP2.Fields.Octets_Equal_String (Hdr_Name, Name)
               then
                  declare
                     Res : String (1 .. Val'Length);
                  begin
                     for K in 0 .. Val'Length - 1 loop
                        Res (1 + K) := Character'Val (Val (Val'First + K));
                     end loop;
                     return Res;
                  end;
               end if;
            end;
         end loop;
         return "";
      end Header_Value;

      procedure Pump_Client_To_Server is
      begin
         Drain_Outbound (Cli, Out_Buf, Out_Len);
         if Out_Len > 0 then
            Feed_Bytes (Server, Table, Ready, Out_Buf (1 .. Out_Len), Cons);
            Check (Cons = Out_Len, "Server consumed all client bytes");
         end if;
      end Pump_Client_To_Server;

      procedure Pump_Server_To_Client is
         Pos     : Natural := 0;
         Hdr     : HTTP2.Frames.Frame_Header;
         Pay_Len : Natural;
         Evt     : Inbound_Event;
      begin
         Flush_Pending_Responses (Server);
         Take_Outbound (Server, Out_Buf, Out_Len);
         while Out_Len - Pos >= HTTP2.Types.Frame_Header_Size loop
            Hdr := HTTP2.Frames.Decode_Header
              (Out_Buf (Pos + 1 .. Pos + HTTP2.Types.Frame_Header_Size));
            Pay_Len := Natural (Hdr.Length);
            exit when Out_Len - Pos
              < HTTP2.Types.Frame_Header_Size + Pay_Len;
            declare
               P_Start : constant Natural :=
                 Pos + HTTP2.Types.Frame_Header_Size + 1;
               P_End   : constant Natural := P_Start + Pay_Len - 1;
            begin
               Process_Frame (Cli, Hdr, Out_Buf (P_Start .. P_End), Evt);
               if Evt.Kind = Event_Headers_Received then
                  Last_Hdrs := Evt.Fields;
                  if Evt.End_Stream then
                     Last_End := True;
                  end if;
               elsif Evt.Kind = Event_Data_Received then
                  declare
                     D_Start : constant Natural :=
                       P_Start + Natural (Evt.Data_Offset);
                     D_Len   : constant Natural := Natural (Evt.Data_Length);
                  begin
                     for K in 0 .. D_Len - 1 loop
                        Last_Body (Last_Body_Len + 1 + K) :=
                          Out_Buf (D_Start + K);
                     end loop;
                     Last_Body_Len := Last_Body_Len + D_Len;
                  end;
                  if Evt.End_Stream then
                     Last_End := True;
                  end if;
               end if;
            end;
            Pos := Pos + HTTP2.Types.Frame_Header_Size + Pay_Len;
         end loop;
         Check (Pos = Out_Len, "Client consumed complete server frames");
      end Pump_Server_To_Client;

      procedure Send_Request
        (SID    : HTTP2.Types.Non_Zero_Stream_ID;
         Method : String;
         Path   : String;
         CT     : String := "";
         Body_S : String := "")
      is
         Hdrs : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      begin
         Reset_Captured;
         Append_Header (Hdrs, ":method", Method);
         Append_Header (Hdrs, ":scheme", "http");
         Append_Header (Hdrs, ":authority", "localhost");
         Append_Header (Hdrs, ":path", Path);
         if CT'Length > 0 then
            Append_Header (Hdrs, "content-type", CT);
         end if;

         Queue_Request_Headers
           (Cli, SID, Hdrs,
            End_Stream => (Body_S'Length = 0),
            Use_Huffman => True, Status => Stat);
         Check (HTTP2.Types.Is_OK (Stat), "Client queued request headers");

         if Body_S'Length > 0 then
            declare
               B : HTTP2.Types.Octet_Array (1 .. Body_S'Length);
            begin
               To_Octets (Body_S, B);
               Queue_Data (Cli, SID, B, End_Stream => True, Status => Stat);
               Check (HTTP2.Types.Is_OK (Stat), "Client queued request body");
            end;
         end if;

         Pump_Client_To_Server;
      end Send_Request;

      procedure Serve_Pending_App is
         Found     : Boolean;
         SID       : HTTP2.Types.Non_Zero_Stream_ID;
         M         : Match_Result;
         Head      : Request_Head;
         Req_Body  : HTTP2.Types.Octet_Array (1 .. Max_Request_Body_Size);
         Req_Len   : Request_Body_Len_Type;
         Over      : Boolean;
         R_Hdrs    : HTTP2.HPACK.Field_List;
         R_Body    : HTTP2.Types.Octet_Array (1 .. Max_Response_Body_Size);
         R_Len     : Natural;
         Code      : HTTP_Status_Code;
         B_St      : JSON_Binder.Types.Bind_Status;
         Send_OK   : Boolean;
      begin
         Take_Pending_Request
           (Server, Found, SID, M, Head, Req_Body, Req_Len, Over);
         Check (Found, "Expected pending app request");

         if M.Target = Target_Handler and then M.Handler = 1 then
            Create_Item_Endpoint.Invoke_Head
              (Head              => Head,
               Request_Body      => Req_Body (1 .. Req_Len),
               Body_Overflowed   => Over,
               Max_Body_Bytes    => M.Max_Body_Bytes,
               Response_Headers  => R_Hdrs,
               Response_Body     => R_Body,
               Response_Body_Len => R_Len,
               HTTP_Status       => Code,
               Bind_Result       => B_St);
            Submit_Buffered_Response
              (Server, SID, R_Hdrs, R_Body, R_Len, Send_OK);
            Check (Send_OK, "Submit buffered JSON response");
         else
            Check (False, "Unexpected route target");
         end if;
      end Serve_Pending_App;
   begin
      Add_Route (Table, Liveness_Route, OK);
      Check (OK, "Add liveness route");
      Add_Route (Table, Readiness_Route, OK);
      Check (OK, "Add readiness route");
      Add_Route
        (Table,
         Make_Route
           ("/api/items", Single_Method (Method_POST),
            Target_Handler, Handler => 1, Max_Body_Bytes => 64),
         OK);
      Check (OK, "Add /api/items route");

      Initialize (Cli, HTTP2.Types.Client);
      Initialize_Session (Server);
      Pump_Client_To_Server;
      Pump_Server_To_Client;
      Pump_Client_To_Server;

      --  1. GET /healthz -> 200 alive
      Send_Request (1, "GET", "/healthz");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "200" and then Last_End
               and then HTTP2.Fields.Octets_Equal_String
                 (Last_Body (1 .. Last_Body_Len), "{""status"":""alive""}"),
             "E2E GET /healthz 200");

      --  2. GET /readyz -> 200 ready, then 503 not ready
      Send_Request (3, "GET", "/readyz");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "200" and then Last_End,
             "E2E GET /readyz 200");

      Ready.Pool_Ready := False;
      Send_Request (5, "GET", "/readyz");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "503" and then Last_End,
             "E2E GET /readyz 503");
      Ready.Pool_Ready := True;

      --  3. GET /missing -> 404
      Send_Request (7, "GET", "/missing");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "404" and then Last_End,
             "E2E GET /missing 404");

      --  4. DELETE /healthz -> 405 + allow: GET, HEAD
      Send_Request (9, "DELETE", "/healthz");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "405"
               and then Header_Value (Last_Hdrs, "allow") = "GET, HEAD"
               and then Last_End,
             "E2E DELETE /healthz 405");

      --  5. POST /api/items valid JSON -> 201
      Send_Request
        (11, "POST", "/api/items", "application/json",
         "{""name"":""bolt"",""quantity"":3}");
      Serve_Pending_App;
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "201"
               and then Header_Value (Last_Hdrs, "content-type")
                        = "application/json"
               and then Last_End
               and then HTTP2.Fields.Octets_Equal_String
                 (Last_Body (1 .. Last_Body_Len),
                  "{""accepted"":true,""item_id"":3,""name"":""bolt""}"),
             "E2E POST /api/items 201");

      --  6. POST /api/items out-of-range -> 400
      Send_Request
        (13, "POST", "/api/items", "application/json",
         "{""name"":""bolt"",""quantity"":99999}");
      Serve_Pending_App;
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "400" and then Last_End,
             "E2E POST /api/items 400 range");

      --  7. POST /api/items oversized body (> 64 bytes) -> 413
      declare
         Big : constant String (1 .. 80) := [others => 'x'];
      begin
         Send_Request
           (15, "POST", "/api/items", "application/json",
            "{""name"":""" & Big & """,""quantity"":1}");
         Serve_Pending_App;
         Pump_Server_To_Client;
         Check (Header_Value (Last_Hdrs, ":status") = "413" and then Last_End,
                "E2E POST /api/items 413 overflow");
      end;

      --  8. POST /api/items wrong Content-Type -> 415
      Send_Request
        (17, "POST", "/api/items", "text/plain",
         "{""name"":""bolt"",""quantity"":1}");
      Serve_Pending_App;
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "415" and then Last_End,
             "E2E POST /api/items 415");

      --  9. Removed static paths return clean 404 Not Found
      Send_Request (19, "GET", "/static/js/app.js");
      Pump_Server_To_Client;
      Check (Header_Value (Last_Hdrs, ":status") = "404" and then Last_End,
             "E2E GET /static/js/app.js 404");

      Ada.Text_IO.Put_Line ("PASS: Test_Session_E2E");
   end Test_Session_E2E;

   procedure Test_Auth_Policy_And_Dispatch is
      use App_Auth.Types;
      use App_Auth.Principal;
      use Spark_Router_Verify;

      Table    : Route_Table := Empty_Route_Table;
      OK       : Boolean;
      M        : Match_Result;
      Decision : Auth_Decision;
      Now      : constant Router_Timestamp := 1_700_000_500;
      Sess     : Router_Session_Record;
      P_Anon   : constant Authenticated_Principal := Unauthenticated_Principal;
      P_View   : Authenticated_Principal;
      P_Write  : Authenticated_Principal;
      P_Admin  : Authenticated_Principal;
      A_Status : Auth_Status;
      Both_Req : Grant_Set := Empty_Grant_Set;
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array (1 .. 64);
      Body_Len : Natural;
      Code     : HTTP_Status_Code;
      Executed : Boolean;
   begin
      --  Authenticate test principals via Lookup_Grants(Subject).
      Sess := (Subject    => Make_Subject ("viewer"),
               Expires_At => 1_700_001_000,
               Revoked    => False);
      Router_Session_Auth.Authenticate_Session (Sess, Now, P_View, A_Status);
      Check (App_Auth.Types.Is_OK (A_Status)
               and then Is_Authenticated (P_View),
             "Viewer authenticates");

      Sess.Subject := Make_Subject ("writer");
      Router_Session_Auth.Authenticate_Session (Sess, Now, P_Write, A_Status);
      Check (App_Auth.Types.Is_OK (A_Status)
               and then Is_Authenticated (P_Write),
             "Writer authenticates");

      Sess.Subject := Make_Subject ("admin");
      Router_Session_Auth.Authenticate_Session (Sess, Now, P_Admin, A_Status);
      Check (App_Auth.Types.Is_OK (A_Status)
               and then Is_Authenticated (P_Admin),
             "Admin authenticates");

      Add_Grant (Both_Req, Grant_Items_Write, A_Status);
      Check (App_Auth.Types.Is_OK (A_Status), "Both_Req add write");
      Add_Grant (Both_Req, Grant_Items_Admin, A_Status);
      Check (App_Auth.Types.Is_OK (A_Status), "Both_Req add admin");

      --  1. Route with omitted Auth_Policy defaults to fail-closed deny.
      Add_Route
        (Table,
         Make_Route ("/default-deny", Single_Method (Method_GET),
                     Handler => 1),
         OK);
      Check (OK, "Add default-deny route");

      --  2. Explicit public route (/healthz and custom /public).
      Add_Route (Table, Liveness_Route, OK);
      Check (OK, "Add liveness route");

      --  3. Authenticated-only route.
      Add_Route
        (Table,
         Make_Route ("/me", Single_Method (Method_GET), Handler => 2,
                     Auth_Policy => Authenticated_Route_Policy),
         OK);
      Check (OK, "Add /me route");

      --  4. Single required grant route.
      Add_Route
        (Table,
         Make_Route ("/items", Single_Method (Method_POST), Handler => 3,
                     Auth_Policy => Require_Grant_Policy (Grant_Items_Write)),
         OK);
      Check (OK, "Add /items route");

      --  5. All-grants and Any-grant routes.
      Add_Route
        (Table,
         Make_Route ("/admin/all", Single_Method (Method_DELETE), Handler => 4,
                     Auth_Policy => Require_All_Grants_Policy (Both_Req)),
         OK);
      Check (OK, "Add /admin/all route");

      Add_Route
        (Table,
         Make_Route ("/admin/any", Single_Method (Method_GET), Handler => 5,
                     Auth_Policy => Require_Any_Grant_Policy (Both_Req)),
         OK);
      Check (OK, "Add /admin/any route");

      --  Verify fail-closed default deny: 401 anon, 403 even for admin!
      Match_Route (Table, Method_GET, Make_Path ("/default-deny"), False, M);
      Check (M.Outcome = Match_OK
               and then M.Auth_Policy = Default_Deny_Policy,
             "Matched /default-deny carries Default_Deny_Policy");
      Authorize_Match (M, P_Anon, Decision);
      Check (Decision.Kind = Decision_Unauthorized
               and then Decision.HTTP_Status = Status_401_Unauthorized,
             "Default-deny rejects anon with 401");
      Authorize_Match (M, P_Admin, Decision);
      Check (Decision.Kind = Decision_Forbidden
               and then Decision.HTTP_Status = Status_403_Forbidden
               and then Decision.Status = Auth_Policy_Invalid,
             "Default-deny rejects even admin with 403");

      --  Verify explicit public route allows unauthenticated caller.
      Match_Route (Table, Method_GET, Make_Path ("/healthz"), False, M);
      Check (M.Outcome = Match_OK
               and then Is_Explicitly_Public (M.Auth_Policy),
             "/healthz is explicitly public");
      Authorize_Match (M, P_Anon, Decision);
      Check (Decision.Kind = Decision_Allow
               and then Decision.HTTP_Status = Status_200_OK,
             "Explicit public route allows anon");

      --  Verify authenticated-only route: 401 anon, 200 viewer.
      Match_Route (Table, Method_GET, Make_Path ("/me"), False, M);
      Authorize_Match (M, P_Anon, Decision);
      Check (Decision.HTTP_Status = Status_401_Unauthorized, "/me anon 401");
      Authorize_Match (M, P_View, Decision);
      Check (Decision.Kind = Decision_Allow, "/me viewer 200");

      --  Verify grant-protected route + method-level Pre/witness pipeline.
      Match_Route (Table, Method_POST, Make_Path ("/items"), False, M);
      Dispatch_Protected_Write
        (M, Method_POST, P_Anon, Hdrs, Body_Buf, Body_Len, Code, Executed);
      Check (Code = Status_401_Unauthorized
               and then not Executed
               and then Hdrs.Count = 5
               and then Body_Len > 0,
             "POST /items anon -> 401 with www-authenticate");

      Dispatch_Protected_Write
        (M, Method_HEAD, P_Anon, Hdrs, Body_Buf, Body_Len, Code, Executed);
      Check (Code = Status_401_Unauthorized
               and then not Executed
               and then Hdrs.Count = 5
               and then Body_Len = 0,
             "HEAD /items anon -> 401 with empty body");

      Dispatch_Protected_Write
        (M, Method_POST, P_View, Hdrs, Body_Buf, Body_Len, Code, Executed);
      Check (Code = Status_403_Forbidden
               and then not Executed
               and then Hdrs.Count = 4
               and then Body_Len > 0,
             "POST /items viewer -> 403 Forbidden");

      Dispatch_Protected_Write
        (M, Method_POST, P_Write, Hdrs, Body_Buf, Body_Len, Code, Executed);
      Check (Code = Status_200_OK and then Executed,
             "POST /items writer -> 200 and witness-checked method executed");

      --  Verify All-grants vs Any-grant semantics.
      Match_Route (Table, Method_DELETE, Make_Path ("/admin/all"), False, M);
      Authorize_Match (M, P_Write, Decision);
      Check (Decision.HTTP_Status = Status_403_Forbidden,
             "/admin/all denies writer missing admin grant");
      Authorize_Match (M, P_Admin, Decision);
      Check (Decision.Kind = Decision_Allow, "/admin/all allows admin");

      Match_Route (Table, Method_GET, Make_Path ("/admin/any"), False, M);
      Authorize_Match (M, P_View, Decision);
      Check (Decision.HTTP_Status = Status_403_Forbidden,
             "/admin/any denies viewer");
      Authorize_Match (M, P_Write, Decision);
      Check (Decision.Kind = Decision_Allow,
             "/admin/any allows writer with write grant");

      Ada.Text_IO.Put_Line ("PASS: Test_Auth_Policy_And_Dispatch");
   end Test_Auth_Policy_And_Dispatch;

   procedure Test_Three_Phase_Pipeline is
      use App_Auth.Types;
      use App_Auth.Principal;
      use Spark_Router_Verify;

      Table     : Route_Table := Empty_Route_Table;
      B_Chain   : Before_Auth_Chain := Empty_Before_Auth_Chain;
      A_Chain   : After_Auth_Chain  := Empty_After_Auth_Chain;
      OK        : Boolean;
      M         : Match_Result;
      Ctx       : Pipeline_Test_Context;
      Principal : Authenticated_Principal;
      Trace     : Execution_Trace;
      Now       : constant Router_Timestamp := 1_700_000_500;
   begin
      Add_Before_Auth_Step (B_Chain, Step_Before_Edge_Check, OK);
      Check (OK, "Add before_auth step 1");
      Add_Before_Auth_Step (B_Chain, Step_Before_Header_Gate, OK);
      Check (OK, "Add before_auth step 2");

      Add_After_Auth_Step (A_Chain, Step_After_Tenant_Check, OK);
      Check (OK, "Add after_auth step 1");
      Add_After_Auth_Step (A_Chain, Step_After_Audit_Tag, OK);
      Check (OK, "Add after_auth step 2");

      --  Route 1: explicit public, empty before_auth and empty after_auth
      Add_Route
        (Table,
         Make_Route
           ("/public-ping", Single_Method (Method_GET), Handler => 1,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "Add /public-ping");

      --  Route 2: full three-phase protected route
      Add_Route
        (Table,
         Make_Route
           ("/items/write", Single_Method (Method_POST), Handler => 2,
            Auth_Policy => Require_Grant_Policy (Grant_Items_Write),
            Before_Auth => B_Chain,
            After_Auth  => A_Chain),
         OK);
      Check (OK, "Add /items/write");

      --  Route 3: default-deny route with populated before/after chains
      Add_Route
        (Table,
         Make_Route
           ("/unconfigured", Single_Method (Method_GET), Handler => 3,
            Before_Auth => B_Chain,
            After_Auth  => A_Chain),
         OK);
      Check (OK, "Add /unconfigured");

      --  1. Empty before_auth/after_auth on explicit public route
      Match_Route (Table, Method_GET, Make_Path ("/public-ping"), False, M);
      Check (M.Outcome = Match_OK, "Match /public-ping");
      Ctx := (Session => (Subject => Empty_Subject, Expires_At => 0,
                          Revoked => False),
              Now     => Now, others => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (Trace.Completed
               and then Trace.Stopped_Phase = Phase_Handler
               and then Trace.Before_Steps_Ran = 0
               and then not Trace.Auth_Lookup_Ran
               and then Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 0
               and then Trace.Handler_Ran
               and then Trace.Final_Status = Status_200_OK
               and then Ctx.Log_Count = 1
               and then Ctx.Log (1) = (Kind => Evt_Handler, ID => 1),
             "Public route empty before/after executes handler directly");

      --  2. Full three-phase ordering on authorized writer
      Match_Route (Table, Method_POST, Make_Path ("/items/write"), False, M);
      Check (M.Outcome = Match_OK, "Match /items/write");
      Ctx := (Session => (Subject    => Make_Subject ("writer"),
                          Expires_At => 1_700_001_000,
                          Revoked    => False),
              Now     => Now, others => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (Trace.Completed
               and then Trace.Stopped_Phase = Phase_Handler
               and then Trace.Before_Steps_Ran = 2
               and then Trace.Auth_Lookup_Ran
               and then Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 2
               and then Trace.Handler_Ran
               and then Is_Authenticated (Principal)
               and then Trace.Final_Status = Status_200_OK
               and then Ctx.Log_Count = 6
               and then Ctx.Log (1) =
                 (Kind => Evt_Before_Step,
                  ID   => Natural (Step_Before_Edge_Check))
               and then Ctx.Log (2) =
                 (Kind => Evt_Before_Step,
                  ID   => Natural (Step_Before_Header_Gate))
               and then Ctx.Log (3) = (Kind => Evt_Auth_Lookup, ID => 0)
               and then Ctx.Log (4) =
                 (Kind => Evt_After_Step,
                  ID   => Natural (Step_After_Tenant_Check))
               and then Ctx.Log (5) =
                 (Kind => Evt_After_Step,
                  ID   => Natural (Step_After_Audit_Tag))
               and then Ctx.Log (6) = (Kind => Evt_Handler, ID => 2),
             "Full three-phase ordering before -> during -> after -> handler");

      --  3. Short-circuit in before_auth skips auth lookup, after, handler
      Ctx := (Session            => (Subject    => Make_Subject ("writer"),
                                     Expires_At => 1_700_001_000,
                                     Revoked    => False),
              Now                => Now,
              Reject_Before_Step => Natural (Step_Before_Edge_Check),
              Before_Reject_Code => Status_400_Bad_Request,
              others             => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (not Trace.Completed
               and then Trace.Stopped_Phase = Phase_Before_Auth
               and then Trace.Before_Steps_Ran = 1
               and then not Trace.Auth_Lookup_Ran
               and then not Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran
               and then Trace.Final_Status = Status_400_Bad_Request
               and then Ctx.Log_Count = 1,
             "before_auth rejection short-circuits before identity lookup");

      --  4. Fail-closed during_auth: 401 unauthenticated
      Ctx := (Session => (Subject    => Empty_Subject,
                          Expires_At => 0,
                          Revoked    => False),
              Now     => Now, others => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (not Trace.Completed
               and then Trace.Stopped_Phase = Phase_During_Auth
               and then Trace.Before_Steps_Ran = 2
               and then Trace.Auth_Lookup_Ran
               and then Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran
               and then Trace.Final_Status = Status_401_Unauthorized
               and then Ctx.Log_Count = 3,
             "during_auth 401 short-circuits before after_auth");

      --  5. Fail-closed during_auth: 403 viewer missing write grant
      Ctx := (Session => (Subject    => Make_Subject ("viewer"),
                          Expires_At => 1_700_001_000,
                          Revoked    => False),
              Now     => Now, others => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (not Trace.Completed
               and then Trace.Stopped_Phase = Phase_During_Auth
               and then Trace.Before_Steps_Ran = 2
               and then Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran
               and then Trace.Final_Status = Status_403_Forbidden,
             "during_auth 403 short-circuits before after_auth");

      --  6. Short-circuit in after_auth skips remaining after steps & handler
      Ctx := (Session           => (Subject    => Make_Subject ("writer"),
                                    Expires_At => 1_700_001_000,
                                    Revoked    => False),
              Now               => Now,
              Reject_After_Step => Natural (Step_After_Tenant_Check),
              After_Reject_Code => Status_403_Forbidden,
              others            => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (not Trace.Completed
               and then Trace.Stopped_Phase = Phase_After_Auth
               and then Trace.Before_Steps_Ran = 2
               and then Trace.During_Auth_Ran
               and then Trace.After_Steps_Ran = 1
               and then not Trace.Handler_Ran
               and then Trace.Final_Status = Status_403_Forbidden
               and then Ctx.Log_Count = 4,
             "after_auth rejection short-circuits before handler");

      --  7. Default-deny route rejects even admin in during_auth
      Match_Route (Table, Method_GET, Make_Path ("/unconfigured"), False, M);
      Check (M.Outcome = Match_OK, "Match /unconfigured");
      Ctx := (Session => (Subject    => Make_Subject ("admin"),
                          Expires_At => 1_700_001_000,
                          Revoked    => False),
              Now     => Now, others => <>);
      Execute_Matched_Pipeline (M, Ctx, Principal, Trace);
      Check (not Trace.Completed
               and then Trace.Stopped_Phase = Phase_During_Auth
               and then Trace.Final_Status = Status_403_Forbidden
               and then Trace.After_Steps_Ran = 0
               and then not Trace.Handler_Ran,
             "Default-deny during_auth rejects admin fail-closed");

      Ada.Text_IO.Put_Line ("PASS: Test_Three_Phase_Pipeline");
   end Test_Three_Phase_Pipeline;

   procedure Test_Path_And_Query_Params is
      use type Interfaces.Integer_64;
      Table  : Route_Table := Empty_Route_Table;
      OK     : Boolean;
      Res    : Match_Result;
      Val    : Bounded_Param_Value;
      Found  : Boolean;
      Valid  : Boolean;
      Num    : Interfaces.Integer_64;
      Flag   : Boolean;
      Q      : Query_Params;
      Trunc  : Boolean;
      Hdrs   : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Head   : Request_Head;
   begin
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/api/items/:id",
            Methods     => Single_Method (Method_GET),
            Target      => Target_Handler,
            Handler     => 10,
            Match_Kind  => Match_Template,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "Add template route /api/items/:id");
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/api/orgs/:org/items/:item_id",
            Methods     => Single_Method (Method_DELETE),
            Target      => Target_Handler,
            Handler     => 11,
            Match_Kind  => Match_Template,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "Add multi-param template route");

      Match_Route (Table, Method_GET, Make_Path ("/api/items/42"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 10
               and then Res.Params.Count = 1,
             "Template matches /api/items/42");
      Parse_Path_Param_Int64 (Res.Params, "id", Num, Found, Valid);
      Check (Found and then Valid and then Num = 42,
             "Extracted :id = 42");

      --  405 on template route with wrong method
      Match_Route
        (Table, Method_DELETE, Make_Path ("/api/items/42"), False, Res);
      Check (Res.Outcome = Match_Method_Not_Allowed
               and then Res.Allowed_Methods (Method_GET),
             "Template route returns 405 for wrong method");

      --  Empty segment or extra segment rejected
      Match_Route (Table, Method_GET, Make_Path ("/api/items/"), False, Res);
      Check (Res.Outcome = Match_Not_Found,
             "Template rejects empty param segment");
      Match_Route
        (Table, Method_GET, Make_Path ("/api/items/42/extra"), False, Res);
      Check (Res.Outcome = Match_Not_Found,
             "Template rejects extra trailing segment");

      --  Multi-param route
      Match_Route
        (Table, Method_DELETE,
         Make_Path ("/api/orgs/acme/items/99"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Handler = 11
               and then Res.Params.Count = 2,
             "Multi-param template matches");
      Find_Path_Param (Res.Params, "org", Val, Found);
      Check (Found and then Param_Value_To_String (Val) = "acme",
             "Extracted :org = acme");
      Parse_Path_Param_Int64 (Res.Params, "item_id", Num, Found, Valid);
      Check (Found and then Valid and then Num = 99,
             "Extracted :item_id = 99");

      --  Query parameter parsing on Request_Head.Query
      Append_Header (Hdrs, ":method", "GET");
      Append_Header
        (Hdrs, ":path",
         "/api/items?limit=25&active=true&q=hello%20world%21&empty=&flag");
      Extract_Request_Head (Hdrs, Head);
      Parse_Request_Query (Head, Q, Trunc);
      Check (not Trunc and then Q.Count = 5, "Parsed 5 query parameters");
      Find_Query_Int64 (Q, "limit", Num, Found, Valid);
      Check (Found and then Valid and then Num = 25, "limit=25");
      Find_Query_Boolean (Q, "active", Flag, Found, Valid);
      Check (Found and then Valid and then Flag, "active=true");
      Find_Query_Param (Q, "q", Val, Found);
      Check (Found and then Param_Value_To_String (Val) = "hello world!",
             "Percent-decoded q=hello world!");
      Find_Query_Param (Q, "empty", Val, Found);
      Check (Found and then Val.Length = 0, "empty=");
      Find_Query_Param (Q, "flag", Val, Found);
      Check (Found and then Val.Length = 0, "bare flag");

      Ada.Text_IO.Put_Line ("PASS: Test_Path_And_Query_Params");
   end Test_Path_And_Query_Params;

begin
   Test_Types_And_Head;
   Test_Dispatch;
   Test_Health;
   Test_JSON_Glue;
   Test_Auth_Policy_And_Dispatch;
   Test_Three_Phase_Pipeline;
   Test_Path_And_Query_Params;
   Test_Session_E2E;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_HTTP2_Router;
