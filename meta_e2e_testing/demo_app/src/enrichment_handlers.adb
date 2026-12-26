--  Pure SPARK Gold implementation of Enrichment_Handlers.

with Interfaces;
with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;
with HTTP2_Router.Auth;      use HTTP2_Router.Auth;
with HTTP2_Router.JSON_Glue; use HTTP2_Router.JSON_Glue;

package body Enrichment_Handlers
  with SPARK_Mode => On
is
   package Subject_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Subject_Len);

   package Title_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Title_Len);

   package Body_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Body_Text_Len);

   package Tag_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Tag_Len);

   type Enrich_Request_DTO is record
      Subject        : Subject_Strings.Bounded_String :=
        Subject_Strings.Empty_String;
      Title          : Title_Strings.Bounded_String   :=
        Title_Strings.Empty_String;
      Body_Text      : Body_Strings.Bounded_String    :=
        Body_Strings.Empty_String;
      Simulate_Error : Boolean                        := False;
   end record;

   Default_Enrich_Request : constant Enrich_Request_DTO :=
     (Subject        => Subject_Strings.Empty_String,
      Title          => Title_Strings.Empty_String,
      Body_Text      => Body_Strings.Empty_String,
      Simulate_Error => False);

   type Enrich_Response_DTO is record
      Subject        : Subject_Strings.Bounded_String :=
        Subject_Strings.Empty_String;
      Title          : Title_Strings.Bounded_String   :=
        Title_Strings.Empty_String;
      Enrichment_Tag : Tag_Strings.Bounded_String     :=
        Tag_Strings.Empty_String;
      Risk_Score     : Natural                        := 0;
      Word_Count     : Natural                        := 0;
   end record;

   Default_Enrich_Response : constant Enrich_Response_DTO :=
     (Subject        => Subject_Strings.Empty_String,
      Title          => Title_Strings.Empty_String,
      Enrichment_Tag => Tag_Strings.Empty_String,
      Risk_Score     => 0,
      Word_Count     => 0);

   procedure Decode_Enrich_Request
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Enrich_Request_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_Enrich_Request
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Enrich_Request_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, 3 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_Enrich_Request;
      Init_Tracker (Tracker, Field_Count => 4, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 4);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "subject") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Subject_Strings.Decode (Input, State, Value.Subject, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "title") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Title_Strings.Decode (Input, State, Value.Title, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "body") then
            Mark_Field_Seen (Tracker, 3, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Body_Strings.Decode (Input, State, Value.Body_Text, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "simulate_error") then
            Mark_Field_Seen (Tracker, 4, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Bool (Input, State, Value.Simulate_Error, Status);
            if not Is_OK (Status) then
               return;
            end if;
         else
            Handle_Unknown_Field (Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
         end if;
      end loop;

      Validate_Required_Fields (Tracker, Input, State, Status);
   end Decode_Enrich_Request;

   procedure Encode_Enrich_Response
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Enrich_Response_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Encode_Enrich_Response
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Enrich_Response_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Write_String_Field
        (State, Output, "served_by", "vault_enrichment", Status);
      if not Is_OK (Status) then
         return;
      end if;
      Subject_Strings.Encode_Field
        (State, Output, "subject", Value.Subject, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Title_Strings.Encode_Field
        (State, Output, "title", Value.Title, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Tag_Strings.Encode_Field
        (State, Output, "enrichment_tag", Value.Enrichment_Tag, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Write_Int64_Field
        (State, Output, "risk_score",
         Interfaces.Integer_64 (Value.Risk_Score), Status);
      if not Is_OK (Status) then
         return;
      end if;
      Write_Int64_Field
        (State, Output, "word_count",
         Interfaces.Integer_64 (Value.Word_Count), Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_Enrich_Response;

   procedure Write_Enrich_Response is new Encode_Typed_Response
     (Response_Type    => Enrich_Response_DTO,
      Default_Response => Default_Enrich_Response,
      Encode_Response  => Encode_Enrich_Response);

   function Count_Words (Text : Body_Strings.Bounded_String) return Natural;

   function Count_Words (Text : Body_Strings.Bounded_String) return Natural is
      Count   : Natural := 0;
      In_Word : Boolean := False;
      B       : Interfaces.Unsigned_8;
      use type Interfaces.Unsigned_8;
   begin
      for I in 1 .. Text.Length loop
         pragma Loop_Invariant (Count <= I - 1);
         B := Text.Data (I);
         if B = Character'Pos (' ')
           or else B = 9
           or else B = 10
           or else B = 13
         then
            In_Word := False;
         elsif not In_Word then
            Count   := Count + 1;
            In_Word := True;
         end if;
      end loop;
      return Count;
   end Count_Words;

   procedure Build_Enrichment_Routes (Table : out Route_Table) is
      OK : Boolean;
   begin
      HTTP2_Webserver.App.Build_Probe_Route_Table (Table);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => Internal_Enrich_Path,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_Internal_Enrich,
            Max_Body_Bytes => Max_Enrich_Body_Bytes,
            Auth_Policy    => Public_Route_Policy),
         OK);
      pragma Assert (OK);
   end Build_Enrichment_Routes;

   procedure Handle_Enrich_Request
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Headers         : out HTTP2.HPACK.Field_List;
      Body_Buf        : out HTTP2.Types.Octet_Array;
      Body_Len        : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Outcome   : JSON_Precheck_Outcome;
      Bind_S    : JSON_Binder.Types.Bind_Status;
      Enc_S     : JSON_Binder.Types.Bind_Status;
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
      Req       : Enrich_Request_DTO;
      Resp      : Enrich_Response_DTO;
      Tag_S     : JSON_Binder.Types.Bind_Status;
   begin
      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Enrich_Body_Bytes,
         Check_Content_Type => True,
         Outcome            => Outcome,
         HTTP_Status        => HTTP_Status,
         Bind_Err           => Bind_S);

      if Outcome /= Precheck_OK then
         Build_JSON_Error_Response
           (HTTP_Status, Bind_S, Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;

      declare
         JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_Enrich_Body_Bytes);
         Dec_St   : JSON_Binder.Decoder.Decoder_State;
      begin
         if Request_Body'Length > Max_Enrich_Body_Bytes then
            HTTP_Status := Status_413_Payload_Too_Large;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP_Status, "payload_too_large",
               Head_Only, Headers, Body_Buf, Body_Len);
            return;
         end if;

         Copy_HTTP2_To_JSON (Request_Body, JSON_Buf, Request_Body'Length);
         JSON_Binder.Decoder.Initialize
           (Dec_St, JSON_Buf (1 .. Request_Body'Length));
         Decode_Enrich_Request
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, Req, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only, Headers, Body_Buf, Body_Len);
            return;
         end if;

         JSON_Binder.Decoder.Finish_Document
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) or else Dec_St.Failed then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only, Headers, Body_Buf, Body_Len);
            return;
         end if;
      end;

      if Req.Simulate_Error then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "upstream_simulated_failure",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;

      Resp.Subject    := Req.Subject;
      Resp.Title      := Req.Title;
      Resp.Word_Count := Count_Words (Req.Body_Text);
      Resp.Risk_Score :=
        ((Req.Title.Length + Req.Body_Text.Length) mod 97) + 1;

      if Req.Body_Text.Length = 0 then
         Tag_Strings.From_String ("empty-note", Resp.Enrichment_Tag, Tag_S);
      elsif Req.Title.Length > 32 then
         Tag_Strings.From_String ("detailed", Resp.Enrichment_Tag, Tag_S);
      else
         Tag_Strings.From_String ("standard", Resp.Enrichment_Tag, Tag_S);
      end if;
      if not JSON_Binder.Types.Is_OK (Tag_S) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "tag_encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;

      Write_Enrich_Response
        (Value             => Resp,
         Status_Code       => Status_200_OK,
         Head_Only         => Head_Only,
         Response_Headers  => Headers,
         Response_Body     => Body_Buf,
         Response_Body_Len => Body_Len,
         HTTP_Status       => HTTP_Status,
         Encode_Status     => Enc_S);
      pragma Assert (JSON_Binder.Types.Is_OK (Enc_S) or else Body_Len >= 0);
   end Handle_Enrich_Request;

end Enrichment_Handlers;
