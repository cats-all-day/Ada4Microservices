--  Generic typed HTTP/2 <-> JSON endpoint connecting HTTP2.HPACK headers and
--  bounded octet buffers directly to json_binder encode/decode contracts.

with HTTP2.Types;
with HTTP2.HPACK;
with JSON_Parser.Types;
with JSON_Binder.Types;    use JSON_Binder.Types;
with JSON_Binder.Decoder;  use JSON_Binder.Decoder;
with JSON_Binder.Writer;   use JSON_Binder.Writer;
with HTTP2_Router.Types;   use HTTP2_Router.Types;
with HTTP2_Router.JSON_Glue; use HTTP2_Router.JSON_Glue;

generic
   type Request_Type is private;
   Default_Request : Request_Type;
   type Response_Type is private;
   Default_Response : Response_Type;
   with procedure Decode_Request
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Request_Type;
      Status : out Bind_Status);
   with procedure Encode_Response
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Response_Type;
      Status : out Bind_Status);
   with procedure Handle_Request
     (Request     : Request_Type;
      Response    : out Response_Type;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);
package HTTP2_Router.JSON_Endpoint
  with SPARK_Mode => On
is
   --  Invokes the typed handler from a pre-extracted Request_Head and body
   --  buffer slice. Enforces Content-Length validity (400), body size bounds
   --  (413), JSON Content-Type (415), JSON decode/range errors (400 or 422),
   --  encode errors (500), and HEAD no-body semantics.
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
     with Pre  => Response_Body'Length >= Max_JSON_Error_Body_Size,
          Post => Response_Body_Len <= Response_Body'Length
                  and then Response_Headers.Count = 4
                  and then Response_Headers.Arena_Len <= 128
                  and then (if Head.Method = Method_HEAD then
                              Response_Body_Len = 0);

   --  Convenience overload extracting Request_Head from HTTP/2 Field_List.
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
     with Pre  => Response_Body'Length >= Max_JSON_Error_Body_Size,
          Post => Response_Body_Len <= Response_Body'Length
                  and then Response_Headers.Count = 4
                  and then Response_Headers.Arena_Len <= 128;

end HTTP2_Router.JSON_Endpoint;
