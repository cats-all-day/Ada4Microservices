--  SPARK Gold implementation of Enrichment_Callbacks (SPARK_Mode => On).

with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with Enrichment_Handlers;

package body Enrichment_Callbacks
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use type HTTP2_Router.Types.HTTP_Method;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String
   is
      S : String (1 .. P.Length) := [others => ' '];
   begin
      for I in 1 .. P.Length loop
         S (I) := Character'Val (P.Data (I));
      end loop;
      return S;
   end Path_To_String;

   procedure On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "enrichment_bookend_enter",
         Path_To_String (Req.Path));
      Decision := Pass_Through_Decision;
   end On_Request_Enter;

   procedure On_Response_Emit (Resp : Bookend_Response_Info) is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "enrichment_bookend_exit",
         Path_To_String (Resp.Path)
         & " status="
         & HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status));
   end On_Response_Emit;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Enrichment_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Req_Headers, Req_Trace, Req_Tracestate, Ctx, PG_Query, Out_Body);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Hdrs      : HTTP2.HPACK.Field_List;
      Body_Len  : Natural;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];
      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
         return;
      end if;

      if Match.Handler = Enrichment_Handlers.Handler_Internal_Enrich then
         Enrichment_Handlers.Handle_Enrich_Request
           (Head, Request_Body, Body_Overflowed,
            Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      else
         Emit_Error_Response
           (HTTP2_Router.Types.Status_404_Not_Found,
            "not_found", Head_Only, Next, Resp_Body);
      end if;
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Enrichment_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Query_Tag, Outcome, PG_Bytes, Ctx, PG_Query, Out_Body);
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];
      if Resp_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_handler_unconfigured", Head_Only, Next, Resp_Body);
      end if;
   end On_DB_Reply;

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Enrichment_Context;
      Next          : out Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Request_Tag, Outcome, Upstream_Body, Ctx, PG_Query, Out_Body);
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];
      if Resp_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "http_handler_unconfigured", Head_Only, Next, Resp_Body);
      end if;
   end On_HTTP_Reply;

   procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Enrichment_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean)
   is
      pragma Unreferenced (Stream_Tag, Ctx);
   begin
      Chunk_Buf := [others => 0];
      Chunk_Len := 0;
      Done      := True;
   end On_Stream_Chunk;

   procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Enrichment_Context;
      Abort_Stream : out Boolean)
   is
      pragma Unreferenced (Match, Head, Req_Headers, Chunk, Is_Final, Ctx);
   begin
      Abort_Stream := False;
   end On_Request_Chunk;

end Enrichment_Callbacks;
