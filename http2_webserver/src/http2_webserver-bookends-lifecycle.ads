--  Generic SPARK Gold outer-bookend lifecycle wrapper proving that every
--  request runs On_Request_Enter before pipeline entry, optionally
--  short-circuits without invoking the pipeline, and always invokes
--  On_Response_Emit after response emission.

with Interfaces;
with HTTP2_Router.Types; use HTTP2_Router.Types;

generic
   type State_Type is private;
   with procedure On_Request_Enter
     (State    : in out State_Type;
      Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision);
   with procedure Run_Pipeline
     (State       : in out State_Type;
      Req         : Bookend_Request_Info;
      HTTP_Status : out HTTP_Status_Code;
      Bytes_Sent  : out Interfaces.Unsigned_64);
   with procedure On_Response_Emit
     (State : in out State_Type;
      Resp  : Bookend_Response_Info);
package HTTP2_Webserver.Bookends.Lifecycle
  with SPARK_Mode => On
is
   procedure Execute_Request
     (State : in out State_Type;
      Req   : Bookend_Request_Info;
      Trace : out Bookend_Lifecycle_Trace)
     with Post => Bookend_Lifecycle_Valid (Trace);

end HTTP2_Webserver.Bookends.Lifecycle;
