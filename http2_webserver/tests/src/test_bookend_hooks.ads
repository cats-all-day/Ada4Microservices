--  Library-level test callbacks for HTTP2_Webserver.Server.Outer_Bookends.

with HTTP2_Router.Types;       use HTTP2_Router.Types;
with HTTP2_Webserver.Bookends; use HTTP2_Webserver.Bookends;

package Test_Bookend_Hooks is
   Enter_Count : Natural          := 0;
   Exit_Count  : Natural          := 0;
   Last_Status : HTTP_Status_Code := Status_200_OK;

   procedure On_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision);

   procedure On_Exit (Resp : Bookend_Response_Info);
end Test_Bookend_Hooks;
