--  Implementation of Enrichment_Callbacks (SPARK_Mode => Off).

with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;
with Enrichment_Handlers;

package body Enrichment_Callbacks
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use type HTTP2_Router.Types.HTTP_Method;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String
   is
      S : String (1 .. P.Length);
   begin
      for I in 1 .. P.Length loop
         S (I) := Character'Val (P.Data (I));
      end loop;
      return S;
   end Path_To_String;

   procedure On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "enrichment_bookend_enter",
         Path_To_String (Req.Path));
      Decision := Pass_Through_Decision;
   end On_Request_Enter;

   procedure On_Response_Emit (Resp : Bookend_Response_Info) is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "enrichment_bookend_exit",
         Path_To_String (Resp.Path)
         & " status="
         & HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status));
   end On_Response_Emit;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Enrichment_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Ctx, PG_Query, Out_Body);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := HTTP2_Router.Types.Status_404_Not_Found;
      Resp_Body        := [others => 0];

      if Match.Handler = Enrichment_Handlers.Handler_Internal_Enrich then
         Enrichment_Handlers.Handle_Enrich_Request
           (Head, Request_Body, Body_Overflowed,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len,
            Next.HTTP_Status);
      else
         HTTP2_Webserver.App.Build_Service_Error_Response
           (Next.HTTP_Status, "not_found", Head_Only,
            Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
      end if;
   end On_Request;

end Enrichment_Callbacks;
