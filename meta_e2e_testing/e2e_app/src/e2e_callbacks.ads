--  Thin application callbacks wiring E2E_Handlers into HTTP2_Webserver.Server.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with PG_Wire.Types;
with HTTP2_Webserver.Server;

package E2E_Callbacks
  with SPARK_Mode => Off
is
   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Action          : out HTTP2_Webserver.Server.Handler_Action;
      Resp_Headers    : out HTTP2.HPACK.Field_List;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      Resp_Body_Len   : out Natural;
      HTTP_Status     : out HTTP2_Router.Types.HTTP_Status_Code;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      PG_Query_Len    : out PG_Wire.Types.Byte_Count;
      Query_Tag       : out Interfaces.Unsigned_32);

   procedure On_DB_Reply
     (Query_Tag     : Interfaces.Unsigned_32;
      PG_Bytes      : PG_Wire.Types.Octet_Array;
      Head_Only     : Boolean;
      Resp_Headers  : out HTTP2.HPACK.Field_List;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      HTTP_Status   : out HTTP2_Router.Types.HTTP_Status_Code);

end E2E_Callbacks;
