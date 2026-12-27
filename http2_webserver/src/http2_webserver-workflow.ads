--  Pure SPARK Gold unified continuation action types, structured DB/HTTP
--  reply outcomes, and Max_Steps_Per_Request guard for HTTP2_Webserver.

with Interfaces;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP_Client.Types;
with PG_Wire.Types;
with TLS_Client.Types;
with HTTP2_Webserver.Config;

package HTTP2_Webserver.Workflow
  with SPARK_Mode => On
is
   Max_Steps_Per_Request : constant Positive := 16;
   subtype Step_Count_Type is Natural range 0 .. Max_Steps_Per_Request;

   Max_CA_Path_Len : constant Positive := TLS_Client.Types.Max_CA_Path_Length;
   subtype CA_Path_Len_Type is Natural range 0 .. Max_CA_Path_Len;

   type Action_Kind is
     (Action_Respond,
      Action_Query_DB,
      Action_Call_HTTP,
      Action_Tx_Begin,
      Action_Tx_Query,
      Action_Tx_Commit,
      Action_Tx_Rollback);

   type Outbound_Protocol_Pref is
     (Prefer_Auto_ALPN,
      Force_HTTP_1_1,
      Force_HTTP_2);

   --  Structured outcome delivered to On_DB_Reply so multi-step workflows
   --  can handle DB/pool errors and transaction status in-band.
   type DB_Outcome is record
      Succeeded      : Boolean                             := False;
      In_Transaction : Boolean                             := False;
      Tx_Failed      : Boolean                             := False;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_503_Service_Unavailable;
      Error_Code     : String (1 .. 32)                    := [others => ' '];
      Error_Len      : Natural range 0 .. 32               := 0;
   end record;

   --  Structured outcome delivered to On_HTTP_Reply so multi-step workflows
   --  can handle upstream errors/timeouts in-band.
   type HTTP_Outcome is record
      Succeeded  : Boolean                         := False;
      Timed_Out  : Boolean                         := False;
      Client_Err : HTTP_Client.Types.Client_Status :=
        HTTP_Client.Types.Status_OK;
      Resp_Head  : HTTP_Client.Types.Response_Head :=
        HTTP_Client.Types.Empty_Response_Head;
   end record;

   --  Unified continuation returned by On_Request, On_DB_Reply, and
   --  On_HTTP_Reply. Payload bytes live in the caller-provided scratch
   --  buffers (Resp_Body / PG_Query / Out_Body) to keep stack usage small.
   type Next_Action is record
      Kind          : Action_Kind                         := Action_Respond;
      --  Action_Respond fields:
      Resp_Headers  : HTTP2.HPACK.Field_List              :=
        HTTP2.HPACK.Empty_Field_List;
      Resp_Body_Len : Natural                             := 0;
      HTTP_Status   : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_200_OK;
      --  Action_Query_DB fields:
      PG_Query_Len  : PG_Wire.Types.Byte_Count            := 0;
      Query_Tag     : Interfaces.Unsigned_32              := 0;
      --  Action_Call_HTTP fields:
      Out_Req       : HTTP_Client.Types.Request_Spec      :=
        HTTP_Client.Types.Empty_Request;
      Out_Body_Len  : Natural                             := 0;
      Proto_Pref    : Outbound_Protocol_Pref              := Prefer_Auto_ALPN;
      Timeout_Ms    : Positive                            :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      CA_File       : String (1 .. Max_CA_Path_Len)       := [others => ' '];
      CA_File_Len   : CA_Path_Len_Type                    := 0;
      Request_Tag   : Interfaces.Unsigned_32              := 0;
   end record;

   function Default_Next_Action return Next_Action;

   --  Enforces the hard static Max_Steps_Per_Request bound on non-terminal
   --  continuations. Action_Respond is always permitted.
   procedure Advance_Step
     (Steps   : in out Step_Count_Type;
      Kind    : Action_Kind;
      Allowed : out Boolean)
     with Post =>
       (if Kind = Action_Respond then
          Allowed and then Steps = Steps'Old
        elsif Steps'Old < Max_Steps_Per_Request then
          Allowed and then Steps = Steps'Old + 1
        else
          not Allowed and then Steps = Steps'Old);

end HTTP2_Webserver.Workflow;
