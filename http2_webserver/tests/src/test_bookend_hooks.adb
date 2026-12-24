--  Implementation of Test_Bookend_Hooks.

package body Test_Bookend_Hooks is
   procedure On_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
      pragma Unreferenced (Req);
   begin
      Enter_Count := Enter_Count + 1;
      Decision := Pass_Through_Decision;
   end On_Enter;

   procedure On_Exit (Resp : Bookend_Response_Info) is
   begin
      Exit_Count  := Exit_Count + 1;
      Last_Status := Resp.HTTP_Status;
   end On_Exit;
end Test_Bookend_Hooks;
