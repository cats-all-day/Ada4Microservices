--  SPARK Gold implementation of Vault_Callbacks delegating all workflow
--  orchestration to pure SPARK Gold Vault_Reducer.Step.

with HTTP2_Webserver.App;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.POSIX;
with Vault_Handlers;
with Vault_Workflows;

package body Vault_Callbacks
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Bookends;
   use HTTP2_Webserver.Workflow;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_64;

   Cfg : Vault_Reducer.Upstream_Config :=
     Vault_Reducer.Default_Upstream_Config;

   Empty_HTTP_Bytes : constant HTTP2.Types.Octet_Array (1 .. 0) :=
     [others => 0];
   Empty_PG_Bytes   : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
     [others => 0];

   procedure Configure_Upstreams is
      Buf      : String (1 .. HTTP2_Webserver.Config.Max_Config_Text);
      Len      : Natural;
      Found    : Boolean;
      Port_Val : HTTP2_Webserver.Config.Port_Number;
      OK       : Boolean;
   begin
      HTTP2_Webserver.POSIX.Get_Env_Var ("MAILPIT_HOST", Buf, Len, Found);
      if Found and then Len > 0 then
         Cfg.Mailpit_Host :=
           HTTP2_Webserver.Config.Make_Config_String (Buf (1 .. Len));
      end if;

      HTTP2_Webserver.POSIX.Get_Env_Var ("MAILPIT_PORT", Buf, Len, Found);
      if Found then
         HTTP2_Webserver.Config.Parse_Port (Buf (1 .. Len), Port_Val, OK);
         if OK then
            Cfg.Mailpit_Port := Port_Val;
         end if;
      end if;

      HTTP2_Webserver.POSIX.Get_Env_Var ("ENRICHMENT_HOST", Buf, Len, Found);
      if Found and then Len > 0 then
         Cfg.Enrichment_Host :=
           HTTP2_Webserver.Config.Make_Config_String (Buf (1 .. Len));
      end if;

      HTTP2_Webserver.POSIX.Get_Env_Var ("ENRICHMENT_PORT", Buf, Len, Found);
      if Found then
         HTTP2_Webserver.Config.Parse_Port (Buf (1 .. Len), Port_Val, OK);
         if OK then
            Cfg.Enrichment_Port := Port_Val;
         end if;
      end if;
   end Configure_Upstreams;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String;

   function Path_To_String
     (P : HTTP2_Router.Types.Bounded_Path) return String
   is
      S : String (1 .. P.Length) := [others => ' '];
   begin
      for I in 1 .. P.Length loop
         S (I) := Character'Val (P.Data (I));
      end loop;
      return S;
   end Path_To_String;

   procedure On_Request_Enter
     (Req      : Bookend_Request_Info;
      Decision : out Bookend_Enter_Decision)
   is
      Path_Str : constant String := Path_To_String (Req.Path);
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "vault_bookend_enter",
         Path_Str);
      if Path_Str = Vault_Handlers.Path_Bookend_Blocked then
         Decision :=
           Short_Circuit_Decision
             (HTTP2_Router.Types.Status_403_Forbidden, "bookend_blocked");
      else
         Decision := Pass_Through_Decision;
      end if;
   end On_Request_Enter;

   procedure On_Response_Emit (Resp : Bookend_Response_Info) is
   begin
      HTTP2_Webserver.Logger.Log_Event
        (HTTP2_Webserver.Logger.Severity_INFO,
         "vault_bookend_exit",
         Path_To_String (Resp.Path)
         & " status="
         & HTTP2_Router.Types.Format_Status_Code (Resp.HTTP_Status)
         & (if Resp.Short_Circuited then " short_circuited=true"
            else " short_circuited=false"));
   end On_Response_Emit;

   procedure On_Request
     (Match           : HTTP2_Router.Dispatch.Match_Result;
      Head            : HTTP2_Router.Types.Request_Head;
      Req_Headers     : HTTP2.HPACK.Field_List;
      Req_Trace       : HTTP2_Webserver.Traceparent.Trace_Context;
      Req_Tracestate  : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Ctx             : in out Vault_Context;
      Next            : out Next_Action;
      Resp_Body       : out HTTP2.Types.Octet_Array;
      PG_Query        : in out PG_Wire.Types.Octet_Array;
      Out_Body        : in out HTTP2.Types.Octet_Array)
   is
      pragma Unreferenced (Req_Trace, Req_Tracestate);
      Now_Raw : constant Interfaces.Integer_64 :=
        HTTP2_Webserver.POSIX.Current_Unix_Seconds;
      Ent     : Vault_Reducer.Entropy_Bundle := Vault_Reducer.Empty_Entropy;
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];

      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes
        or else PG_Query'Length < HTTP2_Webserver.Config.Max_DB_Query_Bytes
        or else Out_Body'Length <
                  HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
      then
         return;
      end if;

      if not Vault_Reducer.Context_Invariant (Ctx) then
         Ctx := Empty_Vault_Context;
      end if;

      if Match.Handler = Vault_Handlers.Handler_OTP_Request then
         declare
            Id_Rnd   : PG_Wire.Types.Octet_Array (1 .. 16);
            Sec_Rnd  : PG_Wire.Types.Octet_Array (1 .. 32);
            Rnd_OK_1 : Boolean;
            Rnd_OK_2 : Boolean;
         begin
            HTTP2_Webserver.POSIX.Read_Random_Bytes (Id_Rnd, Rnd_OK_1);
            HTTP2_Webserver.POSIX.Read_Random_Bytes (Sec_Rnd, Rnd_OK_2);
            if Rnd_OK_1 and then Rnd_OK_2 then
               Ent.Has_OTP_Entropy := True;
               for I in Ent.Id_Entropy'Range loop
                  Ent.Id_Entropy (I) := Id_Rnd (I);
               end loop;
               for I in Ent.Secret_Entropy'Range loop
                  Ent.Secret_Entropy (I) := Sec_Rnd (I);
               end loop;
            end if;
         end;
      end if;

      Vault_Reducer.Step
        (Cfg         => Cfg,
         Event       =>
           (Kind            => Vault_Workflows.Event_Request,
            Match           => Match,
            Head            => Head,
            Body_Overflowed => Body_Overflowed,
            Now             => (if Now_Raw >= 0 then Now_Raw else 0),
            Req_Entropy     => Ent),
         Req_Headers => Req_Headers,
         In_Bytes    => Request_Body,
         PG_Bytes    => Empty_PG_Bytes,
         Ctx         => Ctx,
         Next        => Next,
         Resp_Body   => Resp_Body,
         PG_Query    => PG_Query,
         Out_Body    => Out_Body);
   end On_Request;

   procedure On_DB_Reply
     (Query_Tag : Interfaces.Unsigned_32;
      Outcome   : DB_Outcome;
      PG_Bytes  : PG_Wire.Types.Octet_Array;
      Head_Only : Boolean;
      Ctx       : in out Vault_Context;
      Next      : out Next_Action;
      Resp_Body : out HTTP2.Types.Octet_Array;
      PG_Query  : in out PG_Wire.Types.Octet_Array;
      Out_Body  : in out HTTP2.Types.Octet_Array)
   is
      Ent : Vault_Reducer.Entropy_Bundle := Vault_Reducer.Empty_Entropy;
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];

      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes
        or else PG_Query'Length < HTTP2_Webserver.Config.Max_DB_Query_Bytes
        or else Out_Body'Length <
                  HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
      then
         return;
      end if;

      if not Vault_Reducer.Context_Invariant (Ctx) then
         Ctx := Empty_Vault_Context;
      end if;

      if Query_Tag = Vault_Workflows.Step_Tag
                       (Vault_Workflows.Step_OTP_Update_OK)
      then
         declare
            Rnd    : PG_Wire.Types.Octet_Array (1 .. 32);
            Rnd_OK : Boolean;
         begin
            HTTP2_Webserver.POSIX.Read_Random_Bytes (Rnd, Rnd_OK);
            if Rnd_OK then
               Ent.Has_Session_Entropy := True;
               for I in Ent.Session_Entropy'Range loop
                  Ent.Session_Entropy (I) := Rnd (I);
               end loop;
            end if;
         end;
      end if;

      Vault_Reducer.Step
        (Cfg         => Cfg,
         Event       =>
           (Kind       => Vault_Workflows.Event_DB_Reply,
            Query_Tag  => Query_Tag,
            DB_Res     => Outcome,
            DB_Head    => Head_Only,
            DB_Entropy => Ent),
         Req_Headers => HTTP2.HPACK.Empty_Field_List,
         In_Bytes    => Empty_HTTP_Bytes,
         PG_Bytes    => PG_Bytes,
         Ctx         => Ctx,
         Next        => Next,
         Resp_Body   => Resp_Body,
         PG_Query    => PG_Query,
         Out_Body    => Out_Body);
   end On_DB_Reply;

   procedure On_HTTP_Reply
     (Request_Tag   : Interfaces.Unsigned_32;
      Outcome       : HTTP_Outcome;
      Upstream_Body : HTTP2.Types.Octet_Array;
      Head_Only     : Boolean;
      Ctx           : in out Vault_Context;
      Next          : out Next_Action;
      Resp_Body     : out HTTP2.Types.Octet_Array;
      PG_Query      : in out PG_Wire.Types.Octet_Array;
      Out_Body      : in out HTTP2.Types.Octet_Array)
   is
   begin
      Next      := Default_Next_Action;
      Resp_Body := [others => 0];

      if Resp_Body'Length < HTTP2_Webserver.App.Max_JSON_Resp_Bytes
        or else PG_Query'Length < HTTP2_Webserver.Config.Max_DB_Query_Bytes
        or else Out_Body'Length <
                  HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
      then
         return;
      end if;

      if not Vault_Reducer.Context_Invariant (Ctx) then
         Ctx := Empty_Vault_Context;
      end if;

      Vault_Reducer.Step
        (Cfg         => Cfg,
         Event       =>
           (Kind        => Vault_Workflows.Event_HTTP_Reply,
            Request_Tag => Request_Tag,
            HTTP_Res    => Outcome,
            HTTP_Head   => Head_Only),
         Req_Headers => HTTP2.HPACK.Empty_Field_List,
         In_Bytes    => Upstream_Body,
         PG_Bytes    => Empty_PG_Bytes,
         Ctx         => Ctx,
         Next        => Next,
         Resp_Body   => Resp_Body,
         PG_Query    => PG_Query,
         Out_Body    => Out_Body);
   end On_HTTP_Reply;

   procedure On_Stream_Chunk
     (Stream_Tag : Interfaces.Unsigned_32;
      Ctx        : in out Vault_Context;
      Chunk_Buf  : out HTTP2.Types.Octet_Array;
      Chunk_Len  : out Natural;
      Done       : out Boolean)
   is
      pragma Unreferenced (Stream_Tag, Ctx);
   begin
      Chunk_Buf := [others => 0];
      Chunk_Len := 0;
      Done      := True;
   end On_Stream_Chunk;

   procedure On_Request_Chunk
     (Match        : HTTP2_Router.Dispatch.Match_Result;
      Head         : HTTP2_Router.Types.Request_Head;
      Req_Headers  : HTTP2.HPACK.Field_List;
      Chunk        : HTTP2.Types.Octet_Array;
      Is_Final     : Boolean;
      Ctx          : in out Vault_Context;
      Abort_Stream : out Boolean)
   is
      pragma Unreferenced (Match, Head, Req_Headers, Chunk, Is_Final, Ctx);
   begin
      Abort_Stream := False;
   end On_Request_Chunk;

end Vault_Callbacks;
