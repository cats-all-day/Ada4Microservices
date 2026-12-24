--  Implementation of HTTP2_Webserver.Bookends.Lifecycle.

package body HTTP2_Webserver.Bookends.Lifecycle
  with SPARK_Mode => On
is
   procedure Execute_Request
     (State : in out State_Type;
      Req   : Bookend_Request_Info;
      Trace : out Bookend_Lifecycle_Trace)
   is
      Dec        : Bookend_Enter_Decision;
      Status     : HTTP_Status_Code;
      Bytes_Sent : Interfaces.Unsigned_64;
      Resp       : Bookend_Response_Info;
   begin
      Trace :=
        (Enter_Ran       => False,
         Pipeline_Ran    => False,
         Exit_Ran        => False,
         Short_Circuited => False,
         Final_Status    => Status_500_Internal_Server_Error);

      On_Request_Enter (State, Req, Dec);
      Trace.Enter_Ran := True;

      if not Dec.Proceed then
         Trace.Short_Circuited := True;
         Trace.Final_Status    := Dec.HTTP_Status;
         Resp :=
           (Stream_ID       => Req.Stream_ID,
            Method          => Req.Method,
            Path            => Req.Path,
            HTTP_Status     => Dec.HTTP_Status,
            Bytes_Sent      => 0,
            Short_Circuited => True);
         On_Response_Emit (State, Resp);
         Trace.Exit_Ran := True;
         return;
      end if;

      Run_Pipeline (State, Req, Status, Bytes_Sent);
      Trace.Pipeline_Ran := True;
      Trace.Final_Status := Status;

      Resp :=
        (Stream_ID       => Req.Stream_ID,
         Method          => Req.Method,
         Path            => Req.Path,
         HTTP_Status     => Status,
         Bytes_Sent      => Bytes_Sent,
         Short_Circuited => False);
      On_Response_Emit (State, Resp);
      Trace.Exit_Ran := True;
   end Execute_Request;

end HTTP2_Webserver.Bookends.Lifecycle;
