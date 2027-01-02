--  SPARK Gold runtime boundary for vault_api: reads OS time, CSPRNG entropy,
--  and env config via SPARK-contracted HTTP2_Webserver.POSIX, then delegates
--  all workflow state transitions to pure SPARK Gold Vault_Reducer.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server;
with Vault_Reducer;

package Vault_Callbacks
  with SPARK_Mode => On
is
   subtype Vault_Context is Vault_Reducer.Vault_Context;

   Empty_Vault_Context : Vault_Context renames
     Vault_Reducer.Empty_Vault_Context;

   procedure Configure_Upstreams;

   procedure On_Request_Enter
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision);

   procedure On_Response_Emit
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info);

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Vault_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Vault_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Vault_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Vault_Context;
      Abort_Stream : out Boolean);

   package Vault_Server is new HTTP2_Webserver.Server
     (Stream_Context           => Vault_Context,
      Empty_Context            => Empty_Vault_Context,
      Enable_Inbound_Streaming => False,
      On_Request_Enter         => On_Request_Enter,
      On_Response_Emit         => On_Response_Emit,
      On_Request               => On_Request,
      On_DB_Reply              => On_DB_Reply,
      On_HTTP_Reply            => On_HTTP_Reply,
      On_Stream_Chunk          => On_Stream_Chunk,
      On_Request_Chunk         => On_Request_Chunk);

end Vault_Callbacks;
