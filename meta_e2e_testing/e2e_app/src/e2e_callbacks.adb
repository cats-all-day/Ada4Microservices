--  Implementation of E2E_Callbacks (SPARK_Mode => Off).

with HTTP2.HPACK;
with PG_Data.Types;
with E2E_Handlers;

package body E2E_Callbacks
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Workflow;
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
      Ctx             : in out E2E_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Ctx, Out_Body);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      D_Stat    : PG_Data.Types.Data_Status;
      Q_Len     : PG_Wire.Types.Byte_Count;
      Hdrs      : HTTP2.HPACK.Field_List;
      Body_Len  : Natural;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Ready_DB  : Boolean;
   begin
      Resp_Body := [others => 0];

      if Match.Handler = E2E_Handlers.Handler_DB_Ping then
         E2E_Handlers.Encode_DB_Ping_Query (PG_Query, Q_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Emit_DB_Query (Tag_DB_Ping, Q_Len, Next);
         else
            Emit_Error_Response
              (HTTP2_Router.Types.Status_500_Internal_Server_Error,
               "db_encode_failed", Head_Only, Next, Resp_Body);
         end if;
      elsif Match.Handler = E2E_Handlers.Handler_DB_Echo then
         E2E_Handlers.Prepare_DB_Echo_Query
           (Head, Request_Body, Body_Overflowed,
            PG_Query, Q_Len, Ready_DB,
            Hdrs, Resp_Body, Body_Len, Status);
         if Ready_DB then
            Emit_DB_Query (Tag_DB_Echo, Q_Len, Next);
         else
            Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
         end if;
      else
         Emit_Error_Response
           (HTTP2_Router.Types.Status_404_Not_Found,
            "not_found", Head_Only, Next, Resp_Body);
      end if;
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out E2E_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Ctx, PG_Query, Out_Body);
      Hdrs     : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Status   : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      if not Outcome.Succeeded then
         Emit_Error_Response
           (Outcome.HTTP_Status,
            Outcome.Error_Code (1 .. Outcome.Error_Len),
            Head_Only, Next, Resp_Body);
         return;
      end if;

      if Query_Tag = Tag_DB_Ping then
         E2E_Handlers.Decode_DB_Ping_Response
           (PG_Bytes, Head_Only, Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      elsif Query_Tag = Tag_DB_Echo then
         E2E_Handlers.Decode_DB_Echo_Response
           (PG_Bytes, Head_Only, Hdrs, Resp_Body, Body_Len, Status);
         Emit_JSON_Response (Status, Hdrs, Body_Len, Next);
      else
         Emit_Error_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "unknown_query_tag", Head_Only, Next, Resp_Body);
      end if;
   end On_DB_Reply;

end E2E_Callbacks;
