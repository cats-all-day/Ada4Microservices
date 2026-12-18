--  Pure HTTP/2 routing helpers for JSON content-type negotiation, error code
--  mapping, and atomic structured JSON error response bodies.

with JSON_Parser.Types; use JSON_Parser.Types;
with JSON_Binder.Types; use JSON_Binder.Types;

package JSON_Binder.Routing
  with Pure, SPARK_Mode => On
is
   subtype HTTP_Status_Code is Positive range 100 .. 599;

   HTTP_200_OK                    : constant HTTP_Status_Code := 200;
   HTTP_201_Created               : constant HTTP_Status_Code := 201;
   HTTP_204_No_Content            : constant HTTP_Status_Code := 204;
   HTTP_400_Bad_Request           : constant HTTP_Status_Code := 400;
   HTTP_413_Payload_Too_Large     : constant HTTP_Status_Code := 413;
   HTTP_415_Unsupported_Media_Type : constant HTTP_Status_Code := 415;
   HTTP_422_Unprocessable_Entity  : constant HTTP_Status_Code := 422;
   HTTP_500_Internal_Server_Error : constant HTTP_Status_Code := 500;

   Content_Type_JSON : constant String := "application/json";

   --  RFC 9110 OWS + ASCII case-insensitive "application/json" followed by
   --  end-of-header, OWS, or ';' media-type parameter delimiter.
   function Is_JSON_Content_Type (Header_Value : Octet_Array) return Boolean;

   function Map_Decode_Error_To_HTTP
     (Err : Bind_Error_Kind) return HTTP_Status_Code
   is (case Err is
         when Bind_OK =>
            HTTP_200_OK,
         when Error_Malformed_JSON
            | Error_Unexpected_EOF
            | Error_Trailing_Data
            | Error_Max_Depth_Exceeded
            | Error_Invalid_UTF8 =>
            HTTP_400_Bad_Request,
         when Error_Type_Mismatch
            | Error_Missing_Required_Field
            | Error_Unknown_Field
            | Error_Duplicate_Field
            | Error_String_Overflow
            | Error_Number_Overflow
            | Error_Array_Overflow
            | Error_Invalid_Value =>
            HTTP_422_Unprocessable_Entity,
         when Error_Buffer_Exhausted =>
            HTTP_413_Payload_Too_Large,
         when Error_Invalid_State =>
            HTTP_500_Internal_Server_Error);

   type Dispatch_Outcome is
     (Dispatch_OK,
      Dispatch_Unsupported_Media_Type,
      Dispatch_Decode_Error,
      Dispatch_Handler_Error,
      Dispatch_Encode_Error);

   type Route_Dispatch_Result is record
      Outcome     : Dispatch_Outcome := Dispatch_OK;
      HTTP_Status : HTTP_Status_Code := HTTP_200_OK;
      Status      : Bind_Status      := Status_OK;
   end record;

   --  Atomically serialize:
   --    {"error":"<code>","offset":<n>,"field_index":<n>}
   --  Uses dry-run sizing so Output is completely untouched on failure.
   procedure Encode_Error_Body
     (Err_Status    : Bind_Status;
      Output        : in out Octet_Array;
      Written       : out Byte_Count;
      Encode_Status : out Bind_Status)
     with Post => (if Is_OK (Encode_Status) then
                     Written <= Output'Length
                   else
                     Written = 0 and then Output = Output'Old);

end JSON_Binder.Routing;
