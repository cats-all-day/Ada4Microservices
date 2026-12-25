--  Implementation of E2E_Callbacks (SPARK_Mode => Off).

with PG_Data.Types;
with HTTP2_Webserver.App;
with E2E_Handlers;

package body E2E_Callbacks
  with SPARK_Mode => Off
is
   use type Interfaces.Unsigned_32;
   use type HTTP2_Router.Types.HTTP_Method;
   use type PG_Data.Types.Data_Status;

   Tag_DB_Ping : constant Interfaces.Unsigned_32 := 1;
   Tag_DB_Echo : constant Interfaces.Unsigned_32 := 2;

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
      Query_Tag       : out Interfaces.Unsigned_32)
   is
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      D_Stat    : PG_Data.Types.Data_Status;
      Ready_DB  : Boolean;
   begin
      Action        := HTTP2_Webserver.Server.Action_Respond;
      Resp_Headers  := HTTP2.HPACK.Empty_Field_List;
      Resp_Body     := [others => 0];
      Resp_Body_Len := 0;
      HTTP_Status   := HTTP2_Router.Types.Status_404_Not_Found;
      PG_Query_Len  := 0;
      Query_Tag     := 0;

      if Match.Handler = E2E_Handlers.Handler_DB_Ping then
         E2E_Handlers.Encode_DB_Ping_Query (PG_Query, PG_Query_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Action    := HTTP2_Webserver.Server.Action_Query_DB;
            Query_Tag := Tag_DB_Ping;
         else
            HTTP_Status := HTTP2_Router.Types.Status_500_Internal_Server_Error;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP_Status, "db_encode_failed", Head_Only,
               Resp_Headers, Resp_Body, Resp_Body_Len);
         end if;
      elsif Match.Handler = E2E_Handlers.Handler_DB_Echo then
         E2E_Handlers.Prepare_DB_Echo_Query
           (Head, Request_Body, Body_Overflowed,
            PG_Query, PG_Query_Len, Ready_DB,
            Resp_Headers, Resp_Body, Resp_Body_Len, HTTP_Status);
         if Ready_DB then
            Action    := HTTP2_Webserver.Server.Action_Query_DB;
            Query_Tag := Tag_DB_Echo;
         end if;
      else
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "not_found", Head_Only,
            Resp_Headers, Resp_Body, Resp_Body_Len);
      end if;
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag     : Interfaces.Unsigned_32;
      PG_Bytes      : PG_Wire.Types.Octet_Array;
      Head_Only     : Boolean;
      Resp_Headers  : out HTTP2.HPACK.Field_List;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      HTTP_Status   : out HTTP2_Router.Types.HTTP_Status_Code)
   is
   begin
      if Query_Tag = Tag_DB_Ping then
         E2E_Handlers.Decode_DB_Ping_Response
           (PG_Bytes, Head_Only,
            Resp_Headers, Resp_Body, Resp_Body_Len, HTTP_Status);
      elsif Query_Tag = Tag_DB_Echo then
         E2E_Handlers.Decode_DB_Echo_Response
           (PG_Bytes, Head_Only,
            Resp_Headers, Resp_Body, Resp_Body_Len, HTTP_Status);
      else
         HTTP_Status := HTTP2_Router.Types.Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "unknown_query_tag", Head_Only,
            Resp_Headers, Resp_Body, Resp_Body_Len);
      end if;
   end On_DB_Reply;

end E2E_Callbacks;
