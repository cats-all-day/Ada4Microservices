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
     (Tag  : Interfaces.Unsigned_32;
      Next : out Next_Action);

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
      Next.Resp_Headers.Count := 2;
      Next.Resp_Headers.Items (1) :=
        HTTP2.HPACK.Make_Field_From_String
          (":status", Img (Img'First + 1 .. Img'Last));
      Next.Resp_Headers.Items (2) :=
        HTTP2.HPACK.Make_Field_From_String ("content-type", "text/plain");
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
     (Tag  : Interfaces.Unsigned_32;
      Next : out Next_Action)
   is
      St1 : HTTP_Client.Types.Client_Status;
      St2 : HTTP_Client.Types.Client_Status;
   begin
      Next := Default_Next_Action;
      Next.Kind        := Action_Call_HTTP;
      Next.Request_Tag := Tag;
      Next.Out_Req     := HTTP_Client.Types.Empty_Request;
      HTTP_Client.Types.Make_Host ("127.0.0.1", Next.Out_Req.Host, St1);
      HTTP_Client.Types.Make_Target ("/fast", Next.Out_Req.Target, St2);
      pragma Unreferenced (St1, St2);
      Next.Out_Req.Port := HTTP_Upstream_Port;
      Next.Out_Body_Len := 0;
      Next.Timeout_Ms   := 2_000;
   end Prepare_Fast_HTTP;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Workflow_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Head, Request_Body, Body_Overflowed, Out_Body);
   begin
      Resp_Body := [others => 0];
      --  Verify context starts cleanly wiped by the server!
      if Ctx /= Empty_Workflow_Context then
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
         Prepare_Fast_HTTP (2001, Next);
      elsif Match.Handler = Handler_Infinite_Loop then
         Ctx.Route_Kind := 3;
         Ctx.Step_Trace := 1;
         Prepare_Fast_HTTP (3001, Next);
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
         Prepare_Fast_HTTP (1002, Next);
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
      pragma Unreferenced (Request_Tag, Upstream_Body, Head_Only, Out_Body);
   begin
      Resp_Body := [others => 0];
      if Ctx.Route_Kind = 3 then
         --  Intentionally loop forever to verify Max_Steps_Per_Request -> 500
         Ctx.Step_Trace := Ctx.Step_Trace + 1;
         Prepare_Fast_HTTP (3001, Next);
         return;
      end if;

      if not Outcome.Succeeded then
         Build_Plain_Response
           (HTTP2_Router.Types.HTTP_Status_Code (502),
            "http_failed", Next, Resp_Body);
         return;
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

end Test_Workflow_Handlers;
