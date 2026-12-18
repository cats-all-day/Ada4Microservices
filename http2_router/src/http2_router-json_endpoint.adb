--  Implementation of HTTP2_Router.JSON_Endpoint.

with Interfaces;
with JSON_Binder.Codec;

package body HTTP2_Router.JSON_Endpoint
  with SPARK_Mode => On
is
   procedure Encode_Unused_Request
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Request_Type;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Encode_Unused_Request
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Request_Type;
      Status : out Bind_Status)
   is
      pragma Unreferenced (Value);
   begin
      Write_Null (State, Output, Status);
   end Encode_Unused_Request;

   package Request_Codec is new JSON_Binder.Codec
     (Value_Type    => Request_Type,
      Default_Value => Default_Request,
      Decode_Value  => Decode_Request,
      Encode_Value  => Encode_Unused_Request);

   procedure Decode_Unused_Response
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Response_Type;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Decode_Unused_Response
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Response_Type;
      Status : out Bind_Status)
   is
   begin
      Value := Default_Response;
      Decode_Null (Input, State, Status);
   end Decode_Unused_Response;

   package Response_Codec is new JSON_Binder.Codec
     (Value_Type    => Response_Type,
      Default_Value => Default_Response,
      Decode_Value  => Decode_Unused_Response,
      Encode_Value  => Encode_Response);

   procedure Invoke_Head
     (Head               : Request_Head;
      Request_Body       : HTTP2.Types.Octet_Array;
      Body_Overflowed    : Boolean;
      Max_Body_Bytes     : Request_Body_Len_Type := Max_Request_Body_Size;
      Response_Headers   : out HTTP2.HPACK.Field_List;
      Response_Body      : out HTTP2.Types.Octet_Array;
      Response_Body_Len  : out Natural;
      HTTP_Status        : out HTTP_Status_Code;
      Bind_Result        : out Bind_Status;
      Options            : Bind_Options := Default_Bind_Options;
      Check_Content_Type : Boolean := True;
      Map_Schema_To_400  : Boolean := True)
   is
      Head_Only : constant Boolean := (Head.Method = Method_HEAD);
      Pre_Out   : JSON_Precheck_Outcome;
      Pre_Code  : HTTP_Status_Code;
      Req_Buf   : JSON_Parser.Types.Octet_Array
        (1 .. Max_Request_Body_Size);
      Resp_Buf  : JSON_Parser.Types.Octet_Array
        (1 .. Max_Response_Body_Size) := [others => 0];
      Req_Len   : Request_Body_Len_Type;
      Resp_Len  : JSON_Parser.Types.Byte_Count;
      Req_Val   : Request_Type;
      Resp_Val  : Response_Type;
      App_Code  : HTTP_Status_Code;
      App_OK    : Boolean;
   begin
      Response_Body := [others => 0];

      Check_JSON_Request_Preconditions
        (Head               => Head,
         Body_Len           => Request_Body'Length,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Body_Bytes,
         Check_Content_Type => Check_Content_Type,
         Outcome            => Pre_Out,
         HTTP_Status        => Pre_Code,
         Bind_Err           => Bind_Result);

      if Pre_Out /= Precheck_OK then
         HTTP_Status := Pre_Code;
         Build_JSON_Error_Response
           (HTTP_Status,
            Bind_Result,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      pragma Assert (Request_Body'Length <= Max_Request_Body_Size);
      Req_Len := Request_Body'Length;
      Copy_HTTP2_To_JSON (Request_Body, Req_Buf, Req_Len);

      Request_Codec.Decode
        (Req_Buf (1 .. Req_Len), Req_Val, Bind_Result, Options);
      if not Is_OK (Bind_Result) then
         HTTP_Status :=
           Map_Bind_Error_To_HTTP (Bind_Result.Error, Map_Schema_To_400);
         Build_JSON_Error_Response
           (HTTP_Status,
            Bind_Result,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      Handle_Request (Req_Val, Resp_Val, App_Code, App_OK);
      pragma Assert (App_OK or else not App_OK);

      Response_Codec.Encode
        (Resp_Val, Resp_Buf, Resp_Len, Bind_Result, Options.Max_Depth);
      if not Is_OK (Bind_Result) then
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_JSON_Error_Response
           (HTTP_Status,
            Bind_Result,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      if Resp_Len > Response_Body'Length then
         Bind_Result :=
           Make_Error (Error_Buffer_Exhausted, Offset => Response_Body'Length);
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_JSON_Error_Response
           (HTTP_Status,
            Bind_Result,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      HTTP_Status := App_Code;
      Build_JSON_Response_Headers
        (App_Code, Interfaces.Unsigned_64 (Resp_Len), Response_Headers);
      if Head_Only then
         Response_Body_Len := 0;
      else
         Copy_JSON_To_HTTP2 (Resp_Buf, Response_Body, Resp_Len);
         Response_Body_Len := Resp_Len;
      end if;
   end Invoke_Head;

   procedure Invoke
     (Request_Fields     : HTTP2.HPACK.Field_List;
      Request_Body       : HTTP2.Types.Octet_Array;
      Body_Overflowed    : Boolean;
      Max_Body_Bytes     : Request_Body_Len_Type := Max_Request_Body_Size;
      Response_Headers   : out HTTP2.HPACK.Field_List;
      Response_Body      : out HTTP2.Types.Octet_Array;
      Response_Body_Len  : out Natural;
      HTTP_Status        : out HTTP_Status_Code;
      Bind_Result        : out Bind_Status;
      Options            : Bind_Options := Default_Bind_Options;
      Check_Content_Type : Boolean := True;
      Map_Schema_To_400  : Boolean := True)
   is
      Head : Request_Head;
   begin
      Extract_Request_Head (Request_Fields, Head);
      Invoke_Head
        (Head               => Head,
         Request_Body       => Request_Body,
         Body_Overflowed    => Body_Overflowed,
         Max_Body_Bytes     => Max_Body_Bytes,
         Response_Headers   => Response_Headers,
         Response_Body      => Response_Body,
         Response_Body_Len  => Response_Body_Len,
         HTTP_Status        => HTTP_Status,
         Bind_Result        => Bind_Result,
         Options            => Options,
         Check_Content_Type => Check_Content_Type,
         Map_Schema_To_400  => Map_Schema_To_400);
   end Invoke;

end HTTP2_Router.JSON_Endpoint;
