--  Pure SPARK Gold implementation of Vault_Handlers.

with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;
with HTTP2_Router.Auth;      use HTTP2_Router.Auth;
with HTTP2_Router.JSON_Glue; use HTTP2_Router.JSON_Glue;
with App_Session_Management.Cookies;
with One_Time_Code.Types;
with Vault_Auth;

package body Vault_Handlers
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_64;
   use type HTTP_Client.Types.Client_Status;

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String
     with Post => Subject_To_String'Result'Length = S.Length;

   function Subject_To_String
     (S : App_Auth.Types.Bounded_Subject) return String
   is
      Res : String (1 .. S.Length) := [others => ' '];
   begin
      for I in 1 .. S.Length loop
         Res (I) := Character'Val (S.Data (I));
      end loop;
      return Res;
   end Subject_To_String;

   function Is_Valid_Email (E : Email_Strings.Bounded_String) return Boolean;

   function Is_Valid_Email (E : Email_Strings.Bounded_String) return Boolean is
      Has_At : Boolean := False;
      B      : Interfaces.Unsigned_8;
   begin
      if E.Length < 3 then
         return False;
      end if;
      for I in 1 .. E.Length loop
         B := E.Data (I);
         if not One_Time_Code.Types.Is_Visible_ASCII_No_Space (B) then
            return False;
         end if;
         if B = Character'Pos ('@') and then I > 1 and then I < E.Length then
            Has_At := True;
         end if;
      end loop;
      return Has_At;
   end Is_Valid_Email;

   procedure Build_Vault_Routes (Table : out Route_Table) is
      Items_Pipe : constant Route_Pipeline := Vault_Auth.Build_Items_Pipeline;
      Admin_Pipe : constant Route_Pipeline := Vault_Auth.Build_Admin_Pipeline;
      Me_Pipe    : constant Route_Pipeline := Vault_Auth.Build_Me_Pipeline;
      OK         : Boolean;
   begin
      HTTP2_Webserver.App.Build_Probe_Route_Table (Table);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => Path_Schema_Validate,
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_Schema_Validate,
            Auth_Policy => Public_Route_Policy),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => Path_OTP_Request,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_OTP_Request,
            Max_Body_Bytes => Max_Demo_Body_Bytes,
            Auth_Policy    => Public_Route_Policy),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => Path_OTP_Verify,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_OTP_Verify,
            Max_Body_Bytes => Max_Demo_Body_Bytes,
            Auth_Policy    => Public_Route_Policy),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => Path_Logout,
            Methods     => Single_Method (Method_POST),
            Target      => Target_Handler,
            Handler     => Handler_Logout,
            Auth_Policy => Authenticated_Route_Policy),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => Path_Me,
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_Me,
            Auth_Policy => Me_Pipe.During_Auth,
            Before_Auth => Me_Pipe.Before_Auth,
            After_Auth  => Me_Pipe.After_Auth),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => Path_Items,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_Create_Item,
            Max_Body_Bytes => Max_Demo_Body_Bytes,
            Auth_Policy    => Items_Pipe.During_Auth,
            Before_Auth    => Items_Pipe.Before_Auth,
            After_Auth     => Items_Pipe.After_Auth),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => Path_Admin_Audit,
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_Admin_Audit,
            Auth_Policy => Admin_Pipe.During_Auth,
            Before_Auth => Admin_Pipe.Before_Auth,
            After_Auth  => Admin_Pipe.After_Auth),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => Path_Bookend_Blocked,
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_Bookend_Blocked,
            Auth_Policy => Public_Route_Policy),
         OK);
      pragma Assert (OK);
   end Build_Vault_Routes;

   procedure Decode_OTP_Request_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out OTP_Request_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_OTP_Request_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out OTP_Request_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags := [1 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_OTP_Request;
      Init_Tracker (Tracker, Field_Count => 1, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 1);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "email") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Email_Strings.Decode (Input, State, Value.Email, Status);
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
   end Decode_OTP_Request_DTO;

   procedure Parse_OTP_Request
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out OTP_Request_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Outcome   : JSON_Precheck_Outcome;
      Bind_S    : JSON_Binder.Types.Bind_Status;
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
   begin
      DTO          := Default_OTP_Request;
      OK           := False;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Demo_Body_Bytes,
         Check_Content_Type => True,
         Outcome            => Outcome,
         HTTP_Status        => HTTP_Status,
         Bind_Err           => Bind_S);
      if Outcome /= Precheck_OK then
         Build_JSON_Error_Response
           (HTTP_Status, Bind_S, Head_Only,
            Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      declare
         JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_Demo_Body_Bytes);
         Dec_St   : JSON_Binder.Decoder.Decoder_State;
      begin
         if Request_Body'Length > Max_Demo_Body_Bytes then
            HTTP_Status := Status_413_Payload_Too_Large;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP_Status, "payload_too_large",
               Head_Only, Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         Copy_HTTP2_To_JSON (Request_Body, JSON_Buf, Request_Body'Length);
         JSON_Binder.Decoder.Initialize
           (Dec_St, JSON_Buf (1 .. Request_Body'Length));
         Decode_OTP_Request_DTO
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, DTO, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         JSON_Binder.Decoder.Finish_Document
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) or else Dec_St.Failed then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;
      end;

      if not Is_Valid_Email (DTO.Email) then
         HTTP_Status := Status_400_Bad_Request;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "invalid_email",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      OK := True;
   end Parse_OTP_Request;

   procedure Decode_OTP_Verify_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out OTP_Verify_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_OTP_Verify_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out OTP_Verify_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_OTP_Verify;
      Init_Tracker (Tracker, Field_Count => 2, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 2);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "email") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Email_Strings.Decode (Input, State, Value.Email, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "code") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Code_Strings.Decode (Input, State, Value.Code, Status);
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
   end Decode_OTP_Verify_DTO;

   procedure Parse_OTP_Verify
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out OTP_Verify_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Outcome   : JSON_Precheck_Outcome;
      Bind_S    : JSON_Binder.Types.Bind_Status;
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
   begin
      DTO          := Default_OTP_Verify;
      OK           := False;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Demo_Body_Bytes,
         Check_Content_Type => True,
         Outcome            => Outcome,
         HTTP_Status        => HTTP_Status,
         Bind_Err           => Bind_S);
      if Outcome /= Precheck_OK then
         Build_JSON_Error_Response
           (HTTP_Status, Bind_S, Head_Only,
            Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      declare
         JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_Demo_Body_Bytes);
         Dec_St   : JSON_Binder.Decoder.Decoder_State;
      begin
         if Request_Body'Length > Max_Demo_Body_Bytes then
            HTTP_Status := Status_413_Payload_Too_Large;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP_Status, "payload_too_large",
               Head_Only, Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         Copy_HTTP2_To_JSON (Request_Body, JSON_Buf, Request_Body'Length);
         JSON_Binder.Decoder.Initialize
           (Dec_St, JSON_Buf (1 .. Request_Body'Length));
         Decode_OTP_Verify_DTO
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, DTO, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         JSON_Binder.Decoder.Finish_Document
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) or else Dec_St.Failed then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;
      end;

      if not Is_Valid_Email (DTO.Email) then
         HTTP_Status := Status_400_Bad_Request;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "invalid_email",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      OK := True;
   end Parse_OTP_Verify;

   procedure Decode_Create_Item_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Create_Item_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_Create_Item_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Create_Item_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_Create_Item;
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

         if Key_Equals (Input, Key_Span, "title") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Title_Strings.Decode (Input, State, Value.Title, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "body") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Body_Strings.Decode (Input, State, Value.Body_Text, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "priority") then
            Mark_Field_Seen (Tracker, 3, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Int64 (Input, State, Value.Priority, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "simulate_upstream_error") then
            Mark_Field_Seen (Tracker, 4, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Bool
              (Input, State, Value.Simulate_Upstream_Error, Status);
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
   end Decode_Create_Item_DTO;

   procedure Parse_Create_Item
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out Create_Item_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Outcome   : JSON_Precheck_Outcome;
      Bind_S    : JSON_Binder.Types.Bind_Status;
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
   begin
      DTO          := Default_Create_Item;
      OK           := False;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Demo_Body_Bytes,
         Check_Content_Type => True,
         Outcome            => Outcome,
         HTTP_Status        => HTTP_Status,
         Bind_Err           => Bind_S);
      if Outcome /= Precheck_OK then
         Build_JSON_Error_Response
           (HTTP_Status, Bind_S, Head_Only,
            Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      declare
         JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_Demo_Body_Bytes);
         Dec_St   : JSON_Binder.Decoder.Decoder_State;
      begin
         if Request_Body'Length > Max_Demo_Body_Bytes then
            HTTP_Status := Status_413_Payload_Too_Large;
            HTTP2_Webserver.App.Build_Service_Error_Response
              (HTTP_Status, "payload_too_large",
               Head_Only, Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         Copy_HTTP2_To_JSON (Request_Body, JSON_Buf, Request_Body'Length);
         JSON_Binder.Decoder.Initialize
           (Dec_St, JSON_Buf (1 .. Request_Body'Length));
         Decode_Create_Item_DTO
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, DTO, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         JSON_Binder.Decoder.Finish_Document
           (JSON_Buf (1 .. Request_Body'Length), Dec_St, Bind_S);
         if not JSON_Binder.Types.Is_OK (Bind_S) or else Dec_St.Failed then
            HTTP_Status := Map_Bind_Error_To_HTTP (Bind_S.Error);
            Build_JSON_Error_Response
              (HTTP_Status, Bind_S, Head_Only,
               Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;
      end;

      if DTO.Title.Length = 0 then
         HTTP_Status := Status_400_Bad_Request;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "title_required",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      if DTO.Priority < 1 or else DTO.Priority > 5 then
         HTTP_Status := Status_400_Bad_Request;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "priority_out_of_range",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      OK := True;
   end Parse_Create_Item;

   procedure Decode_Enrich_Result_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Enrich_Result_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_Enrich_Result_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Enrich_Result_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, 3 => True, 4 => True, 5 => True, 6 => True,
         others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_Enrich_Result;
      Init_Tracker (Tracker, Field_Count => 6, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 6);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "served_by") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Tag_Strings.Decode (Input, State, Value.Served_By, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "subject") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Email_Strings.Decode (Input, State, Value.Subject, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "title") then
            Mark_Field_Seen (Tracker, 3, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Title_Strings.Decode (Input, State, Value.Title, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "enrichment_tag") then
            Mark_Field_Seen (Tracker, 4, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Tag_Strings.Decode (Input, State, Value.Enrichment_Tag, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "risk_score") then
            Mark_Field_Seen (Tracker, 5, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Int64 (Input, State, Value.Risk_Score, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "word_count") then
            Mark_Field_Seen (Tracker, 6, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Int64 (Input, State, Value.Word_Count, Status);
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
   end Decode_Enrich_Result_DTO;

   procedure Parse_Enrich_Result
     (Body_Bytes : HTTP2.Types.Octet_Array;
      Result     : out Enrich_Result_DTO;
      OK         : out Boolean)
   is
      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 4_096);
      Dec_St   : JSON_Binder.Decoder.Decoder_State;
      Bind_S   : JSON_Binder.Types.Bind_Status;
   begin
      Result := Default_Enrich_Result;
      OK     := False;
      if Body_Bytes'Length = 0 or else Body_Bytes'Length > JSON_Buf'Length then
         return;
      end if;
      Copy_HTTP2_To_JSON (Body_Bytes, JSON_Buf, Body_Bytes'Length);
      JSON_Binder.Decoder.Initialize
        (Dec_St, JSON_Buf (1 .. Body_Bytes'Length));
      Decode_Enrich_Result_DTO
        (JSON_Buf (1 .. Body_Bytes'Length), Dec_St, Result, Bind_S);
      if not JSON_Binder.Types.Is_OK (Bind_S) then
         return;
      end if;
      JSON_Binder.Decoder.Finish_Document
        (JSON_Buf (1 .. Body_Bytes'Length), Dec_St, Bind_S);
      if not JSON_Binder.Types.Is_OK (Bind_S) or else Dec_St.Failed then
         return;
      end if;
      OK := True;
   end Parse_Enrich_Result;

   procedure Build_Mailpit_Request
     (Mailpit_Host : String;
      Mailpit_Port : HTTP_Client.Types.Port_Number;
      Recipient    : Email_Strings.Bounded_String;
      OTP_Code     : String;
      Out_Req      : out HTTP_Client.Types.Request_Spec;
      Out_Body     : in out HTTP2.Types.Octet_Array;
      Out_Body_Len : out Natural;
      OK           : out Boolean)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 2_048) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
      C_Stat   : HTTP_Client.Types.Client_Status;
   begin
      Out_Req      := HTTP_Client.Types.Empty_Request;
      Out_Body_Len := 0;
      OK           := False;

      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;

      Write_Key (W, JSON_Buf, "From", B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Begin_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Write_String_Field (W, JSON_Buf, "Email", "noreply@demo.local", B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Write_String_Field (W, JSON_Buf, "Name", "Ada4M Demo", B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      End_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;

      Write_Key (W, JSON_Buf, "To", B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Begin_Array (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Begin_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Email_Strings.Encode_Field (W, JSON_Buf, "Email", Recipient, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      End_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      End_Array (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;

      Write_String_Field (W, JSON_Buf, "Subject", "Your OTP Code", B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Write_String_Field
        (W, JSON_Buf, "Text",
         "Your verification code is " & OTP_Code, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      End_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) or else W.Written > Out_Body'Length then
         return;
      end if;

      Copy_JSON_To_HTTP2 (JSON_Buf, Out_Body, W.Written);
      Out_Body_Len := W.Written;

      Out_Req.Method   := HTTP_Client.Types.Method_POST;
      Out_Req.Scheme   := HTTP_Client.Types.Scheme_HTTP;
      Out_Req.Port     := Mailpit_Port;
      Out_Req.Body_Len := Out_Body_Len;
      HTTP_Client.Types.Make_Host (Mailpit_Host, Out_Req.Host, C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      HTTP_Client.Types.Make_Target ("/api/v1/send", Out_Req.Target, C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      HTTP_Client.Types.Add_Header
        (Out_Req, "content-type", "application/json", C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      OK := True;
   end Build_Mailpit_Request;

   procedure Build_Enrichment_Request
     (Enrich_Host  : String;
      Enrich_Port  : HTTP_Client.Types.Port_Number;
      Subject      : App_Auth.Types.Bounded_Subject;
      Item         : Create_Item_DTO;
      Out_Req      : out HTTP_Client.Types.Request_Spec;
      Out_Body     : in out HTTP2.Types.Octet_Array;
      Out_Body_Len : out Natural;
      OK           : out Boolean)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 4_096) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
      C_Stat   : HTTP_Client.Types.Client_Status;
   begin
      Out_Req      := HTTP_Client.Types.Empty_Request;
      Out_Body_Len := 0;
      OK           := False;

      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Write_String_Field
        (W, JSON_Buf, "subject", Subject_To_String (Subject), B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Title_Strings.Encode_Field (W, JSON_Buf, "title", Item.Title, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Body_Strings.Encode_Field (W, JSON_Buf, "body", Item.Body_Text, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      Write_Bool_Field
        (W, JSON_Buf, "simulate_error", Item.Simulate_Upstream_Error, B_Stat);
      if not Is_OK (B_Stat) then
         return;
      end if;
      End_Object (W, JSON_Buf, B_Stat);
      if not Is_OK (B_Stat) or else W.Written > Out_Body'Length then
         return;
      end if;

      Copy_JSON_To_HTTP2 (JSON_Buf, Out_Body, W.Written);
      Out_Body_Len := W.Written;

      Out_Req.Method   := HTTP_Client.Types.Method_POST;
      Out_Req.Scheme   := HTTP_Client.Types.Scheme_HTTP;
      Out_Req.Port     := Enrich_Port;
      Out_Req.Body_Len := Out_Body_Len;
      HTTP_Client.Types.Make_Host (Enrich_Host, Out_Req.Host, C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      HTTP_Client.Types.Make_Target
        ("/internal/enrich", Out_Req.Target, C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      HTTP_Client.Types.Add_Header
        (Out_Req, "content-type", "application/json", C_Stat);
      if C_Stat /= HTTP_Client.Types.Status_OK then
         Out_Body_Len := 0;
         return;
      end if;
      OK := True;
   end Build_Enrichment_Request;

   procedure Finalize_JSON_Response
     (JSON_Buf    : JSON_Parser.Types.Octet_Array;
      JSON_Len    : Natural;
      Status_Code : HTTP_Status_Code;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => JSON_Len <= JSON_Buf'Length
                  and then Body_Buf'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4;

   procedure Finalize_JSON_Response
     (JSON_Buf    : JSON_Parser.Types.Octet_Array;
      JSON_Len    : Natural;
      Status_Code : HTTP_Status_Code;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
   begin
      Body_Buf := [others => 0];
      if JSON_Len > Body_Buf'Length then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "response_encode_overflow",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;

      HTTP_Status := Status_Code;
      Build_Basic_Response_Headers
        (Status       => Status_Code,
         Content_Type => Content_Type_JSON,
         Body_Len     => Interfaces.Unsigned_64 (JSON_Len),
         Fields       => Headers);
      if Head_Only then
         Body_Len := 0;
      else
         Copy_JSON_To_HTTP2 (JSON_Buf, Body_Buf, JSON_Len);
         Body_Len := JSON_Len;
      end if;
   end Finalize_JSON_Response;

   procedure Write_Schema_Valid_Response
     (Valid_All   : Boolean;
      Tables_Done : Natural;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 512) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
      Code     : constant HTTP_Status_Code :=
        (if Valid_All then Status_200_OK
         else Status_500_Internal_Server_Error);
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_Bool_Field (W, JSON_Buf, "valid", Valid_All, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "tables_validated",
            Interfaces.Integer_64 (Tables_Done), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Code, Head_Only, Headers, Body_Buf, Body_Len,
         HTTP_Status);
   end Write_Schema_Valid_Response;

   procedure Write_OTP_Sent_Response
     (Email       : Email_Strings.Bounded_String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 512) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_Bool_Field (W, JSON_Buf, "challenge_sent", True, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Email_Strings.Encode_Field (W, JSON_Buf, "email", Email, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_201_Created, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
   end Write_OTP_Sent_Response;

   procedure Write_Session_Auth_Response
     (Email       : Email_Strings.Bounded_String;
      Set_Cookie  : App_Session_Management.Types.Bounded_Set_Cookie;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 512) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_Bool_Field (W, JSON_Buf, "authenticated", True, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Email_Strings.Encode_Field (W, JSON_Buf, "subject", Email, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_200_OK, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
      if Set_Cookie.Length in 1 .. App_Session_Management.Types.
           Max_Set_Cookie_Length
        and then App_Session_Management.Cookies.Is_Header_Safe_Bytes
                   (Set_Cookie)
      then
         declare
            Cookie_Buf : HTTP2.Types.Octet_Array
              (1 .. App_Session_Management.Types.Max_Set_Cookie_Length) :=
                [others => 0];
         begin
            for I in 1 .. Set_Cookie.Length loop
               Cookie_Buf (I) := Set_Cookie.Data (I);
            end loop;
            Append_Header_Octets
              (Headers, "set-cookie", Cookie_Buf (1 .. Set_Cookie.Length));
         end;
      end if;
   end Write_Session_Auth_Response;

   procedure Write_Logout_Response
     (Set_Cookie  : App_Session_Management.Types.Bounded_Set_Cookie;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 256) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_Bool_Field (W, JSON_Buf, "revoked", True, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_200_OK, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
      if Set_Cookie.Length in 1 .. App_Session_Management.Types.
           Max_Set_Cookie_Length
        and then App_Session_Management.Cookies.Is_Header_Safe_Bytes
                   (Set_Cookie)
      then
         declare
            Cookie_Buf : HTTP2.Types.Octet_Array
              (1 .. App_Session_Management.Types.Max_Set_Cookie_Length) :=
                [others => 0];
         begin
            for I in 1 .. Set_Cookie.Length loop
               Cookie_Buf (I) := Set_Cookie.Data (I);
            end loop;
            Append_Header_Octets
              (Headers, "set-cookie", Cookie_Buf (1 .. Set_Cookie.Length));
         end;
      end if;
   end Write_Logout_Response;

   procedure Write_Me_Response
     (Subject     : App_Auth.Types.Bounded_Subject;
      Grants      : App_Auth.Types.Grant_Set;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 1_024) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_String_Field
           (W, JSON_Buf, "subject", Subject_To_String (Subject), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "grant_count",
            Interfaces.Integer_64 (Grants.Count), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_200_OK, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
   end Write_Me_Response;

   procedure Write_Item_Created_Response
     (Item_ID     : Interfaces.Integer_64;
      Subject     : App_Auth.Types.Bounded_Subject;
      Item        : Create_Item_DTO;
      Enriched    : Enrich_Result_DTO;
      Trace       : Execution_Trace;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 3_072) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_Int64_Field (W, JSON_Buf, "id", Item_ID, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_String_Field
           (W, JSON_Buf, "owner", Subject_To_String (Subject), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Title_Strings.Encode_Field (W, JSON_Buf, "title", Item.Title, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Body_Strings.Encode_Field
           (W, JSON_Buf, "body", Item.Body_Text, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field (W, JSON_Buf, "priority", Item.Priority, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Tag_Strings.Encode_Field
           (W, JSON_Buf, "enrichment_tag", Enriched.Enrichment_Tag, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Tag_Strings.Encode_Field
           (W, JSON_Buf, "enriched_by", Enriched.Served_By, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "risk_score", Enriched.Risk_Score, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "word_count", Enriched.Word_Count, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "before_auth_steps",
            Interfaces.Integer_64 (Trace.Before_Steps_Ran), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Bool_Field
           (W, JSON_Buf, "during_auth_ran", Trace.During_Auth_Ran, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "after_auth_steps",
            Interfaces.Integer_64 (Trace.After_Steps_Ran), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_201_Created, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
   end Write_Item_Created_Response;

   procedure Write_Admin_Audit_Response
     (Subject     : App_Auth.Types.Bounded_Subject;
      Total_Items : Interfaces.Integer_64;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;

      JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. 512) := [others => 0];
      W        : Writer_State;
      B_Stat   : Bind_Status;
   begin
      Initialize (W, JSON_Buf);
      Begin_Object (W, JSON_Buf, B_Stat);
      if Is_OK (B_Stat) then
         Write_String_Field
           (W, JSON_Buf, "admin", Subject_To_String (Subject), B_Stat);
      end if;
      if Is_OK (B_Stat) then
         Write_Int64_Field
           (W, JSON_Buf, "total_items", Total_Items, B_Stat);
      end if;
      if Is_OK (B_Stat) then
         End_Object (W, JSON_Buf, B_Stat);
      end if;
      if not Is_OK (B_Stat) then
         HTTP_Status := Status_500_Internal_Server_Error;
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Finalize_JSON_Response
        (JSON_Buf, W.Written, Status_200_OK, Head_Only,
         Headers, Body_Buf, Body_Len, HTTP_Status);
   end Write_Admin_Audit_Response;

end Vault_Handlers;
