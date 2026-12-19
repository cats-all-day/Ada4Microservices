--  Pure SPARK Gold implementation of HTTP2_Webserver.App.

with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;
with HTTP2_Router.JSON_Endpoint;
with HTTP2_Router.JSON_Glue;    use HTTP2_Router.JSON_Glue;
with HTTP2.Fields;
with PG_Data.Values;
with PG_Data.Query;

package body HTTP2_Webserver.App
  with SPARK_Mode => On
is
   use HTTP2_Webserver.Config;
   use type PG_Data.Types.Operation_Outcome;

   package Msg_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Echo_Message_Len);

   package Name_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => 64);

   type Root_Response is record
      Service : Name_Strings.Bounded_String := Name_Strings.Empty_String;
      Status  : Name_Strings.Bounded_String := Name_Strings.Empty_String;
   end record;

   Default_Root_Response : constant Root_Response :=
     (Service => Name_Strings.Empty_String,
      Status  => Name_Strings.Empty_String);

   procedure Encode_Root_Response
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Root_Response;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Encode_Root_Response
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Root_Response;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Name_Strings.Encode_Field
        (State, Output, "service", Value.Service, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Name_Strings.Encode_Field
        (State, Output, "status", Value.Status, Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_Root_Response;

   procedure Write_Root_Response is new Encode_Typed_Response
     (Response_Type    => Root_Response,
      Default_Response => Default_Root_Response,
      Encode_Response  => Encode_Root_Response);

   type Echo_DTO is record
      Message : Msg_Strings.Bounded_String := Msg_Strings.Empty_String;
   end record;

   Default_Echo_DTO : constant Echo_DTO :=
     (Message => Msg_Strings.Empty_String);

   procedure Decode_Echo_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Echo_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Decode_Echo_DTO
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out JSON_Binder.Decoder.Decoder_State;
      Value  : out Echo_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Decoder;

      Tracker  : Object_Tracker;
      Required : constant Field_Flags := [1 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
   begin
      Value := Default_Echo_DTO;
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

         if Key_Equals (Input, Key_Span, "message") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Msg_Strings.Decode (Input, State, Value.Message, Status);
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
   end Decode_Echo_DTO;

   procedure Encode_Echo_DTO
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Echo_DTO;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Encode_Echo_DTO
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Echo_DTO;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Msg_Strings.Encode_Field
        (State, Output, "message", Value.Message, Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_Echo_DTO;

   procedure Echo_Handler
     (Request     : Echo_DTO;
      Response    : out Echo_DTO;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);

   procedure Echo_Handler
     (Request     : Echo_DTO;
      Response    : out Echo_DTO;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean)
   is
   begin
      Response    := Request;
      HTTP_Status := Status_200_OK;
      OK          := True;
   end Echo_Handler;

   package Echo_Endpoint is new HTTP2_Router.JSON_Endpoint
     (Request_Type     => Echo_DTO,
      Default_Request  => Default_Echo_DTO,
      Response_Type    => Echo_DTO,
      Default_Response => Default_Echo_DTO,
      Decode_Request   => Decode_Echo_DTO,
      Encode_Response  => Encode_Echo_DTO,
      Handle_Request   => Echo_Handler);

   type DB_Ping_Row is record
      OK_Val   : Interfaces.Integer_32     := 0;
      Database : Name_Strings.Bounded_String := Name_Strings.Empty_String;
   end record;

   Default_DB_Ping_Row : constant DB_Ping_Row :=
     (OK_Val => 0, Database => Name_Strings.Empty_String);

   procedure Map_DB_Ping_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out DB_Ping_Row;
      Status : out PG_Data.Types.Data_Status)
     with Pre => PG_Data.Types.Row_Spans_In_Bounds (Row, Data);

   procedure Map_DB_Ping_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out DB_Ping_Row;
      Status : out PG_Data.Types.Data_Status)
   is
      use PG_Data.Types;
      use PG_Data.Values;
      Val     : Interfaces.Integer_32;
      Is_Null : Boolean;
      DB_Str  : String (1 .. 64);
      DB_Len  : Natural;
      B_Stat  : JSON_Binder.Types.Bind_Status;
   begin
      Item := Default_DB_Ping_Row;
      Read_Int32
        (Row, Data, 1, Allow_Null => False,
         Value => Val, Is_Null => Is_Null, Status => Status);
      if Status /= Data_OK or else Is_Null then
         if Status = Data_OK then
            Status := Data_Unexpected_Null;
         end if;
         return;
      end if;

      Read_Text
        (Row, Data, 2, Allow_Null => False,
         Dest => DB_Str, Len => DB_Len, Is_Null => Is_Null, Status => Status);
      if Status /= Data_OK or else Is_Null then
         if Status = Data_OK then
            Status := Data_Unexpected_Null;
         end if;
         return;
      end if;

      Item.OK_Val := Val;
      Name_Strings.From_String (DB_Str (1 .. DB_Len), Item.Database, B_Stat);
      if not JSON_Binder.Types.Is_OK (B_Stat) then
         Status := Data_Buffer_Overflow;
      end if;
   end Map_DB_Ping_Row;

   package DB_Ping_Query is new PG_Data.Query.Single_Query
     (Row_Type    => DB_Ping_Row,
      Default_Row => Default_DB_Ping_Row,
      Map_Row     => Map_DB_Ping_Row);

   procedure Encode_DB_Ping_JSON
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : DB_Ping_Row;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Encode_DB_Ping_JSON
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : DB_Ping_Row;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Write_Int64_Field
        (State, Output, "ok", Interfaces.Integer_64 (Value.OK_Val), Status);
      if not Is_OK (Status) then
         return;
      end if;
      Name_Strings.Encode_Field
        (State, Output, "database", Value.Database, Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_DB_Ping_JSON;

   procedure Write_DB_Ping_JSON is new Encode_Typed_Response
     (Response_Type    => DB_Ping_Row,
      Default_Response => Default_DB_Ping_Row,
      Encode_Response  => Encode_DB_Ping_JSON);

   procedure Map_DB_Echo_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out Msg_Strings.Bounded_String;
      Status : out PG_Data.Types.Data_Status)
     with Pre => PG_Data.Types.Row_Spans_In_Bounds (Row, Data);

   procedure Map_DB_Echo_Row
     (Row    : PG_Data.Types.Row_View;
      Data   : PG_Wire.Types.Octet_Array;
      Item   : out Msg_Strings.Bounded_String;
      Status : out PG_Data.Types.Data_Status)
   is
      use PG_Data.Types;
      use PG_Data.Values;
      Txt     : String (1 .. Max_Echo_Message_Len);
      Txt_Len : Natural;
      Is_Null : Boolean;
      B_Stat  : JSON_Binder.Types.Bind_Status;
   begin
      Item := Msg_Strings.Empty_String;
      Read_Text
        (Row, Data, 1, Allow_Null => False,
         Dest => Txt, Len => Txt_Len, Is_Null => Is_Null, Status => Status);
      if Status /= Data_OK or else Is_Null then
         if Status = Data_OK then
            Status := Data_Unexpected_Null;
         end if;
         return;
      end if;
      Msg_Strings.From_String (Txt (1 .. Txt_Len), Item, B_Stat);
      if not JSON_Binder.Types.Is_OK (B_Stat) then
         Status := Data_Buffer_Overflow;
      end if;
   end Map_DB_Echo_Row;

   package DB_Echo_Query is new PG_Data.Query.Single_Query
     (Row_Type    => Msg_Strings.Bounded_String,
      Default_Row => Msg_Strings.Empty_String,
      Map_Row     => Map_DB_Echo_Row);

   procedure Encode_DB_Echo_JSON
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Msg_Strings.Bounded_String;
      Status : out JSON_Binder.Types.Bind_Status);

   procedure Encode_DB_Echo_JSON
     (State  : in out JSON_Binder.Writer.Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Msg_Strings.Bounded_String;
      Status : out JSON_Binder.Types.Bind_Status)
   is
      use JSON_Binder.Types;
      use JSON_Binder.Writer;
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Msg_Strings.Encode_Field (State, Output, "echoed", Value, Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_DB_Echo_JSON;

   procedure Write_DB_Echo_JSON is new Encode_Typed_Response
     (Response_Type    => Msg_Strings.Bounded_String,
      Default_Response => Msg_Strings.Empty_String,
      Encode_Response  => Encode_DB_Echo_JSON);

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
         declare
            F    : HTTP2.HPACK.Field_Line renames Fields.Items (I);
            Name : HTTP2.Types.Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : HTTP2.Types.Octet_Array renames F.Value (1 .. F.Value_Len);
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
            end if;
         end;
      end loop;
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

   procedure Build_Route_Table
     (Static_Prefix : String;
      Table         : out Route_Table)
   is
      OK : Boolean;
   begin
      Table := Empty_Route_Table;
      Add_Route (Table, Liveness_Route, OK);
      pragma Assert (OK);
      Add_Route (Table, Readiness_Route, OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern => Root_Path,
            Methods => GET_And_HEAD,
            Target  => Target_Handler,
            Handler => Handler_Root),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern => Options_Path,
            Methods => Single_Method (Method_OPTIONS),
            Target  => Target_Handler,
            Handler => Handler_Options),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => Echo_Path,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_Echo,
            Max_Body_Bytes => Max_Echo_Body_Bytes),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern => DB_Ping_Path,
            Methods => GET_And_HEAD,
            Target  => Target_Handler,
            Handler => Handler_DB_Ping),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => DB_Echo_Path,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_DB_Echo,
            Max_Body_Bytes => Max_Echo_Body_Bytes),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern    => Static_Prefix,
            Methods    => GET_And_HEAD,
            Target     => Target_Static_Prefix,
            Match_Kind => Match_Prefix),
         OK);
      pragma Assert (OK);
   end Build_Route_Table;

   function Build_Static_Config
     (Static_Prefix : String;
      Static_Root   : String) return Static_Mount_Config
   is
      Cfg : Static_Mount_Config := Default_Web_Assets_Config;
   begin
      Cfg.URL_Prefix := Make_Path (Static_Prefix);
      Cfg.Root_Name  := Make_Path (Static_Root);
      return Cfg;
   end Build_Static_Config;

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

   procedure Handle_Root
     (Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      Val   : Root_Response;
      BS    : JSON_Binder.Types.Bind_Status;
      Enc_S : JSON_Binder.Types.Bind_Status;
   begin
      Name_Strings.From_String ("ada4microservices", Val.Service, BS);
      if not JSON_Binder.Types.Is_OK (BS) then
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;
      Name_Strings.From_String ("ok", Val.Status, BS);
      if not JSON_Binder.Types.Is_OK (BS) then
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (HTTP_Status, "encode_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
         return;
      end if;

      Write_Root_Response
        (Value             => Val,
         Status_Code       => Status_200_OK,
         Head_Only         => Head_Only,
         Response_Headers  => Headers,
         Response_Body     => Body_Buf,
         Response_Body_Len => Body_Len,
         HTTP_Status       => HTTP_Status,
         Encode_Status     => Enc_S);
      pragma Assert (JSON_Binder.Types.Is_OK (Enc_S) or else Body_Len >= 0);
   end Handle_Root;

   procedure Handle_Options
     (Headers  : out HTTP2.HPACK.Field_List;
      Body_Len : out Natural)
   is
   begin
      Headers := HTTP2.HPACK.Empty_Field_List;
      Append_Header (Headers, ":status", "204");
      Append_Header (Headers, "server", Default_Server_Name);
      Append_Header (Headers, "allow", "GET, HEAD, POST, OPTIONS");
      Append_Header (Headers, "content-length", "0");
      Body_Len := 0;
   end Handle_Options;

   procedure Handle_Echo
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Headers         : out HTTP2.HPACK.Field_List;
      Body_Buf        : out HTTP2.Types.Octet_Array;
      Body_Len        : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Bind_S : JSON_Binder.Types.Bind_Status;
   begin
      Echo_Endpoint.Invoke_Head
        (Head               => Head,
         Request_Body       => Request_Body,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Echo_Body_Bytes,
         Response_Headers   => Headers,
         Response_Body      => Body_Buf,
         Response_Body_Len  => Body_Len,
         HTTP_Status        => HTTP_Status,
         Bind_Result        => Bind_S,
         Check_Content_Type => True,
         Map_Schema_To_400  => True);
      pragma Assert (JSON_Binder.Types.Is_OK (Bind_S) or else Body_Len >= 0);
   end Handle_Echo;

   procedure Encode_DB_Ping_Query
     (Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
   is
      SQL_Str : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String ("SELECT 1::int4, current_database()::text");
      Params  : PG_Data.Values.Param_List;
   begin
      PG_Data.Values.Clear (Params);
      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => Output,
         Last          => Last,
         Status        => Status,
         Result_Format => PG_Wire.Types.Format_Binary);
   end Encode_DB_Ping_Query;

   procedure Decode_DB_Ping_Response
     (PG_Bytes    : PG_Wire.Types.Octet_Array;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      Res      : DB_Ping_Query.Single_Result;
      Consumed : PG_Wire.Types.Byte_Count;
      Enc_S    : JSON_Binder.Types.Bind_Status;
   begin
      DB_Ping_Query.Decode_Response
        (Buffer          => PG_Bytes,
         Result          => Res,
         Consumed        => Consumed,
         Expect_Describe => True);

      if Res.Outcome = PG_Data.Types.Outcome_OK and then Consumed > 0 then
         Write_DB_Ping_JSON
           (Value             => Res.Item,
            Status_Code       => Status_200_OK,
            Head_Only         => Head_Only,
            Response_Headers  => Headers,
            Response_Body     => Body_Buf,
            Response_Body_Len => Body_Len,
            HTTP_Status       => HTTP_Status,
            Encode_Status     => Enc_S);
         pragma Assert (JSON_Binder.Types.Is_OK (Enc_S) or else Body_Len >= 0);
      else
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (Status_500_Internal_Server_Error, "db_query_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
      end if;
   end Decode_DB_Ping_Response;

   procedure Prepare_DB_Echo_Query
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      PG_Output       : in out PG_Wire.Types.Octet_Array;
      PG_Last         : out PG_Wire.Types.Byte_Count;
      Ready_For_DB    : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
   is
      Outcome   : JSON_Precheck_Outcome;
      Bind_S    : JSON_Binder.Types.Bind_Status;
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
      SQL_Str   : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String ("SELECT $1::text");
      Params    : PG_Data.Values.Param_List;
      D_Stat    : PG_Data.Types.Data_Status;
      DTO       : Echo_DTO;
   begin
      PG_Last      := 0;
      Ready_For_DB := False;
      Err_Headers  := HTTP2.HPACK.Empty_Field_List;
      Err_Body     := [others => 0];
      Err_Body_Len := 0;

      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Echo_Body_Bytes,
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
         JSON_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_Echo_Body_Bytes);
         Dec_St   : JSON_Binder.Decoder.Decoder_State;
      begin
         if Request_Body'Length > Max_Echo_Body_Bytes then
            HTTP_Status := Status_413_Payload_Too_Large;
            Build_Error_JSON
              (HTTP_Status, "payload_too_large",
               Head_Only, Err_Headers, Err_Body, Err_Body_Len);
            return;
         end if;

         Copy_HTTP2_To_JSON (Request_Body, JSON_Buf, Request_Body'Length);
         JSON_Binder.Decoder.Initialize
           (Dec_St, JSON_Buf (1 .. Request_Body'Length));
         Decode_Echo_DTO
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

      PG_Data.Values.Clear (Params);
      PG_Data.Values.Bind_String
        (Params, Msg_Strings.To_String (DTO.Message), D_Stat);
      if D_Stat /= PG_Data.Types.Data_OK then
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (HTTP_Status, "db_bind_failed",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      PG_Data.Query.Encode_Query
        (SQL           => SQL_Str,
         Params        => Params,
         Output        => PG_Output,
         Last          => PG_Last,
         Status        => D_Stat,
         Result_Format => PG_Wire.Types.Format_Binary);
      if D_Stat /= PG_Data.Types.Data_OK then
         PG_Last     := 0;
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (HTTP_Status, "db_encode_failed",
            Head_Only, Err_Headers, Err_Body, Err_Body_Len);
         return;
      end if;

      HTTP_Status  := Status_200_OK;
      Ready_For_DB := True;
   end Prepare_DB_Echo_Query;

   procedure Decode_DB_Echo_Response
     (PG_Bytes    : PG_Wire.Types.Octet_Array;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      Res      : DB_Echo_Query.Single_Result;
      Consumed : PG_Wire.Types.Byte_Count;
      Enc_S    : JSON_Binder.Types.Bind_Status;
   begin
      DB_Echo_Query.Decode_Response
        (Buffer          => PG_Bytes,
         Result          => Res,
         Consumed        => Consumed,
         Expect_Describe => True);

      if Res.Outcome = PG_Data.Types.Outcome_OK and then Consumed > 0 then
         Write_DB_Echo_JSON
           (Value             => Res.Item,
            Status_Code       => Status_200_OK,
            Head_Only         => Head_Only,
            Response_Headers  => Headers,
            Response_Body     => Body_Buf,
            Response_Body_Len => Body_Len,
            HTTP_Status       => HTTP_Status,
            Encode_Status     => Enc_S);
         pragma Assert (JSON_Binder.Types.Is_OK (Enc_S) or else Body_Len >= 0);
      else
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_Error_JSON
           (Status_500_Internal_Server_Error, "db_query_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
      end if;
   end Decode_DB_Echo_Response;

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

   procedure Build_Static_Path_Error_Response
     (Status    : Path_Validation_Status;
      Head_Only : Boolean;
      Headers   : out HTTP2.HPACK.Field_List;
      Body_Buf  : out HTTP2.Types.Octet_Array;
      Body_Len  : out Natural)
   is
      Code : constant HTTP_Status_Code := Map_Path_Error_To_HTTP (Status);
   begin
      case Status is
         when Path_Traversal_Rejected =>
            Build_Error_JSON
              (Code, "path_traversal_rejected",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Extension_Forbidden =>
            Build_Error_JSON
              (Code, "extension_forbidden",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Null_Byte_Rejected =>
            Build_Error_JSON
              (Code, "null_byte_rejected",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Invalid_Encoding =>
            Build_Error_JSON
              (Code, "invalid_encoding",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Invalid_Character =>
            Build_Error_JSON
              (Code, "invalid_character",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Too_Long =>
            Build_Error_JSON
              (Code, "uri_too_long",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Outside_Prefix | Path_Empty =>
            Build_Error_JSON
              (Code, "not_found",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Path_Valid =>
            Build_Error_JSON
              (Code, "ok",
               Head_Only, Headers, Body_Buf, Body_Len);
      end case;
   end Build_Static_Path_Error_Response;

   procedure Build_Static_Desc_Error_Response
     (Status    : Descriptor_Status;
      Head_Only : Boolean;
      Headers   : out HTTP2.HPACK.Field_List;
      Body_Buf  : out HTTP2.Types.Octet_Array;
      Body_Len  : out Natural)
   is
   begin
      case Status is
         when Desc_Method_Not_Allowed =>
            Build_Error_JSON
              (Status_405_Method_Not_Allowed, "method_not_allowed",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Desc_Not_Found =>
            Build_Error_JSON
              (Status_404_Not_Found, "not_found",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Desc_File_Too_Large =>
            Build_Error_JSON
              (Status_413_Payload_Too_Large, "file_too_large",
               Head_Only, Headers, Body_Buf, Body_Len);
         when Desc_OK =>
            Build_Error_JSON
              (Status_200_OK, "ok",
               Head_Only, Headers, Body_Buf, Body_Len);
      end case;
   end Build_Static_Desc_Error_Response;

end HTTP2_Webserver.App;
