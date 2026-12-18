--  Implementation of JSON_Binder.Endpoint typed route dispatcher.

with JSON_Binder.Codec;

package body JSON_Binder.Endpoint
  with SPARK_Mode => On
is

   procedure Encode_Unused_Request
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Request_Type;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Encode_Unused_Request
     (State  : in out Writer_State;
      Output : in out Octet_Array;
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
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Response_Type;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Decode_Unused_Response
     (Input  : Octet_Array;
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

   procedure Dispatch
     (Request_Body       : Octet_Array;
      Content_Type       : Octet_Array;
      Response_Body      : in out Octet_Array;
      Response_Length    : out Byte_Count;
      Result             : out Route_Dispatch_Result;
      Options            : Bind_Options := Default_Bind_Options;
      Check_Content_Type : Boolean := True)
   is
      Req        : Request_Type;
      Resp       : Response_Type;
      Bind_St    : Bind_Status;
      Err_Enc_St : Bind_Status;
      HTTP_St    : HTTP_Status_Code;
      Handler_OK : Boolean;
   begin
      if Check_Content_Type and then not Is_JSON_Content_Type (Content_Type)
      then
         Bind_St := Make_Error (Error_Type_Mismatch);
         Result  :=
           (Outcome     => Dispatch_Unsupported_Media_Type,
            HTTP_Status => HTTP_415_Unsupported_Media_Type,
            Status      => Bind_St);
         Encode_Error_Body
           (Bind_St, Response_Body, Response_Length, Err_Enc_St);
         if not Is_OK (Err_Enc_St) then
            Response_Length := 0;
         end if;
         return;
      end if;

      Request_Codec.Decode (Request_Body, Req, Bind_St, Options);
      if not Is_OK (Bind_St) then
         Result :=
           (Outcome     => Dispatch_Decode_Error,
            HTTP_Status => Map_Decode_Error_To_HTTP (Bind_St.Error),
            Status      => Bind_St);
         Encode_Error_Body
           (Bind_St, Response_Body, Response_Length, Err_Enc_St);
         if not Is_OK (Err_Enc_St) then
            Response_Length := 0;
         end if;
         return;
      end if;

      Handle_Request (Req, Resp, HTTP_St, Handler_OK);

      Response_Codec.Encode
        (Resp, Response_Body, Response_Length, Bind_St, Options.Max_Depth);
      if not Is_OK (Bind_St) then
         Response_Length := 0;
         Result :=
           (Outcome     => Dispatch_Encode_Error,
            HTTP_Status => HTTP_500_Internal_Server_Error,
            Status      => Bind_St);
         return;
      end if;

      Result :=
        (Outcome     =>
           (if Handler_OK then Dispatch_OK else Dispatch_Handler_Error),
         HTTP_Status => HTTP_St,
         Status      => Status_OK);
   end Dispatch;

end JSON_Binder.Endpoint;
