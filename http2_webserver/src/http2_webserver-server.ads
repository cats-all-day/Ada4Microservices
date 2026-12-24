--  Thin non-blocking Linux poll(2) outer runtime driving HTTP2.Connection,
--  HTTP2_Router, configurable global outer bookends, PG_Driver, and SIGTERM
--  graceful drain (SPARK_Mode => Off).

with HTTP2_Webserver.Config;
with HTTP2_Webserver.Bookends;

package HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   type On_Request_Enter_Hook is not null access procedure
     (Req      : HTTP2_Webserver.Bookends.Bookend_Request_Info;
      Decision : out HTTP2_Webserver.Bookends.Bookend_Enter_Decision);

   type On_Response_Emit_Hook is not null access procedure
     (Resp : HTTP2_Webserver.Bookends.Bookend_Response_Info);

   --  Configurable global outer bookend callbacks invoked around every request
   --  lifecycle (before pipeline entry and after response emission). Defaults
   --  to no-op pass-through hooks so applications own concrete behavior.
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

   procedure Run
     (Cfg      : HTTP2_Webserver.Config.Runtime_Config;
      OK       : out Boolean;
      Bookends : Outer_Bookends := Default_Bookends);

end HTTP2_Webserver.Server;
