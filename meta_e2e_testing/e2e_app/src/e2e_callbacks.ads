--  Thin application callbacks wiring E2E_Handlers into the generic
--  HTTP2_Webserver.Server continuation runtime.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server;

package E2E_Callbacks
  with SPARK_Mode => Off
is
   type E2E_Context is null record;
   Empty_E2E_Context : constant E2E_Context := (null record);

   package E2E_Server is new HTTP2_Webserver.Server
     (Stream_Context => E2E_Context,
      Empty_Context  => Empty_E2E_Context);

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out E2E_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : HTTP2_Webserver.Workflow.DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out E2E_Context;
      Next      : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array);

end E2E_Callbacks;
