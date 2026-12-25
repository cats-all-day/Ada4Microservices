--  Pure SPARK Gold implementation of E2E_Handlers.

with Interfaces;
with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;
with HTTP2_Router.Auth;      use HTTP2_Router.Auth;
with HTTP2_Router.JSON_Glue; use HTTP2_Router.JSON_Glue;
with PG_Data.Values;
with PG_Data.Query;

package body E2E_Handlers
  with SPARK_Mode => On
is
   use type PG_Data.Types.Operation_Outcome;

   package Msg_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Echo_Message_Len);

   package Name_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => 64);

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

   type DB_Ping_Row is record
      OK_Val   : Interfaces.Integer_32       := 0;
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

   procedure Build_E2E_Routes (Table : out Route_Table) is
      OK : Boolean;
   begin
      HTTP2_Webserver.App.Build_Probe_Route_Table (Table);
      Add_Route
        (Table,
         Make_Route
           (Pattern     => DB_Ping_Path,
            Methods     => GET_And_HEAD,
            Target      => Target_Handler,
            Handler     => Handler_DB_Ping,
            Auth_Policy => Public_Route_Policy),
         OK);
      pragma Assert (OK);
      Add_Route
        (Table,
         Make_Route
           (Pattern        => DB_Echo_Path,
            Methods        => Single_Method (Method_POST),
            Target         => Target_Handler,
            Handler        => Handler_DB_Echo,
            Max_Body_Bytes => Max_Echo_Body_Bytes,
            Auth_Policy    => Public_Route_Policy),
         OK);
      pragma Assert (OK);
   end Build_E2E_Routes;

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
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "db_query_failed",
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
            HTTP2_Webserver.App.Build_Service_Error_Response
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
         HTTP2_Webserver.App.Build_Service_Error_Response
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
         HTTP2_Webserver.App.Build_Service_Error_Response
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
         HTTP2_Webserver.App.Build_Service_Error_Response
           (HTTP_Status, "db_query_failed",
            Head_Only, Headers, Body_Buf, Body_Len);
      end if;
   end Decode_DB_Echo_Response;

end E2E_Handlers;
