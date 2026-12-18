--  Test suite for HTTP2_Router.

with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;

procedure Test_HTTP2_Router is
   use type Interfaces.Unsigned_32;

   procedure Check (Cond : Boolean; Msg : String);
   procedure Test_Types_And_Head;
   procedure Test_Dispatch;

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

begin
   Test_Types_And_Head;
   Test_Dispatch;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_HTTP2_Router;
