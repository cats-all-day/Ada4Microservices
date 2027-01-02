--  SPARK Gold implementation of E2E_Callbacks (SPARK_Mode => On).

with PG_Data.Types;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with E2E_Handlers;

package body E2E_Callbacks
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Workflow;
   use type Interfaces.Unsigned_32;
   use type HTTP2_Router.Types.HTTP_Method;
   use type PG_Data.Types.Data_Status;

   Tag_DB_Ping : constant Interfaces.Unsigned_32 := 1;
   Tag_DB_Echo : constant Interfaces.Unsigned_32 := 2;

   procedure On_Response_Emit
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info)
   is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "e2e_response_emit",
         HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status));
   end On_Response_Emit;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out E2E_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Req_Headers, Req_Trace, Req_Tracestate, Ctx, Out_Body);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      D_Stat    : PG_Data.Types.Data_Status;
      Q_Len     : PG_Wire.Types.Byte_Count;
      Hdrs      : HTTP2.HPACK.Field_List;
      Body_Len  : Natural;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Ready_DB  : Boolean;
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];

      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes
        or else PG_Query'Length < 256
      then
         return;
      end if;

      if Match.Handler = E2E_Handlers.Handler_DB_Ping then
         E2E_Handlers.Encode_DB_Ping_Query (PG_Query, Q_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Emit_DB_Query (Tag_DB_Ping, Q_Len, Next);
         else
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
         end if;
      elsif Match.Handler = E2E_Handlers.Handler_DB_Echo then
         E2E_Handlers.Prepare_DB_Echo_Query
           (Head, Request_Body, Body_Overflowed,
            PG_Query, Q_Len, Ready_DB,
            Hdrs, Resp_Body, Body_Len, Status);
         if Ready_DB then
            Emit_DB_Query (Tag_DB_Echo, Q_Len, Next);
         else
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end if;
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
      Ctx       : in out E2E_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Ctx, PG_Query, Out_Body);
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];

      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes then
         return;
      end if;

      if not Outcome.Succeeded then
         declare
            Err_Len : constant Natural :=
              Natural'Min (Outcome.Error_Len, Outcome.Error_Code'Length);
         begin
            Emit_Error_Response
              (Outcome.HTTP_Status,
               Outcome.Error_Code (1 .. Err_Len),
               Head_Only, Next, Resp_Body);
         end;
         return;
      end if;

      if Query_Tag = Tag_DB_Ping then
         E2E_Handlers.Decode_DB_Ping_Response
           (PG_Bytes, Head_Only, Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      elsif Query_Tag = Tag_DB_Echo then
         E2E_Handlers.Decode_DB_Echo_Response
           (PG_Bytes, Head_Only, Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      else
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_query_tag", Head_Only, Next, Resp_Body);
      end if;
   end On_DB_Reply;

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out E2E_Context;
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
      Ctx        : in out E2E_Context;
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
      Ctx          : in out E2E_Context;
      Abort_Stream : out Boolean)
   is
      pragma Unreferenced (Match, Head, Req_Headers, Chunk, Is_Final, Ctx);
   begin
      Abort_Stream := False;
   end On_Request_Chunk;

end E2E_Callbacks;
