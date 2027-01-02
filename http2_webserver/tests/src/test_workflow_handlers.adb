--  Implementation of Test_Workflow_Handlers.

with HTTP2.HPACK;
with HTTP_Client.Types;
with PG_Wire.Frontend;

package body Test_Workflow_Handlers
  with SPARK_Mode => Off
is
   use HTTP2_Webserver.Workflow;

   procedure Build_Plain_Response
     (Status_Code : HTTP2_Router.Types.HTTP_Status_Code;
      Text        : String;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array);

   procedure Prepare_Simple_Query
     (Tag      : Interfaces.Unsigned_32;
      Next     : out Next_Action;
      PG_Query : in out PG_Wire.Types.Octet_Array);

   procedure Prepare_Fast_HTTP
     (Tag    : Interfaces.Unsigned_32;
      Target : String;
      Next   : out Next_Action);

   procedure Build_Plain_Response
     (Status_Code : HTTP2_Router.Types.HTTP_Status_Code;
      Text        : String;
      Next        : out Next_Action;
      Resp_Body   : out HTTP2.Types.Octet_Array)
   is
      Img : constant String := Natural'Image (Natural (Status_Code));
   begin
      Next := Default_Next_Action;
      Next.Kind        := Action_Respond;
      Next.HTTP_Status := Status_Code;
      Next.Resp_Headers := HTTP2.HPACK.Empty_Field_List;
      HTTP2.HPACK.Append_Field_String
        (Next.Resp_Headers, ":status", Img (Img'First + 1 .. Img'Last));
      HTTP2.HPACK.Append_Field_String
        (Next.Resp_Headers, "content-type", "text/plain");
      Resp_Body := [others => 0];
      for I in 0 .. Text'Length - 1 loop
         Resp_Body (Resp_Body'First + I) :=
           HTTP2.Types.Octet (Character'Pos (Text (Text'First + I)));
      end loop;
      Next.Resp_Body_Len := Text'Length;
   end Build_Plain_Response;

   procedure Prepare_Simple_Query
     (Tag      : Interfaces.Unsigned_32;
      Next     : out Next_Action;
      PG_Query : in out PG_Wire.Types.Octet_Array)
   is
      SQL : constant PG_Wire.Types.Octet_Array (1 .. 8) :=
        [Character'Pos ('S'), Character'Pos ('E'), Character'Pos ('L'),
         Character'Pos ('E'), Character'Pos ('C'), Character'Pos ('T'),
         Character'Pos (' '), Character'Pos ('1')];
      Len : PG_Wire.Types.Byte_Count;
      St  : PG_Wire.Types.Wire_Status;
   begin
      Next := Default_Next_Action;
      Next.Kind      := Action_Query_DB;
      Next.Query_Tag := Tag;
      PG_Wire.Frontend.Encode_Query (SQL, PG_Query, Len, St);
      pragma Unreferenced (St);
      Next.PG_Query_Len := Len;
   end Prepare_Simple_Query;

   procedure Prepare_Fast_HTTP
     (Tag    : Interfaces.Unsigned_32;
      Target : String;
      Next   : out Next_Action)
   is
      St1 : HTTP_Client.Types.Client_Status;
      St2 : HTTP_Client.Types.Client_Status;
   begin
      Next := Default_Next_Action;
      Next.Kind        := Action_Call_HTTP;
      Next.Request_Tag := Tag;
      Next.Out_Req     := HTTP_Client.Types.Empty_Request;
      HTTP_Client.Types.Make_Host ("127.0.0.1", Next.Out_Req.Host, St1);
      HTTP_Client.Types.Make_Target (Target, Next.Out_Req.Target, St2);
      pragma Unreferenced (St1, St2);
      Next.Out_Req.Port := HTTP_Upstream_Port;
      Next.Out_Body_Len := 0;
      Next.Timeout_Ms   := 2_000;
   end Prepare_Fast_HTTP;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Workflow_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced
        (Head, Req_Headers, Req_Trace, Req_Tracestate,
         Body_Overflowed, Out_Body);
   begin
      Resp_Body := [others => 0];
      --  Verify context starts cleanly wiped by the server (except when
      --  On_Request_Chunk accumulated streaming inbound DATA into Ctx).
      if Match.Handler /= Handler_Upload_Stream
        and then Ctx /= Empty_Workflow_Context
      then
         Build_Plain_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "dirty_ctx", Next, Resp_Body);
         return;
      end if;

      if Match.Handler = Handler_DB_Then_HTTP then
         Ctx.Route_Kind := 1;
         Ctx.Step_Trace := 1;
         Prepare_Simple_Query (1001, Next, PG_Query);
      elsif Match.Handler = Handler_HTTP_Then_DB then
         Ctx.Route_Kind := 2;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (2001, "/fast", Next);
      elsif Match.Handler = Handler_Infinite_Loop then
         Ctx.Route_Kind := 3;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (3001, "/fast", Next);
      elsif Match.Handler = Handler_Stream_Large then
         declare
            Hdrs : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
         begin
            Ctx.Route_Kind      := 4;
            Ctx.Stream_Total    := Stream_Large_Bytes;
            Ctx.Stream_Produced := 0;
            HTTP2.HPACK.Append_Field_String (Hdrs, ":status", "200");
            HTTP2.HPACK.Append_Field_String
              (Hdrs, "content-type", "application/octet-stream");
            Emit_Stream_Response
              (Status     => HTTP2_Router.Types.Status_200_OK,
               Headers    => Hdrs,
               Stream_Tag => Stream_Tag_Large,
               Next       => Next);
         end;
      elsif Match.Handler = Handler_Trace_Echo then
         Ctx.Route_Kind := 5;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (5001, "/trace", Next);
      elsif Match.Handler = Handler_Trace_Full then
         Ctx.Route_Kind := 5;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (5002, "/trace-full", Next);
      elsif Match.Handler = Handler_Stall_Deadline then
         Ctx.Route_Kind := 6;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (6001, "/stall", Next);
         Next.Timeout_Ms := 5_000;
      elsif Match.Handler = Handler_Upload_Stream then
         declare
            B_Img : constant String := Natural'Image (Ctx.Upload_Bytes);
            S_Img : constant String :=
              Interfaces.Unsigned_32'Image (Ctx.Upload_Sum);
         begin
            Build_Plain_Response
              (HTTP2_Router.Types.Status_200_OK,
               "bytes=" & B_Img (B_Img'First + 1 .. B_Img'Last)
               & ",sum=" & S_Img (S_Img'First + 1 .. S_Img'Last),
               Next, Resp_Body);
         end;
      elsif Match.Handler = Handler_JSON_Buffered then
         declare
            Body_Str : String (1 .. Request_Body'Length);
         begin
            for I in 0 .. Request_Body'Length - 1 loop
               Body_Str (1 + I) :=
                 Character'Val (Request_Body (Request_Body'First + I));
            end loop;
            Build_Plain_Response
              (HTTP2_Router.Types.Status_200_OK,
               "buffered=" & Body_Str, Next, Resp_Body);
         end;
      else
         Build_Plain_Response
           (HTTP2_Router.Types.Status_404_Not_Found,
            "unknown", Next, Resp_Body);
      end if;
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Workflow_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Query_Tag, PG_Bytes, Head_Only, PG_Query, Out_Body);
   begin
      Resp_Body := [others => 0];
      if not Outcome.Succeeded then
         Build_Plain_Response
           (Outcome.HTTP_Status, "db_failed", Next, Resp_Body);
         return;
      end if;

      Ctx.Saw_DB     := True;
      Ctx.Step_Trace := Ctx.Step_Trace + 1;

      if Ctx.Route_Kind = 1 then
         --  DB -> HTTP -> Respond
         Prepare_Fast_HTTP (1002, "/fast", Next);
      elsif Ctx.Route_Kind = 2 and then Ctx.Saw_HTTP then
         --  HTTP -> DB -> Respond
         Build_Plain_Response
           (HTTP2_Router.Types.Status_200_OK,
            "http+db-ok", Next, Resp_Body);
      else
         Build_Plain_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "bad_db_state", Next, Resp_Body);
      end if;
   end On_DB_Reply;

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Workflow_Context;
      Next          : out Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Request_Tag, Head_Only, Out_Body);
   begin
      Resp_Body := [others => 0];
      if Ctx.Route_Kind = 3 then
         --  Intentionally loop forever to verify Max_Steps_Per_Request -> 500
         Ctx.Step_Trace := Ctx.Step_Trace + 1;
         Prepare_Fast_HTTP (3001, "/fast", Next);
         return;
      end if;

      if not Outcome.Succeeded then
         Build_Plain_Response
           (HTTP2_Router.Types.HTTP_Status_Code (502),
            "http_failed", Next, Resp_Body);
         return;
      end if;

      if Ctx.Route_Kind = 5 then
         declare
            Echo_Str : String (1 .. Upstream_Body'Length);
         begin
            for I in 0 .. Upstream_Body'Length - 1 loop
               Echo_Str (1 + I) :=
                 Character'Val (Upstream_Body (Upstream_Body'First + I));
            end loop;
            Build_Plain_Response
              (HTTP2_Router.Types.Status_200_OK,
               Echo_Str, Next, Resp_Body);
            return;
         end;
      end if;

      Ctx.Saw_HTTP   := True;
      Ctx.Step_Trace := Ctx.Step_Trace + 1;

      if Ctx.Route_Kind = 1 and then Ctx.Saw_DB then
         --  DB -> HTTP -> Respond
         Build_Plain_Response
           (HTTP2_Router.Types.Status_200_OK,
            "db+http-ok", Next, Resp_Body);
      elsif Ctx.Route_Kind = 2 then
         --  HTTP -> DB -> Respond
         Prepare_Simple_Query (2002, Next, PG_Query);
      else
         Build_Plain_Response
           (HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "bad_http_state", Next, Resp_Body);
      end if;
   end On_HTTP_Reply;

   procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Workflow_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean)
   is
      use type Interfaces.Unsigned_32;
      Rem_Bytes : Natural;
      Take      : Natural;
   begin
      Chunk_Buf := [others => 0];
      if Stream_Tag /= Stream_Tag_Large
        or else Ctx.Stream_Produced >= Ctx.Stream_Total
      then
         Chunk_Len := 0;
         Done      := True;
         return;
      end if;

      Rem_Bytes := Ctx.Stream_Total - Ctx.Stream_Produced;
      Take      := Natural'Min (Rem_Bytes, Chunk_Buf'Length);
      for I in 0 .. Take - 1 loop
         Chunk_Buf (Chunk_Buf'First + I) :=
           HTTP2.Types.Octet ((Ctx.Stream_Produced + I) mod 251);
      end loop;
      Ctx.Stream_Produced := Ctx.Stream_Produced + Take;
      Chunk_Len           := Take;
      Done                := (Ctx.Stream_Produced >= Ctx.Stream_Total);
   end On_Stream_Chunk;

   procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Workflow_Context;
      Abort_Stream : out Boolean)
   is
      use type Interfaces.Unsigned_32;
      pragma Unreferenced (Head, Req_Headers, Is_Final);
   begin
      Abort_Stream := False;
      if Match.Handler /= Handler_Upload_Stream then
         return;
      end if;
      Ctx.Upload_Chunks := Ctx.Upload_Chunks + 1;
      for I in Chunk'Range loop
         Ctx.Upload_Bytes := Ctx.Upload_Bytes + 1;
         Ctx.Upload_Sum   :=
           (Ctx.Upload_Sum + Interfaces.Unsigned_32 (Chunk (I)))
           mod 1_000_000_007;
      end loop;
   end On_Request_Chunk;

end Test_Workflow_Handlers;
