--  Pure SPARK Gold unified continuation action types, structured DB/HTTP
--  reply outcomes, and Max_Steps_Per_Request guard for HTTP2_Webserver.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;
with HTTP_Client.Types;
with PG_Wire.Types;
with PG_Pooler.Transaction;
with TLS_Client.Types;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.App;

package HTTP2_Webserver.Workflow
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;
   use type HTTP2.Types.Window_Size;
   use type HTTP2.HPACK.Field_List;
   use type PG_Pooler.Transaction.Tx_Options;

   Max_Steps_Per_Request : constant Positive := 16;
   subtype Step_Count_Type is Natural range 0 .. Max_Steps_Per_Request;

   Max_CA_Path_Len : constant Positive := TLS_Client.Types.Max_CA_Path_Length;
   subtype CA_Path_Len_Type is Natural range 0 .. Max_CA_Path_Len;

   type Action_Kind is
     (Action_Respond,
      Action_Stream_Response,
      Action_Query_DB,
      Action_Call_HTTP,
      Action_Tx_Begin,
      Action_Tx_Query,
      Action_Tx_Commit,
      Action_Tx_Rollback);

   subtype Tx_Action_Kind is Action_Kind
     range Action_Tx_Begin .. Action_Tx_Rollback;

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
      --  Action_Stream_Response fields:
      Stream_Tag    : Interfaces.Unsigned_32              := 0;
      --  Action_Query_DB / Action_Tx_* fields:
      PG_Query_Len  : PG_Wire.Types.Byte_Count            := 0;
      Query_Tag     : Interfaces.Unsigned_32              := 0;
      Tx_Opts       : PG_Pooler.Transaction.Tx_Options    :=
        PG_Pooler.Transaction.Default_Tx_Options;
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

   --  Pure SPARK one-liner continuation builders eliminating repetitive
   --  Action_* record assembly across workflow handlers and reducers.
   procedure Emit_DB_Query
     (Query_Tag    : Interfaces.Unsigned_32;
      PG_Query_Len : PG_Wire.Types.Byte_Count;
      Next         : out Next_Action)
     with Post =>
       Next.Kind = Action_Query_DB
       and then Next.Query_Tag = Query_Tag
       and then Next.PG_Query_Len = PG_Query_Len;

   procedure Emit_Tx_Step
     (Kind         : Tx_Action_Kind;
      Query_Tag    : Interfaces.Unsigned_32;
      PG_Query_Len : PG_Wire.Types.Byte_Count := 0;
      Next         : out Next_Action;
      Tx_Opts      : PG_Pooler.Transaction.Tx_Options :=
        PG_Pooler.Transaction.Default_Tx_Options)
     with Pre  =>
            (if Kind = Action_Tx_Begin then
               PG_Pooler.Transaction.Is_Valid_Tx_Options (Tx_Opts)),
          Post =>
            Next.Kind = Kind
            and then Next.Query_Tag = Query_Tag
            and then Next.PG_Query_Len =
              (if Kind = Action_Tx_Query then PG_Query_Len else 0)
            and then Next.Tx_Opts =
              (if Kind = Action_Tx_Begin then Tx_Opts
               else PG_Pooler.Transaction.Default_Tx_Options);

   procedure Emit_HTTP_JSON
     (Request_Tag  : Interfaces.Unsigned_32;
      Out_Req      : HTTP_Client.Types.Request_Spec;
      Out_Body_Len : Natural;
      Proto_Pref   : Outbound_Protocol_Pref := Prefer_Auto_ALPN;
      Timeout_Ms   : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      Next         : out Next_Action)
     with Post =>
       Next.Kind = Action_Call_HTTP
       and then Next.Request_Tag = Request_Tag
       and then Next.Out_Body_Len = Out_Body_Len
       and then Next.Proto_Pref = Proto_Pref
       and then Next.Timeout_Ms = Timeout_Ms;

   procedure Emit_JSON_Response
     (Status   : HTTP2_Router.Types.HTTP_Status_Code;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Next     : out Next_Action)
     with Post =>
       Next.Kind = Action_Respond
       and then Next.HTTP_Status = Status
       and then Next.Resp_Headers = Headers
       and then Next.Resp_Body_Len = Body_Len;

   procedure Emit_Error_Response
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array)
     with Pre  => Resp_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes
                  and then Code'Length <= 64,
          Post => Next.Kind = Action_Respond
                  and then Next.HTTP_Status = Status
                  and then Next.Resp_Body_Len <= Resp_Body'Length
                  and then Next.Resp_Headers.Count = 4
                  and then Next.Resp_Headers.Arena_Len <= 128
                  and then (if Head_Only then Next.Resp_Body_Len = 0);

   procedure Emit_Stream_Response
     (Status     : HTTP2_Router.Types.HTTP_Status_Code;
      Headers    : HTTP2.HPACK.Field_List;
      Stream_Tag : Interfaces.Unsigned_32 := 0;
      Next       : out Next_Action)
     with Post =>
       Next.Kind = Action_Stream_Response
       and then Next.HTTP_Status = Status
       and then Next.Resp_Headers = Headers
       and then Next.Stream_Tag = Stream_Tag
       and then Next.Resp_Body_Len = 0;

   --  Pure SPARK Gold flow-control chunk sizer for streaming DATA frames.
   --  Respects remaining buffered bytes, peer SETTINGS_MAX_FRAME_SIZE,
   --  connection and stream send windows, and HTTP2.Connection outbound
   --  buffer headroom (reserving 9 bytes for the DATA frame header).
   function Compute_Stream_Chunk_Size
     (Buffered_Remaining : Natural;
      Peer_Max_Frame     : Positive;
      Conn_Send_Window   : Natural;
      Stream_Send_Window : HTTP2.Types.Window_Size;
      Outbound_Space     : Natural) return Natural
     with Post =>
       Compute_Stream_Chunk_Size'Result <= Buffered_Remaining
       and then Compute_Stream_Chunk_Size'Result <= Peer_Max_Frame
       and then Compute_Stream_Chunk_Size'Result <= Conn_Send_Window
       and then (if Stream_Send_Window <= 0 then
                   Compute_Stream_Chunk_Size'Result = 0
                 else
                   Compute_Stream_Chunk_Size'Result <=
                     Natural (Stream_Send_Window))
       and then (if Outbound_Space <= HTTP2.Types.Frame_Header_Size then
                   Compute_Stream_Chunk_Size'Result = 0
                 else
                   Compute_Stream_Chunk_Size'Result <=
                     Outbound_Space - HTTP2.Types.Frame_Header_Size);

   --  Enforces the hard static Max_Steps_Per_Request bound on non-terminal
   --  continuations. Action_Respond and Action_Stream_Response are always
   --  permitted.
   procedure Advance_Step
     (Steps   : in out Step_Count_Type;
      Kind    : Action_Kind;
      Allowed : out Boolean)
     with Post =>
       (if Kind in Action_Respond | Action_Stream_Response then
          Allowed and then Steps = Steps'Old
        elsif Steps'Old < Max_Steps_Per_Request then
          Allowed and then Steps = Steps'Old + 1
        else
          not Allowed and then Steps = Steps'Old);

end HTTP2_Webserver.Workflow;
