--  Thin non-blocking Linux poll(2) outer runtime driving HTTP2.Connection,
--  HTTP2_Router, application-supplied routes & handlers, configurable global
--  outer bookends, PG_Driver, and SIGTERM graceful drain (SPARK_Mode => Off).

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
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

   --  Outcome returned by the application's request dispatch callback:
   --    Action_Respond  -> emit Resp_Headers / Resp_Body immediately.
   --    Action_Query_DB -> submit PG_Query (1 .. PG_Query_Len) through the
   --                       pooled PG_Driver and invoke On_DB_Reply with
   --                       Query_Tag once PostgreSQL completes the query.
   type Handler_Action is (Action_Respond, Action_Query_DB);

   type Request_Dispatch_Hook is not null access procedure
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Action          : out Handler_Action;
      Resp_Headers    : out HTTP2.HPACK.Field_List;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      Resp_Body_Len   : out Natural;
      HTTP_Status     : out HTTP2_Router.Types.HTTP_Status_Code;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len    : out PG_Wire.Types.Byte_Count;
      Query_Tag       : out Interfaces.Unsigned_32);

   type DB_Reply_Hook is not null access procedure
     (Query_Tag     : Interfaces.Unsigned_32;
      PG_Bytes      : PG_Wire.Types.Octet_Array;
      Head_Only     : Boolean;
      Resp_Headers  : out HTTP2.HPACK.Field_List;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      HTTP_Status   : out HTTP2_Router.Types.HTTP_Status_Code);

   procedure Default_On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Action          : out Handler_Action;
      Resp_Headers    : out HTTP2.HPACK.Field_List;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      Resp_Body_Len   : out Natural;
      HTTP_Status     : out HTTP2_Router.Types.HTTP_Status_Code;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len    : out PG_Wire.Types.Byte_Count;
      Query_Tag       : out Interfaces.Unsigned_32);

   procedure Default_On_DB_Reply
     (Query_Tag     : Interfaces.Unsigned_32;
      PG_Bytes      : PG_Wire.Types.Octet_Array;
      Head_Only     : Boolean;
      Resp_Headers  : out HTTP2.HPACK.Field_List;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      HTTP_Status   : out HTTP2_Router.Types.HTTP_Status_Code);

   type App_Handlers is record
      On_Request  : Request_Dispatch_Hook := Default_On_Request'Access;
      On_DB_Reply : DB_Reply_Hook         := Default_On_DB_Reply'Access;
   end record;

   Default_Handlers : constant App_Handlers :=
     (On_Request  => Default_On_Request'Access,
      On_DB_Reply => Default_On_DB_Reply'Access);

   --  Hands control to the HTTP/2 + PostgreSQL event loop using the caller's
   --  configuration, route table, request/DB handlers, and outer bookends.
   --  Standard /healthz and /readyz probes are always active and exempt from
   --  rate limiting; no other endpoints or path restrictions are built in.
   procedure Run
     (Cfg      : HTTP2_Webserver.Config.Runtime_Config;
      Routes   : HTTP2_Router.Dispatch.Route_Table;
      Handlers : App_Handlers   := Default_Handlers;
      OK       : out Boolean;
      Bookends : Outer_Bookends := Default_Bookends);

end HTTP2_Webserver.Server;
