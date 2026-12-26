--  Implementation of HTTP2_Webserver.Workflow.

package body HTTP2_Webserver.Workflow
  with SPARK_Mode => On
is
   function Default_Next_Action return Next_Action is
      Result : Next_Action;
   begin
      return Result;
   end Default_Next_Action;

   procedure Advance_Step
     (Steps   : in out Step_Count_Type;
      Kind    : Action_Kind;
      Allowed : out Boolean)
   is
   begin
      if Kind = Action_Respond then
         Allowed := True;
      elsif Steps < Max_Steps_Per_Request then
         Steps   := Steps + 1;
         Allowed := True;
      else
         Allowed := False;
      end if;
   end Advance_Step;

end HTTP2_Webserver.Workflow;
