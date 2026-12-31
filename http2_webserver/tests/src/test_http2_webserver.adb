--  Unit and wire-level integration tests for the linkable http2_webserver
--  library crate.

with Ada.Exceptions;
with Ada.Text_IO;
with Interfaces;
with Interfaces.C;
with Interfaces.C.Strings;
with DNS_Resolver.Types;
with HTTP2.Types;
with HTTP2.Frames;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2.Connection;
with HTTP_Client.Types;
with HTTP_Client.Session;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.POSIX;
with HTTP2_Webserver.PG_Driver;
with HTTP2_Webserver.HTTP_Client_Driver;
with Test_Workflow_Handlers;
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
with HTTP2_Webserver.Logger;
with Spark_Webserver_Verify;
with Test_Bookend_Hooks;

procedure Test_HTTP2_Webserver is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type HTTP2.Types.Stream_ID;
   use type PG_Pooler.Types.Pool_Error;
   use type HTTP2_Webserver.Workflow.Action_Kind;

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
   procedure Test_Non_Blocking_Outbound_HTTP;
   procedure Test_Workflow_And_Live_Continuations;
   procedure Test_Workflow_Builders_And_Auth_Gate;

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
         EmptyB   : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
         PG_Buf   : PG_Wire.Types.Octet_Array (1 .. Max_DB_Query_Bytes) :=
           [others => 0];
         Out_Buf  : HTTP2.Types.Octet_Array
           (1 .. Max_Outbound_HTTP_Body_Bytes) := [others => 0];
         Ctx      : Test_Workflow_Handlers.Workflow_Context :=
           Test_Workflow_Handlers.Empty_Workflow_Context;
         Next_Act : HTTP2_Webserver.Workflow.Next_Action;
         PG_In    : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
           [others => 0];
         DB_Out   : HTTP2_Webserver.Workflow.DB_Outcome;
      begin
         Head.Method := Method_GET;
         Head.Path   := Make_Path ("/unhandled");
         Test_Workflow_Handlers.WF_Server.Default_Handlers.On_Request
           (M, Head, EmptyB, False, Ctx, Next_Act, Resp_Buf, PG_Buf, Out_Buf);
         Check (Next_Act.Kind = HTTP2_Webserver.Workflow.Action_Respond
                  and then Next_Act.HTTP_Status = Status_404_Not_Found,
                "Default_On_Request returns 404");

         Test_Workflow_Handlers.WF_Server.Default_Handlers.On_DB_Reply
           (0, DB_Out, PG_In, False, Ctx, Next_Act, Resp_Buf, PG_Buf, Out_Buf);
         Check (Next_Act.HTTP_Status = Status_500_Internal_Server_Error,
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
                 (HTTP2.HPACK.Field_Value (Evt.Fields, 1), Expect_Status)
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
               (HTTP2.HPACK.Field_Value (Hdrs, 1), "429"),
             "429 status header");
      Check (HTTP2.Fields.Octets_Equal_String
               (HTTP2.HPACK.Field_Name (Hdrs, 5), "retry-after")
               and then HTTP2.Fields.Octets_Equal_String
                          (HTTP2.HPACK.Field_Value (Hdrs, 5), "7"),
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

      Def_Hooks : constant Test_Workflow_Handlers.WF_Server.Outer_Bookends :=
        Test_Workflow_Handlers.WF_Server.Default_Bookends;
      Cus_Hooks : constant Test_Workflow_Handlers.WF_Server.Outer_Bookends :=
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

   procedure Test_Non_Blocking_Outbound_HTTP is
      use type Interfaces.C.int;
      use type HTTP_Client.Types.Client_Status;

      function C_System
        (Cmd : Interfaces.C.Strings.chars_ptr) return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "system";

      function Run_Cmd (Cmd : String) return Interfaces.C.int;
      function Run_Cmd (Cmd : String) return Interfaces.C.int is
         S  : Interfaces.C.Strings.chars_ptr :=
           Interfaces.C.Strings.New_String (Cmd);
         RC : Interfaces.C.int;
      begin
         RC := C_System (S);
         Interfaces.C.Strings.Free (S);
         return RC;
      end Run_Cmd;

      PID_Path : constant String := "/tmp/ada4m_ws_out.pid";
      Drv      : HTTP2_Webserver.HTTP_Client_Driver.Driver_Access;
      Req_Slow : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Req_Fast : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Empty_B  : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
      St       : HTTP_Client.Types.Client_Status;
      Acc1     : Boolean;
      Acc2     : Boolean;
      FDs      : HTTP2_Webserver.POSIX.Poll_FD_Array (1 .. 16);
      Map_Idx  : HTTP2.Types.Octet_Array (1 .. 16);
      Count    : Natural;
      First    : Natural;
      Last     : Natural;
      Ready    : Integer;
      Poll_OK  : Boolean;
      Found    : Boolean;
      Reply    : HTTP2_Webserver.HTTP_Client_Driver.Completed_HTTP_Reply;
      First_Tag : Interfaces.Unsigned_32 := 0;
      Got_Fast : Boolean := False;
      Got_Slow : Boolean := False;
      RC       : Interfaces.C.int;
   begin
      RC := Run_Cmd
        ("python3 tests/outbound_test_server.py 18182 >/dev/null 2>&1 & "
         & "echo $! > " & PID_Path);
      Check (RC = 0, "started outbound loopback test server");
      delay 0.25;

      HTTP2_Webserver.HTTP_Client_Driver.Initialize
        (Drv, DNS_TTL_Seconds => 60);

      HTTP_Client.Types.Make_Host ("localhost", Req_Slow.Host, St);
      Check (St = HTTP_Client.Types.Status_OK, "make slow host");
      HTTP_Client.Types.Make_Target ("/slow", Req_Slow.Target, St);
      Check (St = HTTP_Client.Types.Status_OK, "make slow target");
      Req_Slow.Port := 18_182;

      HTTP_Client.Types.Make_Host ("localhost", Req_Fast.Host, St);
      Check (St = HTTP_Client.Types.Status_OK, "make fast host");
      HTTP_Client.Types.Make_Target ("/fast", Req_Fast.Target, St);
      Check (St = HTTP_Client.Types.Status_OK, "make fast target");
      Req_Fast.Port := 18_182;

      HTTP2_Webserver.HTTP_Client_Driver.Submit_Request
        (Drv, 1, 1, 101, False, Req_Slow, Empty_B, 0,
         Timeout_Ms => 3_000, Accepted => Acc1);
      HTTP2_Webserver.HTTP_Client_Driver.Submit_Request
        (Drv, 1, 3, 202, False, Req_Fast, Empty_B, 0,
         Timeout_Ms => 3_000, Accepted => Acc2);
      Check (Acc1 and then Acc2, "both outbound HTTP requests accepted");
      Check (HTTP2_Webserver.HTTP_Client_Driver.DNS_Cache_Count (Drv) = 1,
             "DNS TTL cache holds 1 entry for localhost");

      for Tick in 1 .. 100 loop
         exit when Got_Fast and then Got_Slow;
         Count := 0;
         HTTP2_Webserver.HTTP_Client_Driver.Append_Poll_FDs
           (Drv, FDs, Count, Map_Idx, First, Last);
         if Count > 0 then
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, Count, 50, Ready, Poll_OK);
            Check (Poll_OK, "poll outbound HTTP fds");
            if Ready > 0 and then Last >= First then
               HTTP2_Webserver.HTTP_Client_Driver.Step
                 (Drv, FDs, First, Last, Map_Idx);
            end if;
         end if;
         HTTP2_Webserver.HTTP_Client_Driver.Check_Timeouts (Drv);

         loop
            HTTP2_Webserver.HTTP_Client_Driver.Take_Completed_Reply
              (Drv, Found, Reply);
            exit when not Found;
            if First_Tag = 0 then
               First_Tag := Reply.Request_Tag;
            end if;
            if Reply.Request_Tag = 202 then
               Got_Fast := Reply.Outcome.Succeeded
                 and then Reply.Outcome.Resp_Head.Status_Code = 200
                 and then Reply.Resp_Body_Len = 7;
            elsif Reply.Request_Tag = 101 then
               Got_Slow := Reply.Outcome.Succeeded
                 and then Reply.Outcome.Resp_Head.Status_Code = 200
                 and then Reply.Resp_Body_Len = 7;
            end if;
         end loop;
      end loop;

      Check (Got_Fast and then Got_Slow,
             "both non-blocking outbound requests succeeded");
      Check (First_Tag = 202,
             "fast request completed before slow request (non-blocking)");

      HTTP2_Webserver.HTTP_Client_Driver.Shutdown_And_Close_All (Drv);
      RC := Run_Cmd
        ("if [ -f " & PID_Path & " ]; then kill $(cat " & PID_Path
         & ") >/dev/null 2>&1 || true; fi; rm -f " & PID_Path);
      pragma Unreferenced (RC);

      Ada.Text_IO.Put_Line ("PASS: Test_Non_Blocking_Outbound_HTTP");
   end Test_Non_Blocking_Outbound_HTTP;

   procedure Test_Workflow_And_Live_Continuations is
      use type Interfaces.C.int;
      use type Interfaces.Integer_64;
      use type HTTP_Client.Types.Client_Status;

      function C_System
        (Cmd : Interfaces.C.Strings.chars_ptr) return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "system";

      function C_Getpid return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "getpid";

      function C_Kill
        (PID : Interfaces.C.int;
         Sig : Interfaces.C.int) return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "kill";

      function Run_Cmd (Cmd : String) return Interfaces.C.int;
      function Run_Cmd (Cmd : String) return Interfaces.C.int is
         S  : Interfaces.C.Strings.chars_ptr :=
           Interfaces.C.Strings.New_String (Cmd);
         RC : Interfaces.C.int;
      begin
         RC := C_System (S);
         Interfaces.C.Strings.Free (S);
         return RC;
      end Run_Cmd;

      procedure Do_H2C_GET
        (Port        : Positive;
         Path        : String;
         Status_Code : out Natural;
         Body_Str    : out String;
         Body_Len    : out Natural);

      procedure Do_H2C_GET
        (Port        : Positive;
         Path        : String;
         Status_Code : out Natural;
         Body_Str    : out String;
         Body_Len    : out Natural)
      is
         Addrs   : HTTP2_Webserver.POSIX.DNS_Address_List;
         OK      : Boolean;
         FD      : HTTP2_Webserver.POSIX.FD_Type :=
           HTTP2_Webserver.POSIX.Invalid_FD;
         In_Prog : Boolean;
         Exch    : HTTP_Client.Session.Client_Exchange;
         Req     : HTTP_Client.Types.Request_Spec :=
           HTTP_Client.Types.Empty_Request;
         Empty_B : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
         Out_Buf : HTTP2.Types.Octet_Array
           (1 .. HTTP_Client.Session.Min_Out_Buffer_Size);
         Out_Len : Natural;
         Rx_Buf  : HTTP2.Types.Octet_Array (1 .. 8_192);
         B_Buf   : HTTP2.Types.Octet_Array (1 .. 4_096) := [others => 0];
         B_Len   : Natural := 0;
         St      : HTTP_Client.Types.Client_Status;
         FDs     : HTTP2_Webserver.POSIX.Poll_FD_Array (1 .. 1);
         Ready   : Integer;
         Poll_OK : Boolean;
         Sent    : Natural;
         Got     : Natural;
         EOF_F   : Boolean;
         WBlock  : Boolean;
         IO_OK   : Boolean;
      begin
         Status_Code := 0;
         Body_Str    := [others => ' '];
         Body_Len    := 0;

         HTTP2_Webserver.POSIX.Resolve_Host ("127.0.0.1", Addrs, OK);
         if not OK or else Addrs.Count = 0 then
            return;
         end if;
         HTTP2_Webserver.POSIX.Connect_Endpoint_Non_Blocking
           (Addrs.Items (1), Port, FD, In_Prog, OK);
         if not OK then
            return;
         end if;
         if In_Prog then
            FDs (1) := (FD => FD, Events => HTTP2_Webserver.POSIX.POLLOUT,
                        Revents => 0);
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, 1, 2_000, Ready, Poll_OK);
            HTTP2_Webserver.POSIX.Check_Connect_Complete (FD, OK);
            if not OK then
               HTTP2_Webserver.POSIX.Close_FD (FD);
               return;
            end if;
         end if;

         HTTP_Client.Types.Make_Host ("127.0.0.1", Req.Host, St);
         HTTP_Client.Types.Make_Target (Path, Req.Target, St);
         Req.Port := Port;
         HTTP_Client.Session.Initialize
           (Exch, HTTP_Client.Types.Proto_HTTP_2, St);
         HTTP_Client.Session.Begin_Request
           (Exch, Req, Empty_B, Out_Buf, Out_Len, St);

         declare
            Pos : Natural := 0;
         begin
            while Pos < Out_Len loop
               HTTP2_Webserver.POSIX.Write_Non_Blocking
                 (FD, Out_Buf (Pos + 1 .. Out_Len), Out_Len - Pos,
                  Sent, WBlock, IO_OK);
               exit when not IO_OK;
               Pos := Pos + Sent;
               if WBlock then
                  delay 0.005;
               end if;
            end loop;
         end;

         for Step in 1 .. 200 loop
            FDs (1) := (FD => FD, Events => HTTP2_Webserver.POSIX.POLLIN,
                        Revents => 0);
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, 1, 50, Ready, Poll_OK);
            if Poll_OK and then Ready > 0 then
               HTTP2_Webserver.POSIX.Read_Non_Blocking
                 (FD, Rx_Buf, Got, EOF_F, WBlock, IO_OK);
               exit when not IO_OK;
               if Got > 0 then
                  HTTP_Client.Session.Feed_Response
                    (Exch, Rx_Buf (1 .. Got), B_Buf, B_Len,
                     Out_Buf, Out_Len, St);
                  if Out_Len > 0 then
                     HTTP2_Webserver.POSIX.Write_Non_Blocking
                       (FD, Out_Buf (1 .. Out_Len), Out_Len,
                        Sent, WBlock, IO_OK);
                  end if;
                  if St = HTTP_Client.Types.Status_OK then
                     Status_Code :=
                       HTTP_Client.Session.Get_Response_Head
                         (Exch).Status_Code;
                     Body_Len := Natural'Min (B_Len, Body_Str'Length);
                     for I in 1 .. Body_Len loop
                        Body_Str (Body_Str'First + I - 1) :=
                          Character'Val (Natural (B_Buf (I)));
                     end loop;
                     exit;
                  elsif St /= HTTP_Client.Types.Status_Need_More_Data then
                     Ada.Text_IO.Put_Line
                       ("DEBUG H2C Feed_Response err: "
                        & HTTP_Client.Types.Client_Status'Image (St));
                     exit;
                  end if;
               end if;
               exit when EOF_F;
            end if;
         end loop;

         HTTP2_Webserver.POSIX.Close_FD (FD);
      end Do_H2C_GET;

      --  1. Unit-test Max_Steps_Per_Request + monotonic clock + dual-stack
      Steps   : HTTP2_Webserver.Workflow.Step_Count_Type := 0;
      Allowed : Boolean;
      T1, T2  : Interfaces.Integer_64;
      Addrs   : HTTP2_Webserver.POSIX.DNS_Address_List;
      Res_OK  : Boolean;

      PG_PID   : constant String := "/tmp/ada4m_ws_mockpg.pid";
      HTTP_PID : constant String := "/tmp/ada4m_ws_httpup.pid";
      Cfg      : Runtime_Config := Default_Runtime_Config;
      Routes   : Route_Table;
      Route_OK : Boolean;
      Srv_Port : constant Positive := 18_280;
      Code     : Natural;
      B_Str    : String (1 .. 128);
      B_Len    : Natural;
      RC       : Interfaces.C.int;

      task type Server_Task
        with Storage_Size => 8 * 1024 * 1024
      is
         entry Start;
      end Server_Task;

      task body Server_Task is
         Run_OK : Boolean;
         H      : constant Test_Workflow_Handlers.WF_Server.App_Handlers :=
           (On_Request      => Test_Workflow_Handlers.On_Request'Access,
            On_DB_Reply     => Test_Workflow_Handlers.On_DB_Reply'Access,
            On_HTTP_Reply   => Test_Workflow_Handlers.On_HTTP_Reply'Access,
            On_Stream_Chunk =>
              Test_Workflow_Handlers.On_Stream_Chunk'Access);
      begin
         accept Start;
         Test_Workflow_Handlers.WF_Server.Run
           (Cfg => Cfg, Routes => Routes, Handlers => H, OK => Run_OK);
         pragma Unreferenced (Run_OK);
      exception
         when E : others =>
            Ada.Text_IO.Put_Line
              ("SERVER_TASK EXCEPTION: "
               & Ada.Exceptions.Exception_Information (E));
      end Server_Task;

      Srv_Runner : Server_Task;
   begin
      --  1a. Step guard unit test
      for I in 1 .. HTTP2_Webserver.Workflow.Max_Steps_Per_Request loop
         HTTP2_Webserver.Workflow.Advance_Step
           (Steps, HTTP2_Webserver.Workflow.Action_Query_DB, Allowed);
         Check (Allowed, "step within Max_Steps_Per_Request allowed");
      end loop;
      HTTP2_Webserver.Workflow.Advance_Step
        (Steps, HTTP2_Webserver.Workflow.Action_Call_HTTP, Allowed);
      Check (not Allowed, "17th non-terminal step rejected");
      HTTP2_Webserver.Workflow.Advance_Step
        (Steps, HTTP2_Webserver.Workflow.Action_Respond, Allowed);
      Check (Allowed, "Action_Respond always allowed even at max steps");

      --  1b. Monotonic clock & dual-stack resolution
      T1 := HTTP2_Webserver.POSIX.Current_Monotonic_Seconds;
      T2 := HTTP2_Webserver.POSIX.Current_Monotonic_Seconds;
      Check (T1 >= 0 and then T2 >= T1, "monotonic clock non-decreasing");
      HTTP2_Webserver.POSIX.Resolve_Host ("::1", Addrs, Res_OK);
      Check (Res_OK and then Addrs.Count >= 1, "dual-stack resolves ::1");

      --  2. Live multi-step continuation E2E (DB->HTTP, HTTP->DB, loop->500)
      RC := Run_Cmd
        ("python3 tests/mock_pg_server.py 15432 >/dev/null 2>&1 & "
         & "echo $! > " & PG_PID);
      Check (RC = 0, "started mock PG wire server");
      RC := Run_Cmd
        ("python3 tests/outbound_test_server.py 18184 >/dev/null 2>&1 & "
         & "echo $! > " & HTTP_PID);
      Check (RC = 0, "started HTTP upstream server");
      delay 0.25;

      Test_Workflow_Handlers.HTTP_Upstream_Port := 18_184;
      Cfg.Host                := Make_Config_String ("127.0.0.1");
      Cfg.Port                := Srv_Port;
      Cfg.PG_Mode             := PG_TCP;
      Cfg.PG_Host             := Make_Config_String ("127.0.0.1");
      Cfg.PG_Port             := 15_432;
      Cfg.PG_Pool_Size        := 2;
      Cfg.Rate_Limit_Enabled  := False;
      Cfg.Shutdown_Timeout_Ms := 2_000;

      Build_Probe_Route_Table (Routes);
      Add_Route
        (Routes,
         Make_Route
           (Pattern     => "/db-then-http",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Test_Workflow_Handlers.Handler_DB_Then_HTTP,
            Auth_Policy => Public_Route_Policy),
         Route_OK);
      Check (Route_OK, "add /db-then-http");
      Add_Route
        (Routes,
         Make_Route
           (Pattern     => "/http-then-db",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Test_Workflow_Handlers.Handler_HTTP_Then_DB,
            Auth_Policy => Public_Route_Policy),
         Route_OK);
      Check (Route_OK, "add /http-then-db");
      Add_Route
        (Routes,
         Make_Route
           (Pattern     => "/infinite-loop",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Test_Workflow_Handlers.Handler_Infinite_Loop,
            Auth_Policy => Public_Route_Policy),
         Route_OK);
      Check (Route_OK, "add /infinite-loop");
      Add_Route
        (Routes,
         Make_Route
           (Pattern     => "/stream",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Test_Workflow_Handlers.Handler_Stream_Large,
            Auth_Policy => Public_Route_Policy),
         Route_OK);
      Check (Route_OK, "add /stream");
      Add_Route
        (Routes,
         Make_Route
           (Pattern     => "/trace-echo",
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Test_Workflow_Handlers.Handler_Trace_Echo,
            Auth_Policy => Public_Route_Policy),
         Route_OK);
      Check (Route_OK, "add /trace-echo");

      --  Block SIGTERM/SIGINT in main thread so C_Kill(getpid, SIGTERM) is
      --  delivered to Server_Task's signalfd for clean graceful shutdown.
      declare
         Mask_FD : HTTP2_Webserver.POSIX.FD_Type;
         Mask_OK : Boolean;
      begin
         HTTP2_Webserver.POSIX.Setup_Shutdown_Signal_FD (Mask_FD, Mask_OK);
         Check (Mask_OK, "masked SIGTERM in test thread");
         HTTP2_Webserver.POSIX.Close_FD (Mask_FD);
      end;

      Srv_Runner.Start;
      delay 0.35;

      --  2a. DB -> HTTP -> Respond
      Do_H2C_GET (Srv_Port, "/db-then-http", Code, B_Str, B_Len);
      Check (Code = 200 and then B_Str (1 .. B_Len) = "db+http-ok",
             "live DB -> HTTP -> Respond workflow succeeded");

      --  2b. HTTP -> DB -> Respond
      Do_H2C_GET (Srv_Port, "/http-then-db", Code, B_Str, B_Len);
      Check (Code = 200 and then B_Str (1 .. B_Len) = "http+db-ok",
             "live HTTP -> DB -> Respond workflow succeeded");

      --  2c. Repeat /db-then-http to verify Stream_Context was cleanly wiped
      Do_H2C_GET (Srv_Port, "/db-then-http", Code, B_Str, B_Len);
      Check (Code = 200 and then B_Str (1 .. B_Len) = "db+http-ok",
             "Stream_Context cleanly reset between requests");

      --  2d. Infinite loop hits Max_Steps_Per_Request -> 500
      Do_H2C_GET (Srv_Port, "/infinite-loop", Code, B_Str, B_Len);
      Check (Code = 500,
             "Max_Steps_Per_Request enforced with HTTP 500");

      --  2e. Streaming 128 KB multi-chunk DATA frames (with WINDOW_UPDATE)
      --      and W3C traceparent propagation (valid / invalid / missing)
      RC := Run_Cmd ("python3 tests/h2c_v5_verify.py 18280");
      if RC /= 0 then
         declare
            Kill_Err : constant Interfaces.C.int := C_Kill (C_Getpid, 15);
            pragma Unreferenced (Kill_Err);
         begin
            null;
         end;
      end if;
      Check (RC = 0,
             "live 128 KB streaming DATA + W3C traceparent propagation");

      --  Send SIGTERM to our own process (caught by signalfd in Server.Run)
      declare
         Kill_RC : constant Interfaces.C.int := C_Kill (C_Getpid, 15);
         pragma Unreferenced (Kill_RC);
      begin
         null;
      end;

      --  Clean up background mock servers
      declare
         Clean_RC : constant Interfaces.C.int := Run_Cmd
           ("for p in " & PG_PID & " " & HTTP_PID & "; do "
            & "if [ -f $p ]; then kill $(cat $p) >/dev/null 2>&1 || true; "
            & "rm -f $p; fi; done");
         pragma Unreferenced (Clean_RC);
      begin
         null;
      end;

      Ada.Text_IO.Put_Line ("PASS: Test_Workflow_And_Live_Continuations");
   end Test_Workflow_And_Live_Continuations;

   procedure Test_Workflow_Builders_And_Auth_Gate is
      use HTTP2_Webserver.Workflow;
      use Spark_Webserver_Verify;
      use type Verified_Auth_Gate.Gate_Outcome;

      Next      : Next_Action;
      Resp_Body : HTTP2.Types.Octet_Array (1 .. Max_JSON_Resp_Bytes) :=
        [others => 0];
      PG_Query  : PG_Wire.Types.Octet_Array (1 .. 64) := [others => 0];
      Out_Body  : HTTP2.Types.Octet_Array (1 .. 64) := [others => 0];
      PG_Bytes  : constant PG_Wire.Types.Octet_Array (1 .. 4) := [others => 0];
      Out_Req   : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Hdrs      : constant HTTP2.HPACK.Field_List :=
        HTTP2.HPACK.Empty_Field_List;
      Ctx       : Verify_Gate_Context;
      Outcome   : Verified_Auth_Gate.Gate_Outcome;
      DB_OK     : constant DB_Outcome :=
        (Succeeded      => True,
         In_Transaction => False,
         Tx_Failed      => False,
         HTTP_Status    => Status_200_OK,
         Error_Code     => [others => ' '],
         Error_Len      => 0);
      DB_Fail   : constant DB_Outcome :=
        (Succeeded      => False,
         In_Transaction => False,
         Tx_Failed      => False,
         HTTP_Status    => Status_503_Service_Unavailable,
         Error_Code     => ['p', 'o', 'o', 'l', others => ' '],
         Error_Len      => 4);
   begin
      Emit_DB_Query (42, 128, Next);
      Check (Next.Kind = Action_Query_DB and then Next.Query_Tag = 42
             and then Next.PG_Query_Len = 128,
             "Emit_DB_Query sets tag and length");

      Emit_Tx_Step (Action_Tx_Begin, 10, 99, Next);
      Check (Next.Kind = Action_Tx_Begin and then Next.Query_Tag = 10
             and then Next.PG_Query_Len = 0,
             "Emit_Tx_Step Begin zeroes PG_Query_Len");

      Emit_Tx_Step (Action_Tx_Query, 11, 64, Next);
      Check (Next.Kind = Action_Tx_Query and then Next.Query_Tag = 11
             and then Next.PG_Query_Len = 64,
             "Emit_Tx_Step Query keeps PG_Query_Len");

      Emit_Tx_Step (Action_Tx_Rollback, 12, 0, Next);
      Check (Next.Kind = Action_Tx_Rollback and then Next.Query_Tag = 12,
             "Emit_Tx_Step Rollback sets kind and tag");

      Out_Req.Port := 8_080;
      Emit_HTTP_JSON (55, Out_Req, 20, Force_HTTP_2, 3_000, Next);
      Check (Next.Kind = Action_Call_HTTP and then Next.Request_Tag = 55
             and then Next.Out_Body_Len = 20
             and then Next.Proto_Pref = Force_HTTP_2
             and then Next.Timeout_Ms = 3_000,
             "Emit_HTTP_JSON sets outbound HTTP fields");

      Emit_JSON_Response (Status_201_Created, Hdrs, 12, Next);
      Check (Next.Kind = Action_Respond
             and then Next.HTTP_Status = Status_201_Created
             and then Next.Resp_Body_Len = 12,
             "Emit_JSON_Response sets status and length");

      Emit_Error_Response (Status_403_Forbidden, "denied", False,
                           Next, Resp_Body);
      Check (Next.Kind = Action_Respond
             and then Next.HTTP_Status = Status_403_Forbidden
             and then Body_Contains (Resp_Body, Next.Resp_Body_Len, "denied"),
             "Emit_Error_Response builds JSON error");

      --  Auth_Gate: before_auth rejection stops before lookup or dispatch
      Ctx := (Reject_Before => True, Has_Cookie => True, others => False);
      Verify_Gate_Flow (Ctx, Hdrs, False, Outcome, Next, Resp_Body,
                        PG_Query, Out_Body);
      Check (Outcome = Verified_Auth_Gate.Gate_Rejected_Before_Auth
             and then Next.Kind = Action_Respond
             and then not Ctx.Dispatched,
             "Auth_Gate before_auth rejection");

      --  Auth_Gate: missing cookie fail-closes with 401
      Ctx := (Has_Cookie => False, others => False);
      Verify_Gate_Flow (Ctx, Hdrs, False, Outcome, Next, Resp_Body,
                        PG_Query, Out_Body);
      Check (Outcome = Verified_Auth_Gate.Gate_Rejected_Auth
             and then Next.Kind = Action_Respond
             and then Next.HTTP_Status = Status_401_Unauthorized
             and then not Ctx.Dispatched,
             "Auth_Gate missing cookie -> 401");

      --  Auth_Gate: cookie present -> pending DB lookup -> DB error -> 503
      Ctx := (Has_Cookie => True, Session_OK => True, others => False);
      Verify_Gate_Flow (Ctx, Hdrs, False, Outcome, Next, Resp_Body,
                        PG_Query, Out_Body);
      Check (Outcome = Verified_Auth_Gate.Gate_Pending_Session_Lookup
             and then Next.Kind = Action_Query_DB
             and then Next.Query_Tag = Verify_Session_Lookup_Tag,
             "Auth_Gate emits session lookup DB query");

      Verified_Auth_Gate.Complete_Session_Lookup
        (Ctx, DB_Fail, PG_Bytes, False, Outcome, Next, Resp_Body,
         PG_Query, Out_Body);
      Check (Outcome = Verified_Auth_Gate.Gate_DB_Error
             and then Next.Kind = Action_Respond
             and then Next.HTTP_Status = Status_503_Service_Unavailable
             and then not Ctx.Dispatched,
             "Auth_Gate DB failure -> 503");

      --  Auth_Gate: valid session -> Authorized -> dispatches protected DB
      Verified_Auth_Gate.Complete_Session_Lookup
        (Ctx, DB_OK, PG_Bytes, False, Outcome, Next, Resp_Body,
         PG_Query, Out_Body);
      Check (Outcome = Verified_Auth_Gate.Gate_Authorized
             and then Next.Kind = Action_Query_DB
             and then Next.Query_Tag = Verify_Protected_DB_Tag
             and then Ctx.Authorized and then Ctx.Dispatched,
             "Auth_Gate valid session -> authorized dispatch");

      Ada.Text_IO.Put_Line ("PASS: Test_Workflow_Builders_And_Auth_Gate");
   end Test_Workflow_Builders_And_Auth_Gate;

   procedure Test_DNS_Local_Unit;
   procedure Test_Hardened_Outbound_DNS;
   procedure Test_PG_Driver_Non_Blocking_DNS;

   procedure Test_DNS_Local_Unit is
      use DNS_Resolver.Types;
      use HTTP2_Webserver.DNS_Local;

      NS      : Nameserver_Entry;
      NS_List : Nameserver_List := Empty_Nameserver_List;
      Found   : Boolean;
      Domains : Search_Domain_List := Empty_Search_Domain_List;
      Matched : Boolean;
      Cands   : Candidate_Name_List;
      V6_Resp : Decoded_Response := Empty_Response;
      V4_Resp : Decoded_Response := Empty_Response;
      Merged  : Merged_Endpoint_List;
   begin
      --  Multi-nameserver parsing (IPv4 + IPv6 + dedup)
      Parse_Resolv_Conf_Nameserver ("  nameserver 1.1.1.1 # cf", NS, Found);
      Check (Found and then not NS.Is_IPv6
             and then NS.IPv4 = [1, 1, 1, 1],
             "parse IPv4 nameserver");
      Append_Nameserver (NS_List, NS);
      Append_Nameserver (NS_List, NS);
      Check (NS_List.Count = 1, "duplicate nameserver deduplicated");

      Parse_Resolv_Conf_Nameserver ("nameserver 2001:4860:4860::8888",
                                    NS, Found);
      Check (Found and then NS.Is_IPv6
             and then NS.IPv6 (1) = 16#20# and then NS.IPv6 (16) = 16#88#,
             "parse IPv6 nameserver");
      Append_Nameserver (NS_List, NS);
      Check (NS_List.Count = 2, "IPv4 + IPv6 nameservers stored");

      --  search / domain directive parsing
      Parse_Resolv_Conf_Search_Line
        ("search svc.local corp.internal # comment", Domains, Matched);
      Check (Matched and then Domains.Count = 2,
             "parse two search domains");
      Check (Domains.Items (1).Data (1 .. Domains.Items (1).Length) =
               "svc.local",
             "first search domain matches");
      Check (Domains.Items (2).Data (1 .. Domains.Items (2).Length) =
               "corp.internal",
             "second search domain matches");

      --  ndots:1 candidate ordering
      Build_Search_Candidates ("pg", Domains, Cands);
      Check (Cands.Count = 3, "bare host yields 3 candidates");
      Check (Cands.Items (1).Data (1 .. Cands.Items (1).Length) =
               "pg.svc.local",
             "bare host tries first search domain first");
      Check (Cands.Items (3).Data (1 .. Cands.Items (3).Length) = "pg",
             "bare host tries unqualified name last");

      Build_Search_Candidates ("api.v1", Domains, Cands);
      Check (Cands.Count = 3, "dotted host yields 3 candidates");
      Check (Cands.Items (1).Data (1 .. Cands.Items (1).Length) = "api.v1",
             "dotted host tries bare name first");

      Build_Search_Candidates ("example.com.", Domains, Cands);
      Check (Cands.Count = 1
             and then Cands.Items (1).Data (1 .. Cands.Items (1).Length) =
               "example.com.",
             "FQDN with trailing dot skips search domains");

      --  domain directive replaces prior search list
      Parse_Resolv_Conf_Search_Line ("domain override.local",
                                     Domains, Matched);
      Check (Matched and then Domains.Count = 1
             and then Domains.Items (1).Data (1 .. Domains.Items (1).Length) =
               "override.local",
             "domain directive replaces prior search domains");

      --  Happy Eyeballs interleaving (v6, v4, v6, v4) + Min_TTL
      V6_Resp.Answer_Count := 2;
      V6_Resp.Answers (1) :=
        (Kind => Addr_IPv6, TTL => 60, IPv4 => Zero_IPv4,
         IPv6 => [16 => 1, others => 0]);
      V6_Resp.Answers (2) :=
        (Kind => Addr_IPv6, TTL => 20, IPv4 => Zero_IPv4,
         IPv6 => [16 => 2, others => 0]);
      V4_Resp.Answer_Count := 2;
      V4_Resp.Answers (1) :=
        (Kind => Addr_IPv4, TTL => 45, IPv4 => [127, 0, 0, 1],
         IPv6 => Zero_IPv6);
      V4_Resp.Answers (2) :=
        (Kind => Addr_IPv4, TTL => 15, IPv4 => [127, 0, 0, 2],
         IPv6 => Zero_IPv6);

      Merge_Happy_Eyeballs (V6_Resp, True, V4_Resp, True, Merged);
      Check (Merged.Count = 4 and then Merged.Has_Min_TTL
             and then Merged.Min_TTL = 15,
             "Happy Eyeballs merges 4 endpoints with Min_TTL=15");
      Check (Merged.Items (1).Kind = Addr_IPv6
             and then Merged.Items (2).Kind = Addr_IPv4
             and then Merged.Items (3).Kind = Addr_IPv6
             and then Merged.Items (4).Kind = Addr_IPv4,
             "Happy Eyeballs alternates IPv6 then IPv4");

      Ada.Text_IO.Put_Line ("PASS: Test_DNS_Local_Unit");
   end Test_DNS_Local_Unit;

   procedure Test_Hardened_Outbound_DNS is
      use type Interfaces.C.int;
      use type HTTP_Client.Types.Client_Status;

      function C_System (Cmd : Interfaces.C.Strings.chars_ptr)
        return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "system";

      function Run_Cmd (Cmd : String) return Interfaces.C.int;

      function Run_Cmd (Cmd : String) return Interfaces.C.int is
         S  : Interfaces.C.Strings.chars_ptr :=
           Interfaces.C.Strings.New_String (Cmd);
         RC : Interfaces.C.int;
      begin
         RC := C_System (S);
         Interfaces.C.Strings.Free (S);
         return RC;
      end Run_Cmd;

      HTTP_PID : constant String := "/tmp/ada4m_dns_http.pid";
      NS1_PID  : constant String := "/tmp/ada4m_dns_ns1.pid";
      NS2_PID  : constant String := "/tmp/ada4m_dns_ns2.pid";
      Drv      : HTTP2_Webserver.HTTP_Client_Driver.Driver_Access;
      NS_List  : HTTP2_Webserver.DNS_Local.Nameserver_List :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver_List;
      NS1      : HTTP2_Webserver.DNS_Local.Nameserver_Entry :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver;
      NS2      : HTTP2_Webserver.DNS_Local.Nameserver_Entry :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver;
      Domains  : HTTP2_Webserver.DNS_Local.Search_Domain_List :=
        HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List;
      Matched  : Boolean;
      Req      : HTTP_Client.Types.Request_Spec;
      Empty_B  : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
      St       : HTTP_Client.Types.Client_Status;
      Acc      : Boolean;
      FDs      : HTTP2_Webserver.POSIX.Poll_FD_Array (1 .. 32);
      Map_Idx  : HTTP2.Types.Octet_Array (1 .. 32);
      Count    : Natural;
      First    : Natural;
      Last     : Natural;
      Ready    : Integer;
      Poll_OK  : Boolean;
      Found    : Boolean;
      Reply    : HTTP2_Webserver.HTTP_Client_Driver.Completed_HTTP_Reply;
      Got_1    : Boolean := False;
      Got_2    : Boolean := False;
      RC       : Interfaces.C.int;
   begin
      RC := Run_Cmd
        ("python3 tests/outbound_test_server.py 18184 >/dev/null 2>&1 & "
         & "echo $! > " & HTTP_PID & "; "
         & "python3 tests/mock_dns_server.py 18531 servfail >/dev/null 2>&1 & "
         & "echo $! > " & NS1_PID & "; "
         & "python3 tests/mock_dns_server.py 18532 normal >/dev/null 2>&1 & "
         & "echo $! > " & NS2_PID);
      Check (RC = 0, "started mock HTTP + dual DNS servers");
      delay 0.30;

      HTTP2_Webserver.HTTP_Client_Driver.Initialize
        (Drv, DNS_TTL_Seconds => 60);

      --  NS1 returns SERVFAIL -> must fail over to NS2; search=svc.local
      NS1.IPv4 := [127, 0, 0, 1];
      NS1.Port := 18_531;
      NS2.IPv4 := [127, 0, 0, 1];
      NS2.Port := 18_532;
      HTTP2_Webserver.DNS_Local.Append_Nameserver (NS_List, NS1);
      HTTP2_Webserver.DNS_Local.Append_Nameserver (NS_List, NS2);
      HTTP2_Webserver.DNS_Local.Parse_Resolv_Conf_Search_Line
        ("search svc.local", Domains, Matched);
      Check (Matched, "parsed test search domain");
      HTTP2_Webserver.HTTP_Client_Driver.Set_DNS_Config
        (Drv, NS_List, Domains);

      --  1) Bare host "api" -> NS1 SERVFAIL -> NS2 "api.svc.local" -> 200 OK
      Req := HTTP_Client.Types.Empty_Request;
      HTTP_Client.Types.Make_Host ("api", Req.Host, St);
      Check (St = HTTP_Client.Types.Status_OK, "make api host");
      HTTP_Client.Types.Make_Target ("/fast", Req.Target, St);
      Check (St = HTTP_Client.Types.Status_OK, "make api target");
      Req.Port := 18_184;
      HTTP2_Webserver.HTTP_Client_Driver.Submit_Request
        (Drv, 1, 1, 301, False, Req, Empty_B, 0,
         Timeout_Ms => 4_000, Accepted => Acc);
      Check (Acc, "submitted search+failover DNS HTTP request");

      --  2) Dual-stack "dual.test" -> AAAA (::1, refused) + A (127.0.0.1)
      --     Happy Eyeballs connects IPv4 fallback -> 200 OK
      Req := HTTP_Client.Types.Empty_Request;
      HTTP_Client.Types.Make_Host ("dual.test", Req.Host, St);
      Check (St = HTTP_Client.Types.Status_OK, "make dual.test host");
      HTTP_Client.Types.Make_Target ("/fast", Req.Target, St);
      Check (St = HTTP_Client.Types.Status_OK, "make dual.test target");
      Req.Port := 18_184;
      HTTP2_Webserver.HTTP_Client_Driver.Submit_Request
        (Drv, 1, 3, 302, False, Req, Empty_B, 0,
         Timeout_Ms => 4_000, Accepted => Acc);
      Check (Acc, "submitted A+AAAA Happy Eyeballs HTTP request");

      for Tick in 1 .. 100 loop
         exit when Got_1 and then Got_2;
         Count := 0;
         HTTP2_Webserver.HTTP_Client_Driver.Append_Poll_FDs
           (Drv, FDs, Count, Map_Idx, First, Last);
         if Count > 0 then
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, Count, 50, Ready, Poll_OK);
            Check (Poll_OK, "poll hardened DNS fds");
            if Ready > 0 and then Last >= First then
               HTTP2_Webserver.HTTP_Client_Driver.Step
                 (Drv, FDs, First, Last, Map_Idx);
            end if;
         end if;
         HTTP2_Webserver.HTTP_Client_Driver.Check_Timeouts (Drv);

         loop
            HTTP2_Webserver.HTTP_Client_Driver.Take_Completed_Reply
              (Drv, Found, Reply);
            exit when not Found;
            if Reply.Request_Tag = 301 then
               Got_1 := Reply.Outcome.Succeeded
                 and then Reply.Outcome.Resp_Head.Status_Code = 200;
            elsif Reply.Request_Tag = 302 then
               Got_2 := Reply.Outcome.Succeeded
                 and then Reply.Outcome.Resp_Head.Status_Code = 200;
            end if;
         end loop;
      end loop;

      Check (Got_1, "multi-NS failover + search domain succeeded");
      Check (Got_2, "parallel A+AAAA Happy Eyeballs fallback succeeded");

      HTTP2_Webserver.HTTP_Client_Driver.Shutdown_And_Close_All (Drv);
      RC := Run_Cmd
        ("for p in " & HTTP_PID & " " & NS1_PID & " " & NS2_PID & "; do "
         & "if [ -f $p ]; then kill $(cat $p) >/dev/null 2>&1 || true; "
         & "rm -f $p; fi; done");
      pragma Unreferenced (RC);

      Ada.Text_IO.Put_Line ("PASS: Test_Hardened_Outbound_DNS");
   end Test_Hardened_Outbound_DNS;

   procedure Test_PG_Driver_Non_Blocking_DNS is
      use type Interfaces.C.int;

      function C_System (Cmd : Interfaces.C.Strings.chars_ptr)
        return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "system";

      function Run_Cmd (Cmd : String) return Interfaces.C.int;

      function Run_Cmd (Cmd : String) return Interfaces.C.int is
         S  : Interfaces.C.Strings.chars_ptr :=
           Interfaces.C.Strings.New_String (Cmd);
         RC : Interfaces.C.int;
      begin
         RC := C_System (S);
         Interfaces.C.Strings.Free (S);
         return RC;
      end Run_Cmd;

      PG_PID  : constant String := "/tmp/ada4m_pg_dns_pg.pid";
      NS_PID  : constant String := "/tmp/ada4m_pg_dns_ns.pid";
      Cfg     : Runtime_Config := Default_Runtime_Config;
      Drv     : HTTP2_Webserver.PG_Driver.Driver_Access;
      NS_List : HTTP2_Webserver.DNS_Local.Nameserver_List :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver_List;
      NS      : HTTP2_Webserver.DNS_Local.Nameserver_Entry :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver;
      Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List :=
        HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List;
      Matched : Boolean;
      FDs     : HTTP2_Webserver.POSIX.Poll_FD_Array (1 .. 32);
      Map_Idx : HTTP2.Types.Octet_Array (1 .. 32);
      Count   : Natural;
      First   : Natural;
      Last    : Natural;
      Ready   : Integer;
      Poll_OK : Boolean;
      RC      : Interfaces.C.int;
      Became_Ready : Boolean := False;
   begin
      RC := Run_Cmd
        ("python3 tests/mock_pg_server.py 18432 >/dev/null 2>&1 & "
         & "echo $! > " & PG_PID & "; "
         & "python3 tests/mock_dns_server.py 18533 normal >/dev/null 2>&1 & "
         & "echo $! > " & NS_PID);
      Check (RC = 0, "started mock PG + mock DNS servers");
      delay 0.30;

      --  1) Unresolvable PG host stays non-blocking & Not_Ready (503)
      Cfg.PG_Mode      := PG_TCP;
      Cfg.PG_Host      := Make_Config_String ("missing-pg.invalid");
      Cfg.PG_Port      := 18_432;
      Cfg.PG_Pool_Size := 1;
      HTTP2_Webserver.PG_Driver.Initialize (Drv, Cfg);
      NS.IPv4 := [127, 0, 0, 1];
      NS.Port := 18_533;
      HTTP2_Webserver.DNS_Local.Append_Nameserver (NS_List, NS);
      HTTP2_Webserver.PG_Driver.Set_DNS_Config
        (Drv, NS_List, HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List);
      for Tick in 1 .. 10 loop
         HTTP2_Webserver.PG_Driver.Maintain_Connections (Drv);
         Count := 0;
         HTTP2_Webserver.PG_Driver.Append_Poll_FDs
           (Drv, FDs, Count, Map_Idx, First, Last);
         if Count > 0 then
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, Count, 30, Ready, Poll_OK);
            if Poll_OK and then Ready > 0 and then Last >= First then
               HTTP2_Webserver.PG_Driver.Step
                 (Drv, FDs, First, Last, Map_Idx);
            end if;
         end if;
      end loop;
      Check (not Is_Ready
               (HTTP2_Webserver.PG_Driver.Readiness (Drv, False, 0, 32)),
             "unresolvable PG host keeps readiness at 503 Not_Ready");
      HTTP2_Webserver.PG_Driver.Shutdown_And_Close_All (Drv);

      --  2) Bare PG host "pgdb" with search "db.local" resolves non-blockingly
      --     via UDP DNS -> connects TCP -> reaches Ready
      Cfg.PG_Host := Make_Config_String ("pgdb");
      HTTP2_Webserver.PG_Driver.Initialize (Drv, Cfg);
      HTTP2_Webserver.DNS_Local.Parse_Resolv_Conf_Search_Line
        ("search db.local", Domains, Matched);
      Check (Matched, "parsed pg search domain");
      HTTP2_Webserver.PG_Driver.Set_DNS_Config (Drv, NS_List, Domains);

      for Tick in 1 .. 80 loop
         HTTP2_Webserver.PG_Driver.Maintain_Connections (Drv);
         if Is_Ready (HTTP2_Webserver.PG_Driver.Readiness (Drv, False, 0, 32))
         then
            Became_Ready := True;
            exit;
         end if;
         Count := 0;
         HTTP2_Webserver.PG_Driver.Append_Poll_FDs
           (Drv, FDs, Count, Map_Idx, First, Last);
         if Count > 0 then
            HTTP2_Webserver.POSIX.Poll_FDs (FDs, Count, 30, Ready, Poll_OK);
            Check (Poll_OK, "poll PG_Driver non-blocking DNS fds");
            if Ready > 0 and then Last >= First then
               HTTP2_Webserver.PG_Driver.Step
                 (Drv, FDs, First, Last, Map_Idx);
            end if;
         else
            delay 0.02;
         end if;
      end loop;

      Check (Became_Ready,
             "PG_Driver resolved pgdb.db.local non-blockingly and connected");

      HTTP2_Webserver.PG_Driver.Shutdown_And_Close_All (Drv);
      RC := Run_Cmd
        ("for p in " & PG_PID & " " & NS_PID & "; do "
         & "if [ -f $p ]; then kill $(cat $p) >/dev/null 2>&1 || true; "
         & "rm -f $p; fi; done");
      pragma Unreferenced (RC);

      Ada.Text_IO.Put_Line ("PASS: Test_PG_Driver_Non_Blocking_DNS");
   end Test_PG_Driver_Non_Blocking_DNS;

   procedure Test_Traceparent_And_Streaming_Unit;

   procedure Test_Traceparent_And_Streaming_Unit is
      use HTTP2_Webserver.Traceparent;
      use HTTP2_Webserver.Workflow;

      Valid_TP : constant String :=
        "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";
      Ctx      : Trace_Context;
      Child    : Trace_Context;
      OK       : Boolean;
      Formatted : Traceparent_String;
      T_Hex    : Trace_ID_Hex;
      S_Hex    : Span_ID_Hex;
      Zero_T   : constant Trace_ID_Bytes := [others => 0];
      Zero_S   : constant Span_ID_Bytes  := [others => 0];
      New_S    : constant Span_ID_Bytes  :=
        [16#11#, 16#22#, 16#33#, 16#44#, 16#55#, 16#66#, 16#77#, 16#88#];
      Req      : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Fields   : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Meta     : Request_Metadata;
      Log_Ent  : HTTP2_Webserver.Logger.Access_Log_Entry;
      Log_Buf  : HTTP2_Webserver.Logger.Log_Buffer;
      Log_Len  : Natural;
      Next     : Next_Action;
      Steps    : Step_Count_Type := Max_Steps_Per_Request;
      Allowed  : Boolean;

      function Contains_Substr (Hay, Needle : String) return Boolean;
      function Contains_Substr (Hay, Needle : String) return Boolean is
      begin
         if Needle'Length = 0 or else Needle'Length > Hay'Length then
            return False;
         end if;
         for I in Hay'First .. Hay'Last - Needle'Length + 1 loop
            if Hay (I .. I + Needle'Length - 1) = Needle then
               return True;
            end if;
         end loop;
         return False;
      end Contains_Substr;
   begin
      --  Valid W3C traceparent parse & canonical round-trip
      Parse_String (Valid_TP, Ctx, OK);
      Check (OK and then Is_Valid_Context (Ctx), "parse valid traceparent");
      Check (Ctx.Flags = 16#01#, "traceparent flags = 01");
      Format (Ctx, Formatted);
      Check (Formatted = Valid_TP, "format round-trip matches input");
      Format_Trace_ID (Ctx, T_Hex);
      Format_Span_ID (Ctx, S_Hex);
      Check (T_Hex = "4bf92f3577b34da6a3ce929d0e0e4736", "Format_Trace_ID");
      Check (S_Hex = "00f067aa0ba902b7", "Format_Span_ID");

      --  Reject version ff, unsupported version 01, uppercase hex,
      --  all-zero trace-id, all-zero parent-id, wrong delimiters, wrong len
      Parse_String
        ("ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01", Ctx, OK);
      Check (not OK and then not Ctx.Valid, "reject version ff");

      Parse_String
        ("01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01", Ctx, OK);
      Check (not OK, "reject unsupported version 01");

      Parse_String
        ("00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01", Ctx, OK);
      Check (not OK, "reject uppercase hex");

      Parse_String
        ("00-00000000000000000000000000000000-00f067aa0ba902b7-01", Ctx, OK);
      Check (not OK, "reject all-zero trace-id");

      Parse_String
        ("00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01", Ctx, OK);
      Check (not OK, "reject all-zero parent-id");

      Parse_String
        ("00_4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01", Ctx, OK);
      Check (not OK, "reject wrong delimiter");

      Parse_String ("00-short", Ctx, OK);
      Check (not OK, "reject short traceparent");

      --  Make_Root guards against all-zero entropy
      Make_Root (Zero_T, Zero_S, Flag_Sampled, Ctx);
      Check (Is_Valid_Context (Ctx), "Make_Root guarantees non-zero IDs");

      --  Make_Child preserves trace-id and flags while updating span-id
      Parse_String (Valid_TP, Ctx, OK);
      Check (OK, "re-parse valid traceparent");
      Make_Child (Ctx, New_S, Child);
      Check (Is_Valid_Context (Child)
             and then Child.Flags = Ctx.Flags,
             "Make_Child valid and preserves flags");
      Format (Child, Formatted);
      Check (Formatted =
               "00-4bf92f3577b34da6a3ce929d0e0e4736-1122334455667788-01",
             "Make_Child preserves trace-id and replaces span-id");

      --  Inject_Header inserts once and does not duplicate
      Inject_Header (Req, Child, OK);
      Check (OK and then HTTP_Client.Types.Has_Header
               (Req.Headers, "traceparent")
             and then Req.Headers.Count = 1,
             "Inject_Header adds traceparent");
      Inject_Header (Req, Ctx, OK);
      Check (OK and then Req.Headers.Count = 1,
             "Inject_Header does not duplicate existing traceparent");

      --  App.Extract_Request_Metadata parses valid and ignores invalid
      HTTP2.HPACK.Append_Field_String (Fields, ":method", "GET");
      HTTP2.HPACK.Append_Field_String (Fields, ":path", "/items");
      HTTP2.HPACK.Append_Field_String (Fields, "traceparent", Valid_TP);
      Extract_Request_Metadata (Fields, Meta);
      Check (Meta.Has_Traceparent
             and then Is_Valid_Context (Meta.Traceparent_Ctx),
             "Extract_Request_Metadata parses valid traceparent");

      Fields := HTTP2.HPACK.Empty_Field_List;
      HTTP2.HPACK.Append_Field_String (Fields, "traceparent", "ff-invalid");
      Extract_Request_Metadata (Fields, Meta);
      Check (not Meta.Has_Traceparent,
             "Extract_Request_Metadata ignores invalid traceparent");

      --  Logger emits trace_id & span_id alongside request_id and trace
      Log_Ent.Severity       := HTTP2_Webserver.Logger.Severity_INFO;
      Log_Ent.Method (1 .. 3) := "GET";
      Log_Ent.Method_Len     := 3;
      Log_Ent.Path (1 .. 2)  := "/x";
      Log_Ent.Path_Len       := 2;
      Log_Ent.Status         := 200;
      Log_Ent.Has_Request_ID := True;
      Log_Ent.Request_ID (1 .. 3) := "r-1";
      Log_Ent.Request_ID_Len := 3;
      Log_Ent.Has_Trace      := True;
      Log_Ent.Trace (1 .. 3) := "c-1";
      Log_Ent.Trace_Len      := 3;
      Log_Ent.Has_Trace_ID   := True;
      Log_Ent.Trace_ID       := "4bf92f3577b34da6a3ce929d0e0e4736";
      Log_Ent.Has_Span_ID    := True;
      Log_Ent.Span_ID        := "00f067aa0ba902b7";
      HTTP2_Webserver.Logger.Format_Access_Log (Log_Ent, Log_Buf, Log_Len);
      Check (Contains_Substr (Log_Buf (1 .. Log_Len),
               """trace_id"":""4bf92f3577b34da6a3ce929d0e0e4736""")
             and then Contains_Substr (Log_Buf (1 .. Log_Len),
               """span_id"":""00f067aa0ba902b7""")
             and then Contains_Substr (Log_Buf (1 .. Log_Len),
               """request_id"":""r-1""")
             and then Contains_Substr (Log_Buf (1 .. Log_Len),
               """trace"":""c-1"""),
             "access log includes trace_id and span_id alongside legacy");

      --  Workflow streaming builder, step guard, and flow-control chunk sizer
      Emit_Stream_Response (Status_200_OK, Fields, 42, Next);
      Check (Next.Kind = Action_Stream_Response
             and then Next.Stream_Tag = 42
             and then Next.Resp_Body_Len = 0,
             "Emit_Stream_Response sets fields");

      Advance_Step (Steps, Action_Stream_Response, Allowed);
      Check (Allowed and then Steps = Max_Steps_Per_Request,
             "Action_Stream_Response allowed even at Max_Steps_Per_Request");

      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 65_535, 65_535, 32_768)
             = 16_384,
             "chunk sizer returns full buffer when windows allow");
      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 4_096, 65_535, 32_768)
             = 4_096,
             "chunk sizer respects Conn_Send_Window");
      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 65_535, 2_048, 32_768)
             = 2_048,
             "chunk sizer respects Stream_Send_Window");
      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 65_535, 0, 32_768) = 0,
             "chunk sizer returns 0 on exhausted Stream_Send_Window");
      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 65_535, 65_535, 9) = 0,
             "chunk sizer returns 0 when Outbound_Space <= 9");
      Check (Compute_Stream_Chunk_Size (16_384, 16_384, 65_535, 65_535, 1_009)
             = 1_000,
             "chunk sizer reserves 9-byte DATA frame header");

      Ada.Text_IO.Put_Line ("PASS: Test_Traceparent_And_Streaming_Unit");
   end Test_Traceparent_And_Streaming_Unit;

begin
   Test_Config;
   Test_App_Unit;
   Test_Session_Integration;
   Test_Rate_Limit_Helpers;
   Test_Logger;
   Test_Outer_Bookends_And_Pipeline;
   Test_Non_Blocking_Outbound_HTTP;
   Test_Workflow_And_Live_Continuations;
   Test_Workflow_Builders_And_Auth_Gate;
   Test_Traceparent_And_Streaming_Unit;
   Test_DNS_Local_Unit;
   Test_Hardened_Outbound_DNS;
   Test_PG_Driver_Non_Blocking_DNS;
   Ada.Text_IO.Put_Line ("ALL TESTS PASSED");
end Test_HTTP2_Webserver;
