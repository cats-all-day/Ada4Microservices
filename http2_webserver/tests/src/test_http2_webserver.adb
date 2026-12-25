--  Unit and wire-level integration tests for the linkable http2_webserver
--  library crate.

with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2.Connection;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Auth;         use HTTP2_Router.Auth;
with HTTP2_Router.Pipeline;     use HTTP2_Router.Pipeline;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;       use HTTP2_Router.Health;
with HTTP2_Router.Session;
with PG_Wire.Types;
with PG_Pooler.Types;
with PG_Pooler.Pool;
with JSON_Parser.Types;
with JSON_Parser.Document;
with Rate_Limiter.Types;
with HTTP2_Webserver.Config;    use HTTP2_Webserver.Config;
with HTTP2_Webserver.App;       use HTTP2_Webserver.App;
with HTTP2_Webserver.Bookends;  use HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Server;
with HTTP2_Webserver.Logger;
with Spark_Webserver_Verify;
with Test_Bookend_Hooks;

procedure Test_HTTP2_Webserver is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type HTTP2.Types.Stream_ID;
   use type PG_Pooler.Types.Pool_Error;
   use type HTTP2_Webserver.Server.Handler_Action;

   procedure Check (Cond : Boolean; Msg : String);
   function Body_Contains
     (Buf    : HTTP2.Types.Octet_Array;
      Len    : Natural;
      Needle : String) return Boolean;
   procedure Test_Config;
   procedure Test_App_Unit;
   procedure Test_Session_Integration;
   procedure Test_Rate_Limit_Helpers;
   procedure Test_Logger;
   procedure Test_Outer_Bookends_And_Pipeline;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   function Body_Contains
     (Buf    : HTTP2.Types.Octet_Array;
      Len    : Natural;
      Needle : String) return Boolean
   is
   begin
      if Needle'Length = 0 or else Len < Needle'Length then
         return False;
      end if;
      for I in 0 .. Len - Needle'Length loop
         declare
            Match : Boolean := True;
         begin
            for J in 0 .. Needle'Length - 1 loop
               if Buf (Buf'First + I + J) /=
                 HTTP2.Types.Octet (Character'Pos (Needle (Needle'First + J)))
               then
                  Match := False;
                  exit;
               end if;
            end loop;
            if Match then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Body_Contains;

   procedure Test_Config is
      Port  : Port_Number;
      Num   : Positive;
      OK    : Boolean;
      Path  : Config_String;
      LongP : constant String (1 .. 110) := [1 => '/', others => 'a'];
   begin
      Parse_Port ("8080", Port, OK);
      Check (OK and then Port = 8080, "Parse_Port 8080");
      Parse_Port ("1", Port, OK);
      Check (OK and then Port = 1, "Parse_Port 1");
      Parse_Port ("65535", Port, OK);
      Check (OK and then Port = 65_535, "Parse_Port 65535");

      Parse_Port ("", Port, OK);
      Check (not OK, "Parse_Port empty rejected");
      Parse_Port ("0", Port, OK);
      Check (not OK, "Parse_Port 0 rejected");
      Parse_Port ("65536", Port, OK);
      Check (not OK, "Parse_Port 65536 rejected");
      Parse_Port ("80a", Port, OK);
      Check (not OK, "Parse_Port non-digit rejected");
      Parse_Port ("999999999999999", Port, OK);
      Check (not OK, "Parse_Port overflow rejected");

      Parse_Positive_Bounded ("500", 100, 1_000, Num, OK);
      Check (OK and then Num = 500, "Parse_Positive_Bounded valid");
      Parse_Positive_Bounded ("50", 100, 1_000, Num, OK);
      Check (not OK, "Parse_Positive_Bounded below min");
      Parse_Positive_Bounded ("1001", 100, 1_000, Num, OK);
      Check (not OK, "Parse_Positive_Bounded above max");

      Build_Unix_Socket_Path
        (Make_Config_String ("/cloudsql/p:r:i/.s.PGSQL.5432"), 5432, Path, OK);
      Check (OK and then To_String (Path) = "/cloudsql/p:r:i/.s.PGSQL.5432",
             "Build_Unix_Socket_Path direct");

      Build_Unix_Socket_Path
        (Make_Config_String ("/cloudsql/p:r:i"), 5432, Path, OK);
      Check (OK and then To_String (Path) = "/cloudsql/p:r:i/.s.PGSQL.5432",
             "Build_Unix_Socket_Path dir");

      Build_Unix_Socket_Path
        (Make_Config_String ("/tmp/pg/"), 5433, Path, OK);
      Check (OK and then To_String (Path) = "/tmp/pg/.s.PGSQL.5433",
             "Build_Unix_Socket_Path trailing slash");

      Build_Unix_Socket_Path
        (Make_Config_String ("localhost"), 5432, Path, OK);
      Check (not OK, "Build_Unix_Socket_Path non-absolute rejected");

      Build_Unix_Socket_Path
        (Make_Config_String (LongP), 5432, Path, OK);
      Check (not OK, "Build_Unix_Socket_Path overlong rejected");

      declare
         Flag : Boolean;
      begin
         Parse_Boolean ("true", Flag, OK);
         Check (OK and then Flag, "Parse_Boolean true");
         Parse_Boolean ("TRUE", Flag, OK);
         Check (OK and then Flag, "Parse_Boolean TRUE");
         Parse_Boolean ("1", Flag, OK);
         Check (OK and then Flag, "Parse_Boolean 1");
         Parse_Boolean ("yes", Flag, OK);
         Check (OK and then Flag, "Parse_Boolean yes");
         Parse_Boolean ("On", Flag, OK);
         Check (OK and then Flag, "Parse_Boolean On");
         Parse_Boolean ("false", Flag, OK);
         Check (OK and then not Flag, "Parse_Boolean false");
         Parse_Boolean ("0", Flag, OK);
         Check (OK and then not Flag, "Parse_Boolean 0");
         Parse_Boolean ("NO", Flag, OK);
         Check (OK and then not Flag, "Parse_Boolean NO");
         Parse_Boolean ("off", Flag, OK);
         Check (OK and then not Flag, "Parse_Boolean off");
         Parse_Boolean ("", Flag, OK);
         Check (not OK, "Parse_Boolean empty rejected");
         Parse_Boolean ("maybe", Flag, OK);
         Check (not OK, "Parse_Boolean invalid rejected");
         Parse_Boolean ("2", Flag, OK);
         Check (not OK, "Parse_Boolean 2 rejected");
      end;

      Check (Default_Runtime_Config.Rate_Limit_Enabled
               and then Default_Runtime_Config.Rate_Limit_Requests = 100
               and then Default_Runtime_Config.Rate_Limit_Window_S = 60,
             "Default rate limit config");

      Ada.Text_IO.Put_Line ("PASS: Test_Config");
   end Test_Config;

   procedure Test_App_Unit is
      Table    : Route_Table;
      M        : Match_Result;
      Pool     : PG_Pooler.Pool.Pool_State;
      P_Cfg    : constant PG_Pooler.Types.Pool_Config :=
        (Client_Cap => 4, Server_Cap => 2, Queue_Cap => 4);
      R        : Readiness_State;
      Hdrs     : HTTP2.HPACK.Field_List;
      Resp_Buf : HTTP2.Types.Octet_Array (1 .. Max_JSON_Resp_Bytes);
      Resp_Len : Natural;
      Code     : HTTP_Status_Code;
      S_Id     : PG_Pooler.Types.Server_Id;
      Wake     : PG_Pooler.Types.Wakeup_Result;
      P_Err    : PG_Pooler.Types.Pool_Error;
      OK       : Boolean;
   begin
      --  Probe-only route table contains ONLY /healthz and /readyz.
      Build_Probe_Route_Table (Table);
      Check (Table.Count = 2, "probe route table has exactly 2 routes");

      Match_Route (Table, Method_GET, Make_Path ("/healthz"), False, M);
      Check (M.Outcome = Match_OK and then M.Target = Target_Health_Live,
             "route /healthz");
      Match_Route (Table, Method_GET, Make_Path ("/readyz"), False, M);
      Check (M.Outcome = Match_OK and then M.Target = Target_Health_Ready,
             "route /readyz");

      --  No built-in demo routes exist in the library crate.
      Match_Route (Table, Method_GET, Make_Path ("/"), False, M);
      Check (M.Outcome = Match_Not_Found, "no built-in / route");
      Match_Route (Table, Method_OPTIONS, Make_Path ("*"), False, M);
      Check (M.Outcome = Match_Not_Found, "no built-in OPTIONS * route");
      Match_Route (Table, Method_POST, Make_Path ("/api/echo"), False, M);
      Check (M.Outcome = Match_Not_Found, "no built-in /api/echo route");
      Match_Route (Table, Method_GET, Make_Path ("/api/db/ping"), False, M);
      Check (M.Outcome = Match_Not_Found, "no built-in /api/db/ping route");
      Match_Route (Table, Method_POST, Make_Path ("/api/db/echo"), False, M);
      Check (M.Outcome = Match_Not_Found, "no built-in /api/db/echo route");

      --  Applications can freely register any route (including / and /static/)
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => 10,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "app can register /");
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/static/app.js",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => 11,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "app can register /static/app.js without restriction");

      Match_Route (Table, Method_GET, Make_Path ("/"), False, M);
      Check (M.Outcome = Match_OK and then M.Handler = 10,
             "app route / matched");
      Match_Route (Table, Method_GET, Make_Path ("/static/app.js"), False, M);
      Check (M.Outcome = Match_OK and then M.Handler = 11,
             "app route /static/app.js matched");

      --  Readiness states
      PG_Pooler.Pool.Initialize (Pool, P_Cfg);
      R := Compute_Readiness (False, False, Pool, 0, 32);
      Check (Is_Ready (R), "ready when PG disabled");
      R := Compute_Readiness (True, False, Pool, 0, 32);
      Check (not Is_Ready (R), "not ready when shutting down");
      R := Compute_Readiness (False, True, Pool, 0, 32);
      Check (not Is_Ready (R), "not ready when PG enabled & 0 backends");

      PG_Pooler.Pool.Register_Server
        (Pool, PG_Wire.Types.Protocol_Version_3_0,
         (Backend_PID => 1, Key_Length => 4,
          Key_Bytes => [1 => 1, 2 => 2, 3 => 3, 4 => 4, others => 0]),
         S_Id, Wake, P_Err);
      Check (P_Err = PG_Pooler.Types.Pool_OK
               and then S_Id = 1
               and then not Wake.Has_Woken_Client,
             "register server in pool");

      R := Compute_Readiness (False, True, Pool, 1, 32);
      Check (Is_Ready (R) and then R.Available_Pool_Slots = 1,
             "ready with 1 backend");
      R := Compute_Readiness (True, True, Pool, 1, 32);
      Check (not Is_Ready (R), "not ready during shutdown with backend");

      --  Service error builder GET & HEAD
      Build_Service_Error_Response
        (Status_503_Service_Unavailable, "db_unavailable", False,
         Hdrs, Resp_Buf, Resp_Len);
      Check (Hdrs.Count = 4
               and then Body_Contains
                          (Resp_Buf, Resp_Len, """error"":""db_unavailable"""),
             "Build_Service_Error_Response GET");
      Build_Service_Error_Response
        (Status_503_Service_Unavailable, "db_unavailable", True,
         Hdrs, Resp_Buf, Resp_Len);
      Check (Hdrs.Count = 4 and then Resp_Len = 0,
             "Build_Service_Error_Response HEAD");

      --  Default library handlers return clean 404 / 500 responses
      declare
         Head   : Request_Head := Empty_Request_Head;
         EmptyB : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
         PG_Buf : PG_Wire.Types.Octet_Array (1 .. Max_DB_Query_Bytes) :=
           [others => 0];
         PG_Len : PG_Wire.Types.Byte_Count;
         Q_Tag  : Interfaces.Unsigned_32;
         Act    : HTTP2_Webserver.Server.Handler_Action;
         PG_In  : constant PG_Wire.Types.Octet_Array (1 .. 0) := [others => 0];
      begin
         Head.Method := Method_GET;
         Head.Path   := Make_Path ("/unhandled");
         HTTP2_Webserver.Server.Default_Handlers.On_Request
           (M, Head, EmptyB, False, Act, Hdrs, Resp_Buf, Resp_Len, Code,
            PG_Buf, PG_Len, Q_Tag);
         Check (Act = HTTP2_Webserver.Server.Action_Respond
                  and then Code = Status_404_Not_Found
                  and then PG_Len = 0
                  and then Q_Tag = 0,
                "Default_On_Request returns 404");

         HTTP2_Webserver.Server.Default_Handlers.On_DB_Reply
           (0, PG_In, False, Hdrs, Resp_Buf, Resp_Len, Code);
         Check (Code = Status_500_Internal_Server_Error,
                "Default_On_DB_Reply returns 500");
      end;

      Ada.Text_IO.Put_Line ("PASS: Test_App_Unit");
   end Test_App_Unit;

   procedure Test_Session_Integration is
      use HTTP2.Connection;
      use HTTP2_Router.Session;

      type State_Box is record
         Cli  : Connection;
         Srv  : Routed_Session;
      end record;
      type Box_Access is access State_Box;

      Handler_App_Custom : constant Handler_ID := 1;
      Handler_App_Static : constant Handler_ID := 2;

      B        : constant Box_Access := new State_Box;
      Table    : Route_Table;
      Ready_OK : constant Readiness_State := Default_Readiness;
      Ready_No : constant Readiness_State :=
        (Shutting_Down => True, Pool_Ready => True, Backend_Ready => True,
         Active_Connections => 1, Max_Connections => 32,
         Available_Pool_Slots => 0);
      Out_Buf  : HTTP2.Types.Octet_Array (1 .. Max_Outbound_Buffer_Size);
      Out_Len  : Natural;
      Consumed : Natural;
      Stat     : HTTP2.Types.Protocol_Status;
      Hdrs     : HTTP2.HPACK.Field_List;
      Found    : Boolean;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      M        : Match_Result;
      Head     : Request_Head;
      Req_B    : HTTP2.Types.Octet_Array (1 .. Max_Request_Body_Size);
      Req_L    : Request_Body_Len_Type;
      Ovf      : Boolean;
      Resp_B   : HTTP2.Types.Octet_Array (1 .. Max_JSON_Resp_Bytes);
      Resp_L   : Natural;
      OK       : Boolean;
      Saw_200  : Boolean := False;
      Saw_503  : Boolean := False;

      procedure Pump_Cli_To_Srv (R : Readiness_State);
      procedure Pump_Cli_To_Srv (R : Readiness_State) is
      begin
         Drain_Outbound (B.Cli, Out_Buf, Out_Len);
         if Out_Len > 0 then
            Feed_Bytes (B.Srv, Table, R, Out_Buf (1 .. Out_Len), Consumed);
            Check (Consumed = Out_Len, "Srv consumed cli bytes");
         end if;
      end Pump_Cli_To_Srv;

      procedure Pump_Srv_To_Cli (Expect_Status : String; Flag : out Boolean);
      procedure Pump_Srv_To_Cli (Expect_Status : String; Flag : out Boolean) is
         Pos : Natural := 1;
         Hdr : HTTP2.Frames.Frame_Header;
         Evt : Inbound_Event;
      begin
         Flag := False;
         Take_Outbound (B.Srv, Out_Buf, Out_Len);
         while Pos + HTTP2.Types.Frame_Header_Size - 1 <= Out_Len loop
            Hdr := HTTP2.Frames.Decode_Header
              (Out_Buf (Pos .. Pos + HTTP2.Types.Frame_Header_Size - 1));
            Pos := Pos + HTTP2.Types.Frame_Header_Size;
            Process_Frame
              (B.Cli, Hdr, Out_Buf (Pos .. Pos + Natural (Hdr.Length) - 1),
               Evt);
            Pos := Pos + Natural (Hdr.Length);
            if Evt.Kind = Event_Headers_Received and then Evt.Fields.Count > 0
            then
               if HTTP2.Fields.Octets_Equal_String
                 (Evt.Fields.Items (1).Value
                    (1 .. Evt.Fields.Items (1).Value_Len),
                  Expect_Status)
               then
                  Flag := True;
               end if;
            end if;
         end loop;
      end Pump_Srv_To_Cli;
   begin
      Build_Probe_Route_Table (Table);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/custom",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_App_Custom,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "add /custom");
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/static/app.js",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_App_Static,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "add /static/app.js");

      Initialize (B.Cli, HTTP2.Types.Client);
      Initialize_Session (B.Srv);

      Pump_Srv_To_Cli ("200", OK);
      Pump_Cli_To_Srv (Ready_OK);
      Pump_Srv_To_Cli ("200", OK);

      --  GET /readyz -> 200
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":scheme", "http");
      Append_Header (Hdrs, ":authority", "localhost");
      Append_Header (Hdrs, ":path", "/readyz");
      Queue_Request_Headers (B.Cli, 1, Hdrs, True, True, Stat);
      Check (HTTP2.Types.Is_OK (Stat), "cli GET /readyz");
      Pump_Cli_To_Srv (Ready_OK);
      Pump_Srv_To_Cli ("200", Saw_200);
      Check (Saw_200, "GET /readyz returned 200");

      --  GET /readyz during shutdown -> 503
      Queue_Request_Headers (B.Cli, 3, Hdrs, True, True, Stat);
      Check (HTTP2.Types.Is_OK (Stat), "cli GET /readyz shutdown");
      Pump_Cli_To_Srv (Ready_No);
      Pump_Srv_To_Cli ("503", Saw_503);
      Check (Saw_503, "GET /readyz returned 503 on shutdown");

      --  GET /custom dispatched to app handler
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":scheme", "http");
      Append_Header (Hdrs, ":authority", "localhost");
      Append_Header (Hdrs, ":path", "/custom");
      Queue_Request_Headers (B.Cli, 5, Hdrs, True, True, Stat);
      Check (HTTP2.Types.Is_OK (Stat), "cli GET /custom");
      Pump_Cli_To_Srv (Ready_OK);
      Take_Pending_Request (B.Srv, Found, SID, M, Head, Req_B, Req_L, Ovf);
      Check (Found and then SID = 5 and then M.Handler = Handler_App_Custom,
             "pending GET /custom");
      Build_Basic_Response_Headers (Status_200_OK, Content_Type_JSON, 2, Hdrs);
      Copy_String_To_HTTP2 ("{}", Resp_B);
      Resp_L := 2;
      Submit_Buffered_Response (B.Srv, SID, Hdrs, Resp_B, Resp_L, OK);
      Check (OK, "submit custom response");
      Pump_Srv_To_Cli ("200", Saw_200);
      Check (Saw_200, "GET /custom returned 200");

      --  GET /static/app.js dispatched to app handler (no restriction)
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":scheme", "http");
      Append_Header (Hdrs, ":authority", "localhost");
      Append_Header (Hdrs, ":path", "/static/app.js");
      Queue_Request_Headers (B.Cli, 7, Hdrs, True, True, Stat);
      Check (HTTP2.Types.Is_OK (Stat), "cli GET /static/app.js");
      Pump_Cli_To_Srv (Ready_OK);
      Take_Pending_Request (B.Srv, Found, SID, M, Head, Req_B, Req_L, Ovf);
      Check (Found and then SID = 7 and then M.Handler = Handler_App_Static,
             "pending GET /static/app.js");
      Build_Basic_Response_Headers (Status_200_OK, Content_Type_JSON, 2, Hdrs);
      Submit_Buffered_Response (B.Srv, SID, Hdrs, Resp_B, Resp_L, OK);
      Check (OK, "submit /static/app.js response");
      Pump_Srv_To_Cli ("200", Saw_200);
      Check (Saw_200, "GET /static/app.js returned 200");

      --  GET /unmatched -> 404 Not Found
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":scheme", "http");
      Append_Header (Hdrs, ":authority", "localhost");
      Append_Header (Hdrs, ":path", "/unmatched");
      Queue_Request_Headers (B.Cli, 9, Hdrs, True, True, Stat);
      Check (HTTP2.Types.Is_OK (Stat), "cli GET /unmatched");
      Pump_Cli_To_Srv (Ready_OK);
      Pump_Srv_To_Cli ("404", OK);
      Check (OK, "GET /unmatched returned 404");

      Ada.Text_IO.Put_Line ("PASS: Test_Session_Integration");
   end Test_Session_Integration;

   procedure Test_Rate_Limit_Helpers is
      Hdrs     : HTTP2.HPACK.Field_List;
      Meta     : Request_Metadata;
      Key      : Rate_Limiter.Types.Rate_Key;
      Table    : Route_Table;
      M        : Match_Result;
      Resp_Buf : HTTP2.Types.Octet_Array (1 .. Max_JSON_Resp_Bytes);
      Resp_Len : Natural;
      OK       : Boolean;
   begin
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":path", "/api/items?x=1");
      Append_Header (Hdrs, "x-forwarded-for", "  203.0.113.10 , 10.0.0.1 ");
      Append_Header (Hdrs, "x-request-id", "req-abc-123");
      Append_Header (Hdrs, "x-cloud-trace-context", "trace1/span2;o=1");
      Extract_Request_Metadata (Hdrs, Meta);
      Check (Meta.Has_XFF
               and then HTTP2.Fields.Octets_Equal_String
                          (Meta.XFF_Client.Data (1 .. Meta.XFF_Client.Length),
                           "203.0.113.10"),
             "Extract leftmost trimmed XFF");
      Check (Meta.Has_Request_ID
               and then HTTP2.Fields.Octets_Equal_String
                          (Meta.Request_ID.Data (1 .. Meta.Request_ID.Length),
                           "req-abc-123"),
             "Extract x-request-id");
      Check (Meta.Has_Trace
               and then HTTP2.Fields.Octets_Equal_String
                          (Meta.Trace_Context.Data
                             (1 .. Meta.Trace_Context.Length),
                           "trace1/span2;o=1"),
             "Extract x-cloud-trace-context");

      Resolve_Client_Key (Meta, "127.0.0.1", Key);
      Check (Rate_Limiter.Types.Keys_Equal
               (Key, Rate_Limiter.Types.Make_Key ("203.0.113.10")),
             "Resolve_Client_Key prefers XFF");

      --  Empty/whitespace XFF falls back to peer address.
      Hdrs := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Hdrs, ":method", "GET");
      Append_Header (Hdrs, ":path", "/");
      Append_Header (Hdrs, "x-forwarded-for", "  , 10.0.0.1");
      Extract_Request_Metadata (Hdrs, Meta);
      Check (not Meta.Has_XFF, "empty leftmost XFF rejected");
      Resolve_Client_Key (Meta, "192.0.2.5", Key);
      Check (Rate_Limiter.Types.Keys_Equal
               (Key, Rate_Limiter.Types.Make_Key ("192.0.2.5")),
             "Resolve_Client_Key falls back to peer IP");
      Resolve_Client_Key (Meta, "", Key);
      Check (Rate_Limiter.Types.Keys_Equal
               (Key, Rate_Limiter.Types.Make_Key ("unknown")),
             "Resolve_Client_Key falls back to unknown");

      --  Exemption rules.
      Build_Probe_Route_Table (Table);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => "/api/items",
            Methods     => Single_Method (Method_GET),
            Target      => Target_Handler,
            Handler     => 1,
            Auth_Policy => Public_Route_Policy),
         OK);
      Check (OK, "add /api/items");
      Match_Route (Table, Method_GET, Make_Path ("/healthz"), False, M);
      Check (Is_Rate_Limit_Exempt (M), "/healthz exempt");
      Match_Route (Table, Method_GET, Make_Path ("/readyz"), False, M);
      Check (Is_Rate_Limit_Exempt (M), "/readyz exempt");
      Match_Route (Table, Method_GET, Make_Path ("/api/items"), False, M);
      Check (not Is_Rate_Limit_Exempt (M), "/api/items not exempt");
      Match_Route (Table, Method_GET, Make_Path ("/missing"), False, M);
      Check (not Is_Rate_Limit_Exempt (M), "404 not exempt");

      --  429 response builder GET & HEAD.
      Build_Rate_Limit_Response (7, False, Hdrs, Resp_Buf, Resp_Len);
      Check (Hdrs.Count = 5, "429 header count");
      Check (HTTP2.Fields.Octets_Equal_String
               (Hdrs.Items (1).Value (1 .. Hdrs.Items (1).Value_Len), "429"),
             "429 status header");
      Check (HTTP2.Fields.Octets_Equal_String
               (Hdrs.Items (5).Name (1 .. Hdrs.Items (5).Name_Len),
                "retry-after")
               and then HTTP2.Fields.Octets_Equal_String
                          (Hdrs.Items (5).Value
                             (1 .. Hdrs.Items (5).Value_Len),
                           "7"),
             "429 retry-after header");
      Check (Body_Contains (Resp_Buf, Resp_Len, """error"":""rate_limited""")
               and then Body_Contains
                          (Resp_Buf, Resp_Len, """retry_after"":7"),
             "429 JSON body");

      Build_Rate_Limit_Response (12, True, Hdrs, Resp_Buf, Resp_Len);
      Check (Resp_Len = 0 and then Hdrs.Count = 5, "429 HEAD empty body");

      Ada.Text_IO.Put_Line ("PASS: Test_Rate_Limit_Helpers");
   end Test_Rate_Limit_Helpers;

   procedure Test_Logger is
      use HTTP2_Webserver.Logger;

      TS         : String (1 .. 24);
      TS_Len     : Natural;
      Buf        : Log_Buffer;
      Len        : Natural;
      Entry_Item : Access_Log_Entry;

      procedure Assert_Valid_Single_Line_JSON (S : String; Label : String);
      procedure Assert_Valid_Single_Line_JSON (S : String; Label : String) is
         Raw : JSON_Parser.Types.Octet_Array (1 .. S'Length);
         Doc : JSON_Parser.Document.Document
           (Max_Nodes => 64, Max_Pool_Bytes => 4_096);
         Err : JSON_Parser.Types.Parse_Status;
      begin
         for Ch of S loop
            Check (Ch /= ASCII.LF and then Ch /= ASCII.CR,
                   Label & ": raw newline in JSON line");
         end loop;
         for I in 0 .. S'Length - 1 loop
            Raw (1 + I) :=
              JSON_Parser.Types.Octet (Character'Pos (S (S'First + I)));
         end loop;
         JSON_Parser.Document.Parse (Raw, Doc, Err);
         Check (JSON_Parser.Types.Is_OK (Err),
                Label & ": invalid JSON produced");
      end Assert_Valid_Single_Line_JSON;

      Bad_Path : constant String :=
        "/foo""bar\baz" & ASCII.LF & ASCII.CR & ASCII.HT & ASCII.NUL
        & Character'Val (16#1F#) & Character'Val (16#7F#)
        & Character'Val (16#FF#);
      Bad_Req  : constant String :=
        "evil""" & ASCII.LF & "{""severity"":""INFO"",""fake"":true}";
      UTF8_Msg : constant String :=
        "caf" & Character'Val (16#C3#) & Character'Val (16#A9#) & " ok";
   begin
      Check (Severity_For_Status (200) = Severity_INFO, "200 -> INFO");
      Check (Severity_For_Status (429) = Severity_WARNING, "429 -> WARNING");
      Check (Severity_For_Status (503) = Severity_ERROR, "503 -> ERROR");

      Format_UTC_Timestamp (0, 0, TS, TS_Len);
      Check (TS (1 .. TS_Len) = "1970-01-01T00:00:00.000Z", "epoch ts");
      Format_UTC_Timestamp (951_782_400, 42, TS, TS_Len);
      Check (TS (1 .. TS_Len) = "2000-02-29T00:00:00.042Z", "2000 leap day");
      Format_UTC_Timestamp (1_709_164_800, 999, TS, TS_Len);
      Check (TS (1 .. TS_Len) = "2024-02-29T00:00:00.999Z", "2024 leap day");
      Format_UTC_Timestamp (1_797_638_400, 5, TS, TS_Len);
      Check (TS (1 .. TS_Len) = "2026-12-19T00:00:00.005Z", "2026-12-19 ts");

      Entry_Item := (others => <>);
      Entry_Item.Severity     := Severity_WARNING;
      Entry_Item.Unix_Seconds := 1_797_638_400;
      Entry_Item.Millis       := 123;
      Entry_Item.Method (1 .. 3) := "GET";
      Entry_Item.Method_Len   := 3;
      Entry_Item.Path (1 .. Bad_Path'Length) := Bad_Path;
      Entry_Item.Path_Len     := Bad_Path'Length;
      Entry_Item.Status       := 429;
      Entry_Item.Latency_Ms   := 4;
      Entry_Item.Bytes_Sent   := 40;
      Entry_Item.Has_Request_ID := True;
      Entry_Item.Request_ID (1 .. Bad_Req'Length) := Bad_Req;
      Entry_Item.Request_ID_Len := Bad_Req'Length;
      Entry_Item.Has_Trace    := True;
      Entry_Item.Trace (1 .. 5) := "t1/s2";
      Entry_Item.Trace_Len    := 5;
      Entry_Item.Rate_Limited := True;
      Entry_Item.Retry_After  := 9;

      Format_Access_Log (Entry_Item, Buf, Len);
      Assert_Valid_Single_Line_JSON (Buf (1 .. Len), "escaped access log");

      Format_Event_Log
        (Severity_ERROR, 1_797_638_400, 7, "pg_connect_retry",
         UTF8_Msg & """" & ASCII.LF & "line2", Buf, Len);
      Assert_Valid_Single_Line_JSON (Buf (1 .. Len), "escaped event log");

      Ada.Text_IO.Put_Line ("PASS: Test_Logger");
   end Test_Logger;

   procedure Test_Outer_Bookends_And_Pipeline is
      use Spark_Webserver_Verify;

      Def_Hooks : constant HTTP2_Webserver.Server.Outer_Bookends :=
        HTTP2_Webserver.Server.Default_Bookends;
      Cus_Hooks : constant HTTP2_Webserver.Server.Outer_Bookends :=
        (On_Request_Enter => Test_Bookend_Hooks.On_Enter'Access,
         On_Response_Emit => Test_Bookend_Hooks.On_Exit'Access);
      Req       : Bookend_Request_Info := Empty_Bookend_Request;
      Dec       : Bookend_Enter_Decision;
      Resp      : Bookend_Response_Info := Empty_Bookend_Response;
      Table     : Route_Table := Empty_Route_Table;
      B_Chain   : Before_Auth_Chain := Empty_Before_Auth_Chain;
      A_Chain   : After_Auth_Chain  := Empty_After_Auth_Chain;
      OK        : Boolean;
      M         : Match_Result;
      State     : Verified_Server_State;
      Trace     : Bookend_Lifecycle_Trace;
   begin
      --  1. Default no-op outer bookends pass through cleanly.
      Req.Stream_ID := 1;
      Req.Method    := Method_GET;
      Req.Path      := Make_Path ("/api/items");
      Req.Matched   := True;
      Req.Handler   := 1;

      Def_Hooks.On_Request_Enter (Req, Dec);
      Check (Dec.Proceed and then Dec.HTTP_Status = Status_200_OK,
             "Default On_Request_Enter passes through");
      Resp := (Stream_ID => 1, Method => Method_GET, Path => Req.Path,
               HTTP_Status => Status_200_OK, Bytes_Sent => 16,
               Short_Circuited => False);
      Def_Hooks.On_Response_Emit (Resp);

      --  2. Custom outer bookend callbacks execute cleanly.
      Test_Bookend_Hooks.Enter_Count := 0;
      Test_Bookend_Hooks.Exit_Count  := 0;
      Cus_Hooks.On_Request_Enter (Req, Dec);
      Check (Dec.Proceed and then Test_Bookend_Hooks.Enter_Count = 1,
             "Custom On_Request_Enter invoked");
      Cus_Hooks.On_Response_Emit (Resp);
      Check (Test_Bookend_Hooks.Exit_Count = 1
               and then Test_Bookend_Hooks.Last_Status = Status_200_OK,
             "Custom On_Response_Emit invoked");

      --  3. Generic SPARK lifecycle harness: outer bookends + 3-phase pipeline
      Add_Before_Auth_Step (B_Chain, Step_Before_Edge, OK);
      Check (OK, "Add before_auth step");
      Add_After_Auth_Step (A_Chain, Step_After_Audit, OK);
      Check (OK, "Add after_auth step");

      Add_Route
        (Table,
         Make_Route
           ("/protected", Single_Method (Method_GET), Handler => 1,
            Auth_Policy => Authenticated_Route_Policy,
            Before_Auth => B_Chain,
            After_Auth  => A_Chain),
         OK);
      Check (OK, "Add /protected route");

      Match_Route (Table, Method_GET, Make_Path ("/protected"), False, M);
      Check (M.Outcome = Match_OK, "Match /protected");

      --  3a. Pass-through: Enter -> Before -> Auth -> After -> Handler -> Exit
      State := (Authenticated_User => True, others => <>);
      Execute_With_Bookends (State, M, Req, Trace);
      Check (Trace.Enter_Ran
               and then Trace.Pipeline_Ran
               and then Trace.Exit_Ran
               and then not Trace.Short_Circuited
               and then Trace.Final_Status = Status_200_OK
               and then State.Last_Resp.Bytes_Sent = 42
               and then State.Num_Events = 6
               and then State.Events (1) = Evt_Bookend_Enter
               and then State.Events (2) = Evt_Before_Auth
               and then State.Events (3) = Evt_Auth_Lookup
               and then State.Events (4) = Evt_After_Auth
               and then State.Events (5) = Evt_Handler
               and then State.Events (6) = Evt_Bookend_Exit,
             "Full outer bookends + 3-phase pipeline ordering");

      --  3b. Outer entry bookend short-circuits before pipeline entry
      State := (Short_Circuit_Enter => True,
                Enter_Status        => Status_503_Service_Unavailable,
                Authenticated_User  => True,
                others              => <>);
      Execute_With_Bookends (State, M, Req, Trace);
      Check (Trace.Enter_Ran
               and then not Trace.Pipeline_Ran
               and then Trace.Exit_Ran
               and then Trace.Short_Circuited
               and then Trace.Final_Status = Status_503_Service_Unavailable
               and then State.Num_Events = 2
               and then State.Events (1) = Evt_Bookend_Enter
               and then State.Events (2) = Evt_Bookend_Exit,
             "Outer bookend short-circuit skips pipeline and calls exit");

      --  3c. Fail-closed during_auth 401 still invokes outer exit bookend
      State := (Authenticated_User => False, others => <>);
      Execute_With_Bookends (State, M, Req, Trace);
      Check (Trace.Enter_Ran
               and then Trace.Pipeline_Ran
               and then Trace.Exit_Ran
               and then not Trace.Short_Circuited
               and then Trace.Final_Status = Status_401_Unauthorized
               and then State.Num_Events = 4
               and then State.Events (1) = Evt_Bookend_Enter
               and then State.Events (2) = Evt_Before_Auth
               and then State.Events (3) = Evt_Auth_Lookup
               and then State.Events (4) = Evt_Bookend_Exit,
             "during_auth 401 short-circuits and calls exit");

      Ada.Text_IO.Put_Line ("PASS: Test_Outer_Bookends_And_Pipeline");
   end Test_Outer_Bookends_And_Pipeline;

begin
   Test_Config;
   Test_App_Unit;
   Test_Session_Integration;
   Test_Rate_Limit_Helpers;
   Test_Logger;
   Test_Outer_Bookends_And_Pipeline;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_HTTP2_Webserver;
