--  Generic composable typed web route contract connecting HTTP/2 request and
--  response byte buffers directly to typed Ada records without reflection.

with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Routing; use JSON_Binder.Routing;

generic
   type Request_Type is private;
   Default_Request : Request_Type;
   type Response_Type is private;
   Default_Response : Response_Type;
   with procedure Decode_Request
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Request_Type;
      Status : out Bind_Status);
   with procedure Encode_Response
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Response_Type;
      Status : out Bind_Status);
   with procedure Handle_Request
     (Request     : Request_Type;
      Response    : out Response_Type;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);
package JSON_Binder.Endpoint
  with SPARK_Mode => On
is

   procedure Dispatch
     (Request_Body       : Octet_Array;
      Content_Type       : Octet_Array;
      Response_Body      : in out Octet_Array;
      Response_Length    : out Byte_Count;
      Result             : out Route_Dispatch_Result;
      Options            : Bind_Options := Default_Bind_Options;
      Check_Content_Type : Boolean := True)
     with Post => Response_Length <= Response_Body'Length;

end JSON_Binder.Endpoint;
