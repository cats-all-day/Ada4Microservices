--  SPARK Gold generic non-blocking Linux poll(2) outer runtime driving
--  HTTP2.Connection, HTTP2_Router, unified continuation-based multi-step
--  workflows (Respond / Query_DB / Call_HTTP / Stream_Response) with bounded
--  per-stream Stream_Context, Max_Steps_Per_Request guard, configurable
--  global outer bookends, PG_Driver, HTTP_Client_Driver, and SIGTERM
--  graceful drain (SPARK_Mode => On).

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.Workflow;

generic
   type Stream_Context is private;
   Empty_Context            : Stream_Context;
   Enable_Inbound_Streaming : Boolean := False;

   with procedure On_Request_Enter
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision)
     is HTTP2_Webserver.Bookends.Noop_On_Request_Enter;

   with procedure On_Response_Emit
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info)
     is HTTP2_Webserver.Bookends.Noop_On_Response_Emit;

   with procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Stream_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   with procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Stream_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   with procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Stream_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   with procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   with procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Stream_Context;
      Abort_Stream : out Boolean);
package HTTP2_Webserver.Server
  with SPARK_Mode => On
is
   --  Hands control to the HTTP/2 + PostgreSQL + outbound HTTP event loop
   --  using the caller's configuration, route table, unified continuation
   --  handlers, and outer bookends.
   procedure Run
     (Cfg    : HTTP2_Webserver.Config.Runtime_Config;
      Routes : HTTP2_Router.Dispatch.Route_Table;
      OK     : out Boolean);

end HTTP2_Webserver.Server;
