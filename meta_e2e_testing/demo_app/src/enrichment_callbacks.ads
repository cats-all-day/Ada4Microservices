--  Thin runtime callbacks and global outer bookends for the internal
--  vault_enrichment Ada4Microservices server.

with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server;

package Enrichment_Callbacks
  with SPARK_Mode => Off
is
   type Enrichment_Context is null record;
   Empty_Enrichment_Context : constant Enrichment_Context := (null record);

   package Enrichment_Server is new HTTP2_Webserver.Server
     (Stream_Context => Enrichment_Context,
      Empty_Context  => Empty_Enrichment_Context);

   procedure On_Request_Enter
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision);

   procedure On_Response_Emit
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info);

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Enrichment_Context;
      Next            : out HTTP2_Webserver.Workflow.Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array);

end Enrichment_Callbacks;
