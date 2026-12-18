--  Test suite for HTTP2_Router.

with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Fields;
with JSON_Binder.Types;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;       use HTTP2_Router.Health;
with HTTP2_Router.Static_Files; use HTTP2_Router.Static_Files;
with HTTP2_Router.JSON_Glue;
with Spark_Router_Verify;

procedure Test_HTTP2_Router is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Test_Types_And_Head;
   procedure Test_Dispatch;
   procedure Test_Health;
   procedure Test_Static_Files;
   procedure Test_JSON_Glue;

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
           ("/static", GET_And_HEAD, Target_Static_Prefix,
            Match_Kind => Match_Prefix),
         OK);
      Check (OK, "Add /static prefix");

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
               (Headers.Items (1).Value (1 .. Headers.Items (1).Value_Len),
                "405"),
             "405 :status header");
      Check (HTTP2.Fields.Octets_Equal_String
               (Headers.Items (2).Name (1 .. Headers.Items (2).Name_Len),
                "allow")
               and then HTTP2.Fields.Octets_Equal_String
                 (Headers.Items (2).Value (1 .. Headers.Items (2).Value_Len),
                  "GET, POST"),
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
        (Table, Method_GET, Make_Path ("/static/app.js"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Target = Target_Static_Prefix,
             "Prefix matches /static/app.js");

      Match_Route
        (Table, Method_GET, Make_Path ("/static"), False, Res);
      Check (Res.Outcome = Match_OK and then Res.Target = Target_Static_Prefix,
             "Prefix matches /static");

      Match_Route
        (Table, Method_GET, Make_Path ("/static_evil/app.js"), False, Res);
      Check (Res.Outcome = Match_Not_Found,
             "Prefix rejects /static_evil/app.js");

      --  414 URI too long
      Match_Route (Table, Method_GET, Empty_Path, True, Res);
      Check (Res.Outcome = Match_URI_Too_Long
               and then Res.HTTP_Status = Status_414_URI_Too_Long,
             "414 URI too long");

      Build_Dispatch_Error_Response (Res, Method_GET, Headers, Body_B, Body_L);
      Check (Headers.Count = 4
               and then HTTP2.Fields.Octets_Equal_String
                 (Headers.Items (1).Value (1 .. Headers.Items (1).Value_Len),
                  "414"),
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

   procedure Test_Static_Files is
      Cfg     : Static_Mount_Config := Default_Web_Assets_Config;
      Rel     : Bounded_Path;
      St      : Path_Validation_Status;
      Meta    : Static_File_Metadata;
      Desc    : Stream_Descriptor;
      Headers : HTTP2.HPACK.Field_List;
      Code    : HTTP_Status_Code;
      D_St    : Descriptor_Status;
      Plan    : Chunk_Plan;
   begin
      Cfg.Chunk_Size := 4_096;

      --  Valid nested asset and default index
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/js/app.js"), False, Rel, St);
      Check (St = Path_Valid
               and then Paths_Equal (Rel, Make_Path ("js/app.js")),
             "Valid /static/js/app.js");

      Resolve_Static_Path (Cfg, Make_Path ("/static"), False, Rel, St);
      Check (St = Path_Valid
               and then Paths_Equal (Rel, Make_Path ("index.html")),
             "Valid default index /static");

      Resolve_Static_Path (Cfg, Make_Path ("/static/"), False, Rel, St);
      Check (St = Path_Valid
               and then Paths_Equal (Rel, Make_Path ("index.html")),
             "Valid default index /static/");

      --  Case-insensitive extension allowlist
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/LOGO.PNG"), False, Rel, St);
      Check (St = Path_Valid, "Case-insensitive .PNG allowed");

      --  Outside prefix
      Resolve_Static_Path (Cfg, Make_Path ("/other/app.js"), False, Rel, St);
      Check (St = Path_Outside_Prefix, "Outside prefix rejected");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static_evil/app.js"), False, Rel, St);
      Check (St = Path_Outside_Prefix,
             "Prefix boundary /static_evil rejected");

      --  Traversal attacks
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/../secret.txt"), False, Rel, St);
      Check (St = Path_Traversal_Rejected
               and then Map_Path_Error_To_HTTP (St) = Status_403_Forbidden,
             "Reject .. traversal");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/js/../../etc/passwd"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject nested .. traversal");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/./app.js"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject . segment");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/a//app.js"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject double slash");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/a\b.js"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject raw backslash");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/%2e%2e/secret.txt"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject %2e%2e traversal");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/%2E%2E%2fsecret.txt"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject %2E%2E%2f traversal");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/a%5cb.js"), False, Rel, St);
      Check (St = Path_Traversal_Rejected, "Reject %5c encoded backslash");

      --  Double-encoding & malformed encoding & null bytes
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/%252e%252e/secret.txt"), False, Rel, St);
      Check (St = Path_Invalid_Encoding
               and then Map_Path_Error_To_HTTP (St) = Status_400_Bad_Request,
             "Reject %25 double encoding");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/bad%2.js"), False, Rel, St);
      Check (St = Path_Invalid_Encoding, "Reject truncated percent encoding");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/app.js%00.png"), False, Rel, St);
      Check (St = Path_Null_Byte_Rejected, "Reject %00 null byte");

      declare
         Raw_Nul : Bounded_Path := Make_Path ("/static/appX.js");
      begin
         Raw_Nul.Data (12) := 0;
         Resolve_Static_Path (Cfg, Raw_Nul, False, Rel, St);
         Check (St = Path_Null_Byte_Rejected, "Reject raw NUL byte");
      end;

      --  Colon / invalid char & forbidden extension
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/c:/win.ini"), False, Rel, St);
      Check (St = Path_Invalid_Character, "Reject colon");

      Resolve_Static_Path
        (Cfg, Make_Path ("/static/secret.env"), False, Rel, St);
      Check (St = Path_Extension_Forbidden
               and then Map_Path_Error_To_HTTP (St) = Status_403_Forbidden,
             "Reject forbidden .env extension");

      --  URI too long
      Resolve_Static_Path (Cfg, Empty_Path, True, Rel, St);
      Check (St = Path_Too_Long, "Reject overlong static path");

      --  Stream descriptor & chunked streaming plan
      Resolve_Static_Path
        (Cfg, Make_Path ("/static/js/app.js"), False, Rel, St);
      Check (St = Path_Valid, "Resolve js/app.js for descriptor");

      Meta :=
        (Exists            => True,
         File_Size         => 10_000,
         Has_ETag          => True,
         ETag              => Make_Header_Text ("""abc123"""),
         Has_Cache_Control => False,
         Cache_Control     => Empty_Header_Text);

      Build_Stream_Descriptor
        (Cfg, Method_GET, Rel, Meta, Desc, Headers, Code, D_St);
      Check (D_St = Desc_OK and then Code = Status_200_OK
               and then Desc.Valid and then Headers.Count = 6,
             "Build_Stream_Descriptor 200 with ETag + Cache-Control");

      --  Chunk 1: 4096 bytes
      Next_Chunk_Plan (Desc, 16_384, Plan);
      Check (not Plan.Done and then Plan.Offset = 0
               and then Plan.Length = 4_096 and then not Plan.Is_Final,
             "Chunk 1 plan (4096)");
      Advance_Stream (Desc, Plan.Length);

      --  Chunk 2: limited by flow-control window (2000 bytes)
      Next_Chunk_Plan (Desc, 2_000, Plan);
      Check (not Plan.Done and then Plan.Offset = 4_096
               and then Plan.Length = 2_000 and then not Plan.Is_Final,
             "Chunk 2 window-capped plan (2000)");
      Advance_Stream (Desc, Plan.Length);

      --  Zero window pauses cleanly
      Next_Chunk_Plan (Desc, 0, Plan);
      Check (Plan.Done and then not Plan.Is_Final and then Plan.Length = 0,
             "Zero window pauses without final");

      --  Chunk 3: final 3904 bytes
      Next_Chunk_Plan (Desc, 16_384, Plan);
      Check (not Plan.Done and then Plan.Offset = 6_096
               and then Plan.Length = 3_904 and then Plan.Is_Final,
             "Chunk 3 final plan (3904)");
      Advance_Stream (Desc, Plan.Length);

      Next_Chunk_Plan (Desc, 16_384, Plan);
      Check (Plan.Done and then Plan.Is_Final, "Stream complete");

      --  HEAD descriptor produces Done/Is_Final immediately
      Build_Stream_Descriptor
        (Cfg, Method_HEAD, Rel, Meta, Desc, Headers, Code, D_St);
      Check (D_St = Desc_OK and then Desc.Head_Only, "HEAD descriptor");
      Next_Chunk_Plan (Desc, 16_384, Plan);
      Check (Plan.Done and then Plan.Is_Final, "HEAD chunk plan done");

      --  Missing file -> 404, oversized -> 413, POST -> 405
      Meta.Exists := False;
      Build_Stream_Descriptor
        (Cfg, Method_GET, Rel, Meta, Desc, Headers, Code, D_St);
      Check (D_St = Desc_Not_Found and then Code = Status_404_Not_Found,
             "Missing file 404");

      Meta.Exists    := True;
      Meta.File_Size := Cfg.Max_File_Size + 1;
      Build_Stream_Descriptor
        (Cfg, Method_GET, Rel, Meta, Desc, Headers, Code, D_St);
      Check (D_St = Desc_File_Too_Large
               and then Code = Status_413_Payload_Too_Large,
             "Oversized file 413");

      Meta.File_Size := 100;
      Build_Stream_Descriptor
        (Cfg, Method_POST, Rel, Meta, Desc, Headers, Code, D_St);
      Check (D_St = Desc_Method_Not_Allowed
               and then Code = Status_405_Method_Not_Allowed,
             "POST static file 405");

      Ada.Text_IO.Put_Line ("PASS: Test_Static_Files");
   end Test_Static_Files;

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

begin
   Test_Types_And_Head;
   Test_Dispatch;
   Test_Health;
   Test_Static_Files;
   Test_JSON_Glue;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_HTTP2_Router;
