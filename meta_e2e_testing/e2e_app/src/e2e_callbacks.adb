--  Implementation of E2E_Callbacks (SPARK_Mode => Off).

with PG_Data.Types;
with HTTP2_Webserver.App;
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
      Ready_DB  : Boolean;
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := HTTP2_Router.Types.Status_404_Not_Found;
      Resp_Body        := [others => 0];

      if Match.Handler = E2E_Handlers.Handler_DB_Ping then
         E2E_Handlers.Encode_DB_Ping_Query
           (PG_Query, Next.PG_Query_Len, D_Stat);
         if D_Stat = PG_Data.Types.Data_OK then
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_DB_Ping;
         else
            Next.HTTP_Status :=
              HTTP2_Router.Types.Status_500_Internal_Server_Error;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (Next.HTTP_Status, "db_encode_failed", Head_Only,
               Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
         end if;
      elsif Match.Handler = E2E_Handlers.Handler_DB_Echo then
         E2E_Handlers.Prepare_DB_Echo_Query
           (Head, Request_Body, Body_Overflowed,
            PG_Query, Next.PG_Query_Len, Ready_DB,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);
         if Ready_DB then
            Next.Kind      := Action_Query_DB;
            Next.Query_Tag := Tag_DB_Echo;
         end if;
      else
         HTTP2_Webserver.App.Build_Service_Error_Response
           (Next.HTTP_Status, "not_found", Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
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
   begin
      Next      := Default_Next_Action;
      Next.Kind := Action_Respond;
      Resp_Body := [others => 0];

      if not Outcome.Succeeded then
         Next.HTTP_Status := Outcome.HTTP_Status;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (Outcome.HTTP_Status,
            Outcome.Error_Code (1 .. Outcome.Error_Len),
            Head_Only, Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
         return;
      end if;

      if Query_Tag = Tag_DB_Ping then
         E2E_Handlers.Decode_DB_Ping_Response
           (PG_Bytes, Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);
      elsif Query_Tag = Tag_DB_Echo then
         E2E_Handlers.Decode_DB_Echo_Response
           (PG_Bytes, Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);
      else
         Next.HTTP_Status :=
           HTTP2_Router.Types.Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (Next.HTTP_Status, "unknown_query_tag", Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
      end if;
   end On_DB_Reply;

end E2E_Callbacks;
