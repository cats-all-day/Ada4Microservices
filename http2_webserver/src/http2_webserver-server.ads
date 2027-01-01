--  Generic thin non-blocking Linux poll(2) outer runtime driving
--  HTTP2.Connection, HTTP2_Router, unified continuation-based multi-step
--  workflows (Respond / Query_DB / Call_HTTP) with bounded per-stream
--  Stream_Context, Max_Steps_Per_Request guard, configurable global outer
--  bookends, PG_Driver, HTTP_Client_Driver, and SIGTERM graceful drain
--  (SPARK_Mode => Off).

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
   Empty_Context : Stream_Context;
package HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   type On_Request_Enter_Hook is not null access procedure
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision);

   type On_Response_Emit_Hook is not null access procedure
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info);

   --  Configurable global outer bookend callbacks invoked once per end-to-end
   --  request lifecycle (before pipeline entry and after terminal response).
   type Outer_Bookends is record
      On_Request_Enter : On_Request_Enter_Hook :=
        HTTP2_Webserver.Bookends.Noop_On_Request_Enter'Access;
      On_Response_Emit : On_Response_Emit_Hook :=
        HTTP2_Webserver.Bookends.Noop_On_Response_Emit'Access;
   end record;

   Default_Bookends : constant Outer_Bookends :=
     (On_Request_Enter =>
        HTTP2_Webserver.Bookends.Noop_On_Request_Enter'Access,
      On_Response_Emit =>
        HTTP2_Webserver.Bookends.Noop_On_Response_Emit'Access);

   --  Unified continuation callbacks: On_Request, On_DB_Reply, and
   --  On_HTTP_Reply all receive the stream's bounded Stream_Context (in out)
   --  and return a unified Workflow.Next_Action (Action_Respond,
   --  Action_Query_DB, or Action_Call_HTTP).
   type Request_Dispatch_Hook is not null access procedure
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Stream_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   type DB_Reply_Hook is not null access procedure
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Stream_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   type HTTP_Reply_Hook is not null access procedure
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Stream_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   procedure Default_On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Stream_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure Default_On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Stream_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   procedure Default_On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Stream_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   --  Pull-based zero-heap chunk producer invoked repeatedly while a stream
   --  is in Action_Stream_Response mode, writing directly into the stream
   --  slot's uniform response buffer. Set Done => True on the final chunk.
   type Stream_Chunk_Hook is not null access procedure
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   procedure Default_On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Stream_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   --  Optional push-based zero-heap inbound DATA chunk consumer.
   --  When set to a custom hook (not Default_On_Request_Chunk), inbound DATA
   --  frames are buffered in the stream slot's uniform Body_Buf and flushed
   --  whenever the buffer fills or END_STREAM arrives, enabling arbitrary-size
   --  uploads/webhooks with zero extra RSS and zero heap allocation.
   --  State accumulated in Ctx is preserved when On_Request is invoked.
   type Request_Chunk_Hook is not null access procedure
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Stream_Context;
      Abort_Stream : out Boolean);

   procedure Default_On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Stream_Context;
      Abort_Stream : out Boolean);

   type App_Handlers is record
      On_Request       : Request_Dispatch_Hook := Default_On_Request'Access;
      On_DB_Reply      : DB_Reply_Hook         := Default_On_DB_Reply'Access;
      On_HTTP_Reply    : HTTP_Reply_Hook       := Default_On_HTTP_Reply'Access;
      On_Stream_Chunk  : Stream_Chunk_Hook     :=
        Default_On_Stream_Chunk'Access;
      On_Request_Chunk : Request_Chunk_Hook    :=
        Default_On_Request_Chunk'Access;
   end record;

   Default_Handlers : constant App_Handlers :=
     (On_Request       => Default_On_Request'Access,
      On_DB_Reply      => Default_On_DB_Reply'Access,
      On_HTTP_Reply    => Default_On_HTTP_Reply'Access,
      On_Stream_Chunk  => Default_On_Stream_Chunk'Access,
      On_Request_Chunk => Default_On_Request_Chunk'Access);

   --  Returns the active W3C traceparent context for the stream currently
   --  being dispatched inside On_Request (either parsed from the inbound
   --  header or freshly minted as a root trace).
   function Current_Request_Trace
     return HTTP2_Webserver.Traceparent.Trace_Context;

   --  Returns the active W3C tracestate for the stream currently being
   --  dispatched inside On_Request (Empty_Tracestate if absent or if inbound
   --  traceparent was missing/invalid).
   function Current_Request_Tracestate
     return HTTP2_Webserver.Traceparent.Bounded_Tracestate;

   --  Returns the decoded HTTP/2 request header fields for the stream
   --  currently being dispatched inside On_Request (or Empty_Field_List
   --  when called outside On_Request).
   function Current_Request_Headers return HTTP2.HPACK.Field_List;

   --  Copies the current request's decoded HTTP/2 headers into Fields
   --  without returning Field_List by value.
   procedure Get_Current_Request_Headers
     (Fields : out HTTP2.HPACK.Field_List);

   --  Zero-copy case-insensitive single-header lookup against the active
   --  request inside On_Request (avoids copying the full Field_List).
   procedure Find_Current_Request_Header
     (Name      : String;
      Value     : out String;
      Value_Len : out Natural;
      Found     : out Boolean);

   --  Hands control to the HTTP/2 + PostgreSQL + outbound HTTP event loop
   --  using the caller's configuration, route table, unified continuation
   --  handlers, and outer bookends.
   procedure Run
     (Cfg      : HTTP2_Webserver.Config.Runtime_Config;
      Routes   : HTTP2_Router.Dispatch.Route_Table;
      Handlers : App_Handlers   := Default_Handlers;
      OK       : out Boolean;
      Bookends : Outer_Bookends := Default_Bookends);

end HTTP2_Webserver.Server;
