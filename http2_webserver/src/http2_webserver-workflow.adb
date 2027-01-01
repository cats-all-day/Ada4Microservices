--  Implementation of HTTP2_Webserver.Workflow.

package body HTTP2_Webserver.Workflow
  with SPARK_Mode => On
is
   function Default_Next_Action return Next_Action is
      Result : Next_Action;
   begin
      return Result;
   end Default_Next_Action;

   procedure Emit_DB_Query
     (Query_Tag    : Interfaces.Unsigned_32;
      PG_Query_Len : PG_Wire.Types.Byte_Count;
      Next         : out Next_Action)
   is
   begin
      Next              := Default_Next_Action;
      Next.Kind         := Action_Query_DB;
      Next.Query_Tag    := Query_Tag;
      Next.PG_Query_Len := PG_Query_Len;
   end Emit_DB_Query;

   procedure Emit_Tx_Step
     (Kind         : Tx_Action_Kind;
      Query_Tag    : Interfaces.Unsigned_32;
      PG_Query_Len : PG_Wire.Types.Byte_Count := 0;
      Next         : out Next_Action;
      Tx_Opts      : PG_Pooler.Transaction.Tx_Options :=
        PG_Pooler.Transaction.Default_Tx_Options)
   is
   begin
      Next           := Default_Next_Action;
      Next.Kind      := Kind;
      Next.Query_Tag := Query_Tag;
      if Kind = Action_Tx_Query then
         Next.PG_Query_Len := PG_Query_Len;
      else
         Next.PG_Query_Len := 0;
      end if;
      if Kind = Action_Tx_Begin then
         Next.Tx_Opts := Tx_Opts;
      else
         Next.Tx_Opts := PG_Pooler.Transaction.Default_Tx_Options;
      end if;
   end Emit_Tx_Step;

   procedure Emit_HTTP_JSON
     (Request_Tag  : Interfaces.Unsigned_32;
      Out_Req      : HTTP_Client.Types.Request_Spec;
      Out_Body_Len : Natural;
      Proto_Pref   : Outbound_Protocol_Pref := Prefer_Auto_ALPN;
      Timeout_Ms   : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      Next         : out Next_Action)
   is
   begin
      Next              := Default_Next_Action;
      Next.Kind         := Action_Call_HTTP;
      Next.Request_Tag  := Request_Tag;
      Next.Out_Req      := Out_Req;
      Next.Out_Body_Len := Out_Body_Len;
      Next.Proto_Pref   := Proto_Pref;
      Next.Timeout_Ms   := Timeout_Ms;
   end Emit_HTTP_JSON;

   procedure Emit_JSON_Response
     (Status   : HTTP2_Router.Types.HTTP_Status_Code;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Len : Natural;
      Next     : out Next_Action)
   is
   begin
      Next               := Default_Next_Action;
      Next.Kind          := Action_Respond;
      Next.HTTP_Status   := Status;
      Next.Resp_Headers  := Headers;
      Next.Resp_Body_Len := Body_Len;
   end Emit_JSON_Response;

   procedure Emit_Error_Response
     (Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String;
      Head_Only : Boolean;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array)
   is
   begin
      Next             := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := Status;
      HTTP2_Webserver.App.Build_Service_Error_Response
        (Status, Code, Head_Only,
         Next.Resp_Headers, Resp_Body, Next.Resp_Body_Len);
   end Emit_Error_Response;

   procedure Emit_Stream_Response
     (Status     : HTTP2_Router.Types.HTTP_Status_Code;
      Headers    : HTTP2.HPACK.Field_List;
      Stream_Tag : Interfaces.Unsigned_32 := 0;
      Next       : out Next_Action)
   is
   begin
      Next               := Default_Next_Action;
      Next.Kind          := Action_Stream_Response;
      Next.HTTP_Status   := Status;
      Next.Resp_Headers  := Headers;
      Next.Resp_Body_Len := 0;
      Next.Stream_Tag    := Stream_Tag;
   end Emit_Stream_Response;

   function Compute_Stream_Chunk_Size
     (Buffered_Remaining : Natural;
      Peer_Max_Frame     : Positive;
      Conn_Send_Window   : Natural;
      Stream_Send_Window : HTTP2.Types.Window_Size;
      Outbound_Space     : Natural) return Natural
   is
      Strm_Avail : Natural;
      Out_Avail  : Natural;
      Win_Limit  : Natural;
   begin
      if Buffered_Remaining = 0
        or else Conn_Send_Window = 0
        or else Stream_Send_Window <= 0
        or else Outbound_Space <= HTTP2.Types.Frame_Header_Size
      then
         return 0;
      end if;

      Strm_Avail := Natural (Stream_Send_Window);
      Out_Avail  := Outbound_Space - HTTP2.Types.Frame_Header_Size;
      Win_Limit  := Natural'Min (Conn_Send_Window, Strm_Avail);
      return Natural'Min
        (Buffered_Remaining,
         Natural'Min (Peer_Max_Frame, Natural'Min (Win_Limit, Out_Avail)));
   end Compute_Stream_Chunk_Size;

   procedure Advance_Step
     (Steps   : in out Step_Count_Type;
      Kind    : Action_Kind;
      Allowed : out Boolean)
   is
   begin
      if Kind in Action_Respond | Action_Stream_Response then
         Allowed := True;
      elsif Steps < Max_Steps_Per_Request then
         Steps   := Steps + 1;
         Allowed := True;
      else
         Allowed := False;
      end if;
   end Advance_Step;

end HTTP2_Webserver.Workflow;
