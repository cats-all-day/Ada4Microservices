--  Concrete generic Server instantiation and multi-step continuation handlers
--  used by test_http2_webserver to test DB -> HTTP -> Respond,
--  HTTP -> DB -> Respond, Stream_Context persistence/reset, and
--  Max_Steps_Per_Request enforcement.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server;

package Test_Workflow_Handlers
  with SPARK_Mode => Off
is
   type Workflow_Context is record
      Route_Kind       : Natural := 0;
      Saw_DB           : Boolean := False;
      Saw_HTTP         : Boolean := False;
      Step_Trace       : Natural := 0;
      Stream_Total     : Natural := 0;
      Stream_Produced  : Natural := 0;
      Upload_Bytes     : Natural := 0;
      Upload_Chunks    : Natural := 0;
      Upload_Sum       : Interfaces.Unsigned_32 := 0;
   end record;

   Empty_Workflow_Context : constant Workflow_Context :=
     (Route_Kind      => 0,
      Saw_DB          => False,
      Saw_HTTP        => False,
      Step_Trace      => 0,
      Stream_Total    => 0,
      Stream_Produced => 0,
      Upload_Bytes    => 0,
      Upload_Chunks   => 0,
      Upload_Sum      => 0);

   package WF_Server is new HTTP2_Webserver.Server
     (Stream_Context => Workflow_Context,
      Empty_Context  => Empty_Workflow_Context);

   Handler_DB_Then_HTTP   : constant HTTP2_Router.Dispatch.Handler_ID := 10;
   Handler_HTTP_Then_DB   : constant HTTP2_Router.Dispatch.Handler_ID := 11;
   Handler_Infinite_Loop  : constant HTTP2_Router.Dispatch.Handler_ID := 12;
   Handler_Stream_Large   : constant HTTP2_Router.Dispatch.Handler_ID := 13;
   Handler_Trace_Echo     : constant HTTP2_Router.Dispatch.Handler_ID := 14;
   Handler_Trace_Full     : constant HTTP2_Router.Dispatch.Handler_ID := 15;
   Handler_Stall_Deadline : constant HTTP2_Router.Dispatch.Handler_ID := 16;
   Handler_Upload_Stream  : constant HTTP2_Router.Dispatch.Handler_ID := 17;
   Handler_JSON_Buffered  : constant HTTP2_Router.Dispatch.Handler_ID := 18;

   Stream_Tag_Large       : constant Interfaces.Unsigned_32 := 9001;
   Stream_Large_Bytes     : constant Natural := 131_072;

   HTTP_Upstream_Port : Positive := 18_182;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Workflow_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Workflow_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Workflow_Context;
      Next          : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array);

   procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Workflow_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean);

   procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Workflow_Context;
      Abort_Stream : out Boolean);

end Test_Workflow_Handlers;
