--  Implementation of HTTP2_Webserver.Bookends default no-op hooks.

package body HTTP2_Webserver.Bookends
  with SPARK_Mode => On
is
   procedure Noop_On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
      pragma Unreferenced (Req);
   begin
      Decision := Pass_Through_Decision;
   end Noop_On_Request_Enter;

   procedure Noop_On_Response_Emit
     (Resp : Bookend_Response_Info)
   is
      pragma Unreferenced (Resp);
   begin
      null;
   end Noop_On_Response_Emit;

end HTTP2_Webserver.Bookends;
