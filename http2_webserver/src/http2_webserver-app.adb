--  Pure SPARK Gold implementation of HTTP2_Webserver.App.

with Interfaces;
with HTTP2.Fields;
with HTTP2_Router.JSON_Glue; use HTTP2_Router.JSON_Glue;

package body HTTP2_Webserver.App
  with SPARK_Mode => On
is
   procedure Build_Error_JSON
     (Status      : HTTP_Status_Code;
      Code        : String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes
                  and then Code'Length <= 64,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then Headers.Arena_Len <= 128
                  and then (if Head_Only then Body_Len = 0);

   procedure Build_Error_JSON
     (Status      : HTTP_Status_Code;
      Code        : String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
   is
      Prefix : constant String := "{""error"":""";
      Suffix : constant String := """}";
      Total  : constant Natural := Prefix'Length + Code'Length + Suffix'Length;
   begin
      Body_Buf := [others => 0];
      Build_JSON_Response_Headers
        (Status, Interfaces.Unsigned_64 (Total), Headers);
      if Head_Only then
         Body_Len := 0;
         return;
      end if;

      Copy_String_To_HTTP2 (Prefix, Body_Buf);
      Copy_String_To_HTTP2
        (Code, Body_Buf (Body_Buf'First + Prefix'Length .. Body_Buf'Last));
      Copy_String_To_HTTP2
        (Suffix,
         Body_Buf
           (Body_Buf'First + Prefix'Length + Code'Length .. Body_Buf'Last));
      Body_Len := Total;
   end Build_Error_JSON;

   procedure Copy_To_Header_Text
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Bounded_Header_Text);

   procedure Copy_To_Header_Text
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Bounded_Header_Text)
   is
      N : constant Natural := Natural'Min (Src'Length, Max_Header_Text_Length);
   begin
      Dst := Empty_Header_Text;
      for I in 0 .. N - 1 loop
         Dst.Data (1 + I) := Src (Src'First + I);
      end loop;
      Dst.Length := N;
   end Copy_To_Header_Text;

   procedure Copy_To_Bounded_Path
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Bounded_Path);

   procedure Copy_To_Bounded_Path
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Bounded_Path)
   is
      N : constant Natural := Natural'Min (Src'Length, Max_Path_Length);
   begin
      Dst := Empty_Path;
      for I in 0 .. N - 1 loop
         Dst.Data (1 + I) := Src (Src'First + I);
      end loop;
      Dst.Length := N;
   end Copy_To_Bounded_Path;

   procedure Extract_Leftmost_XFF
     (Val   : HTTP2.Types.Octet_Array;
      Dst   : out Bounded_Header_Text;
      Found : out Boolean);

   procedure Extract_Leftmost_XFF
     (Val   : HTTP2.Types.Octet_Array;
      Dst   : out Bounded_Header_Text;
      Found : out Boolean)
   is
      use type HTTP2.Types.Octet;
      First_Idx : Natural := Val'First;
      Last_Idx  : Natural := Val'Last;
      Comma_Pos : Natural := 0;
   begin
      Dst   := Empty_Header_Text;
      Found := False;

      if Val'Length = 0 then
         return;
      end if;

      for I in Val'Range loop
         if Val (I) = Character'Pos (',') then
            Comma_Pos := I;
            exit;
         end if;
      end loop;

      if Comma_Pos > 0 then
         if Comma_Pos = Val'First then
            return;
         end if;
         Last_Idx := Comma_Pos - 1;
      end if;

      while First_Idx <= Last_Idx
        and then (Val (First_Idx) = Character'Pos (' ')
                  or else Val (First_Idx) = 9)
      loop
         pragma Loop_Invariant (First_Idx >= Val'First);
         pragma Loop_Invariant (Last_Idx <= Val'Last);
         pragma Loop_Variant (Increases => First_Idx);
         First_Idx := First_Idx + 1;
      end loop;

      if First_Idx > Last_Idx then
         return;
      end if;

      while Last_Idx > First_Idx
        and then (Val (Last_Idx) = Character'Pos (' ')
                  or else Val (Last_Idx) = 9)
      loop
         pragma Loop_Invariant (First_Idx in Val'Range);
         pragma Loop_Invariant (Last_Idx in First_Idx .. Val'Last);
         pragma Loop_Variant (Decreases => Last_Idx);
         Last_Idx := Last_Idx - 1;
      end loop;

      Copy_To_Header_Text (Val (First_Idx .. Last_Idx), Dst);
      Found := Dst.Length > 0;
   end Extract_Leftmost_XFF;

   procedure Extract_Request_Metadata
     (Fields : HTTP2.HPACK.Field_List;
      Meta   : out Request_Metadata)
   is
   begin
      Meta := Empty_Request_Metadata;

      for I in 1 .. Fields.Count loop
         pragma Loop_Invariant
           (if Meta.Has_Tracestate then
              Traceparent.Is_Valid_Tracestate (Meta.Tracestate));
         declare
            Name : constant HTTP2.Types.Octet_Array :=
              HTTP2.HPACK.Field_Name (Fields, I);
            Val  : constant HTTP2.Types.Octet_Array :=
              HTTP2.HPACK.Field_Value (Fields, I);
         begin
            if HTTP2.Fields.Octets_Equal_String (Name, ":method") then
               Copy_To_Header_Text (Val, Meta.Raw_Method);
            elsif HTTP2.Fields.Octets_Equal_String (Name, ":path") then
               Copy_To_Bounded_Path (Val, Meta.Raw_Path);
            elsif not Meta.Has_XFF
              and then HTTP2.Fields.Octets_Equal_String
                         (Name, "x-forwarded-for")
            then
               Extract_Leftmost_XFF (Val, Meta.XFF_Client, Meta.Has_XFF);
            elsif not Meta.Has_Request_ID
              and then HTTP2.Fields.Octets_Equal_String (Name, "x-request-id")
            then
               if Val'Length > 0 then
                  Copy_To_Header_Text (Val, Meta.Request_ID);
                  Meta.Has_Request_ID := Meta.Request_ID.Length > 0;
               end if;
            elsif not Meta.Has_Trace
              and then HTTP2.Fields.Octets_Equal_String
                         (Name, "x-cloud-trace-context")
            then
               if Val'Length > 0 then
                  Copy_To_Header_Text (Val, Meta.Trace_Context);
                  Meta.Has_Trace := Meta.Trace_Context.Length > 0;
               end if;
            elsif not Meta.Has_Traceparent
              and then HTTP2.Fields.Octets_Equal_String
                         (Name, "traceparent")
            then
               declare
                  Parsed : Traceparent.Trace_Context;
                  OK     : Boolean;
               begin
                  Traceparent.Parse (Val, Parsed, OK);
                  if OK then
                     Meta.Has_Traceparent := True;
                     Meta.Traceparent_Ctx := Parsed;
                  end if;
               end;
            elsif not Meta.Has_Tracestate
              and then HTTP2.Fields.Octets_Equal_String
                         (Name, "tracestate")
            then
               declare
                  Parsed_TS : Traceparent.Bounded_Tracestate;
                  TS_OK     : Boolean;
               begin
                  Traceparent.Parse_Tracestate (Val, Parsed_TS, TS_OK);
                  if TS_OK then
                     Meta.Has_Tracestate := True;
                     Meta.Tracestate     := Parsed_TS;
                  end if;
               end;
            end if;
         end;
      end loop;

      --  Per W3C Trace Context Level 1, discard tracestate whenever the
      --  inbound traceparent is missing or invalid.
      if not Meta.Has_Traceparent then
         Meta.Has_Tracestate := False;
         Meta.Tracestate     := Traceparent.Empty_Tracestate;
      end if;
   end Extract_Request_Metadata;

   procedure Resolve_Client_Key
     (Meta      : Request_Metadata;
      Peer_Addr : String;
      Key       : out Rate_Limiter.Types.Rate_Key)
   is
   begin
      if Meta.Has_XFF and then Meta.XFF_Client.Length > 0 then
         declare
            Buf : Rate_Limiter.Types.Octet_Array
              (1 .. Meta.XFF_Client.Length) := [others => 0];
         begin
            for I in 1 .. Meta.XFF_Client.Length loop
               Buf (I) := Rate_Limiter.Types.Octet (Meta.XFF_Client.Data (I));
            end loop;
            Key := Rate_Limiter.Types.Make_Key_Octets (Buf);
         end;
      elsif Peer_Addr'Length in 1 .. Rate_Limiter.Types.Max_Key_Length then
         Key := Rate_Limiter.Types.Make_Key (Peer_Addr);
      else
         Key := Rate_Limiter.Types.Make_Key ("unknown");
      end if;
   end Resolve_Client_Key;

   procedure Build_Rate_Limit_Response
     (Retry_After : Positive;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
   is
      Prefix    : constant String :=
        "{""error"":""rate_limited"",""retry_after"":";
      Suffix    : constant String := "}";
      Retry_Oct : HTTP2.Types.Octet_Array (1 .. 20);
      Retry_Len : Natural;
      Total     : Natural;
   begin
      Body_Buf := [others => 0];
      Format_UInt64_Decimal
        (Interfaces.Unsigned_64 (Retry_After), Retry_Oct, Retry_Len);
      Total := Prefix'Length + Retry_Len + Suffix'Length;

      Build_JSON_Response_Headers
        (Status_429_Too_Many_Requests,
         Interfaces.Unsigned_64 (Total),
         Headers);
      Append_Header_Octets
        (Headers, "retry-after", Retry_Oct (1 .. Retry_Len));

      if Head_Only then
         Body_Len := 0;
         return;
      end if;

      Copy_String_To_HTTP2 (Prefix, Body_Buf);
      for I in 0 .. Retry_Len - 1 loop
         Body_Buf (Body_Buf'First + Prefix'Length + I) := Retry_Oct (1 + I);
      end loop;
      Copy_String_To_HTTP2
        (Suffix, Body_Buf (Body_Buf'First + Prefix'Length + Retry_Len ..
                           Body_Buf'Last));
      Body_Len := Total;
   end Build_Rate_Limit_Response;

   procedure Build_Probe_Route_Table (Table : out Route_Table) is
      OK : Boolean;
   begin
      Table := Empty_Route_Table;
      Add_Route (Table, Liveness_Route, OK);
      pragma Assert (OK);
      Add_Route (Table, Readiness_Route, OK);
      pragma Assert (OK);
   end Build_Probe_Route_Table;

   function Compute_Readiness
     (Shutting_Down : Boolean;
      PG_Enabled    : Boolean;
      Pool          : PG_Pooler.Pool.Pool_State;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return Readiness_State
   is
      Active_PG : constant Natural :=
        Natural (PG_Pooler.Pool.Active_Server_Count (Pool));
      Idle_PG   : constant Natural :=
        Natural (PG_Pooler.Pool.Idle_Server_Count (Pool));
      DB_OK     : constant Boolean := not PG_Enabled or else Active_PG > 0;
   begin
      return
        (Shutting_Down        => Shutting_Down,
         Pool_Ready           => DB_OK,
         Backend_Ready        => DB_OK,
         Active_Connections   => Active_HTTP,
         Max_Connections      => Max_HTTP,
         Available_Pool_Slots => Idle_PG);
   end Compute_Readiness;

   procedure Build_Service_Error_Response
     (Status      : HTTP_Status_Code;
      Code        : String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
   is
   begin
      Build_Error_JSON (Status, Code, Head_Only, Headers, Body_Buf, Body_Len);
   end Build_Service_Error_Response;

end HTTP2_Webserver.App;
