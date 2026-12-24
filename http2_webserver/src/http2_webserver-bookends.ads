--  Pure SPARK Gold typed request/response outer bookend records and default
--  no-op pass-through implementations. Applications supply concrete global
--  outer bookend hooks (running before pipeline entry and after response
--  emission) via HTTP2_Webserver.Server.Outer_Bookends or the generic
--  HTTP2_Webserver.Bookends.Lifecycle wrapper.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;

package HTTP2_Webserver.Bookends
  with Pure, SPARK_Mode => On
is
   Max_Bookend_Error_Code_Len : constant := 64;

   --  Typed metadata passed to the outer bookend before route pipeline entry.
   type Bookend_Request_Info is record
      Stream_ID      : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Method         : HTTP_Method                    := Method_Unknown;
      Path           : Bounded_Path                   :=
        (Data => [others => 0], Length => 0);
      Has_Request_ID : Boolean                        := False;
      Request_ID     : Bounded_Header_Text            :=
        (Data => [others => 0], Length => 0);
      Has_Trace      : Boolean                        := False;
      Trace_Context  : Bounded_Header_Text            :=
        (Data => [others => 0], Length => 0);
      Matched        : Boolean                        := False;
      Handler        : Handler_ID                     := No_Handler;
   end record;

   Empty_Bookend_Request : constant Bookend_Request_Info :=
     (Stream_ID      => 1,
      Method         => Method_Unknown,
      Path           => (Data => [others => 0], Length => 0),
      Has_Request_ID => False,
      Request_ID     => (Data => [others => 0], Length => 0),
      Has_Trace      => False,
      Trace_Context  => (Data => [others => 0], Length => 0),
      Matched        => False,
      Handler        => No_Handler);

   --  Decision returned by the outer entry bookend. Defaults to pass-through
   --  (Proceed => True); applications may set Proceed => False to
   --  short-circuit before pipeline entry with an explicit HTTP status/code.
   type Bookend_Enter_Decision is record
      Proceed     : Boolean             := True;
      HTTP_Status : HTTP_Status_Code    := Status_200_OK;
      Error_Code  : Bounded_Header_Text :=
        (Data => [others => 0], Length => 0);
   end record;

   Pass_Through_Decision : constant Bookend_Enter_Decision :=
     (Proceed     => True,
      HTTP_Status => Status_200_OK,
      Error_Code  => (Data => [others => 0], Length => 0));

   function Short_Circuit_Decision
     (Status : HTTP_Status_Code;
      Code   : String) return Bookend_Enter_Decision
   is ((Proceed     => False,
        HTTP_Status => Status,
        Error_Code  => Make_Header_Text (Code)))
     with Pre  => Code'Length <= Max_Bookend_Error_Code_Len,
          Post => not Short_Circuit_Decision'Result.Proceed
                  and then Short_Circuit_Decision'Result.HTTP_Status = Status
                  and then Short_Circuit_Decision'Result.Error_Code.Length
                           = Code'Length;

   --  Typed metadata passed to the outer exit bookend after response emission.
   type Bookend_Response_Info is record
      Stream_ID       : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Method          : HTTP_Method                    := Method_Unknown;
      Path            : Bounded_Path                   :=
        (Data => [others => 0], Length => 0);
      HTTP_Status     : HTTP_Status_Code               := Status_200_OK;
      Bytes_Sent      : Interfaces.Unsigned_64         := 0;
      Short_Circuited : Boolean                        := False;
   end record;

   Empty_Bookend_Response : constant Bookend_Response_Info :=
     (Stream_ID       => 1,
      Method          => Method_Unknown,
      Path            => (Data => [others => 0], Length => 0),
      HTTP_Status     => Status_200_OK,
      Bytes_Sent      => 0,
      Short_Circuited => False);

   --  Default no-op pass-through outer bookends.
   procedure Noop_On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
     with Post => Decision = Pass_Through_Decision;

   procedure Noop_On_Response_Emit
     (Resp : Bookend_Response_Info);

   --  Trace record proving outer bookend lifecycle ordering around a pipeline.
   type Bookend_Lifecycle_Trace is record
      Enter_Ran       : Boolean          := False;
      Pipeline_Ran    : Boolean          := False;
      Exit_Ran        : Boolean          := False;
      Short_Circuited : Boolean          := False;
      Final_Status    : HTTP_Status_Code := Status_500_Internal_Server_Error;
   end record;

   function Bookend_Lifecycle_Valid
     (Trace : Bookend_Lifecycle_Trace) return Boolean
   is (Trace.Enter_Ran
       and then Trace.Exit_Ran
       and then (if Trace.Short_Circuited then not Trace.Pipeline_Ran
                 else Trace.Pipeline_Ran));

end HTTP2_Webserver.Bookends;
