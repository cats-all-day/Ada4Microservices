--  Pure HTTP/2 <-> json_binder glue: request prechecks (413/400/415),
--  error-to-HTTP mapping, structured JSON error response builders, and a
--  generic typed response encoder for bodyless methods (GET/DELETE).

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Routing;
with HTTP2_Router.Types;  use HTTP2_Router.Types;

package HTTP2_Router.JSON_Glue
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;

   --  Maps json_binder error kinds to HTTP status codes.
   --  When Map_Schema_To_400 is True (default), schema/range/overflow errors
   --  map to 400 Bad Request; otherwise delegates to JSON_Binder.Routing
   --  (422 Unprocessable Entity). Error_Buffer_Exhausted always maps to 413
   --  and Error_Invalid_State always maps to 500.
   function Map_Bind_Error_To_HTTP
     (Err               : Bind_Error_Kind;
      Map_Schema_To_400 : Boolean := True) return HTTP_Status_Code
   is (case Err is
         when Bind_OK =>
            Status_200_OK,
         when Error_Buffer_Exhausted =>
            Status_413_Payload_Too_Large,
         when Error_Invalid_State =>
            Status_500_Internal_Server_Error,
         when Error_Malformed_JSON
            | Error_Unexpected_EOF
            | Error_Trailing_Data
            | Error_Max_Depth_Exceeded
            | Error_Invalid_UTF8 =>
            Status_400_Bad_Request,
         when Error_Type_Mismatch
            | Error_Missing_Required_Field
            | Error_Unknown_Field
            | Error_Duplicate_Field
            | Error_String_Overflow
            | Error_Number_Overflow
            | Error_Array_Overflow
            | Error_Invalid_Value =>
            (if Map_Schema_To_400 then
               Status_400_Bad_Request
             else
               HTTP_Status_Code
                 (JSON_Binder.Routing.Map_Decode_Error_To_HTTP (Err))));

   type JSON_Precheck_Outcome is
     (Precheck_OK,
      Precheck_Bad_Content_Length,
      Precheck_Payload_Too_Large,
      Precheck_Unsupported_Media_Type);

   --  Checks Content-Length validity, body size limit (including streaming
   --  overflow flag), and JSON Content-Type header before invoking the binder.
   procedure Check_JSON_Request_Preconditions
     (Head               : Request_Head;
      Body_Len           : Natural;
      Body_Overflowed    : Boolean;
      Max_Body_Bytes     : Request_Body_Len_Type;
      Check_Content_Type : Boolean;
      Outcome            : out JSON_Precheck_Outcome;
      HTTP_Status        : out HTTP_Status_Code;
      Bind_Err           : out Bind_Status)
     with Contract_Cases =>
       (Head.Content_Length_Bad =>
          Outcome = Precheck_Bad_Content_Length
          and then HTTP_Status = Status_400_Bad_Request
          and then not Is_OK (Bind_Err),

        not Head.Content_Length_Bad
        and then (Body_Overflowed
                  or else Body_Len > Max_Body_Bytes
                  or else (Head.Has_Content_Length
                           and then Head.Content_Length >
                                      HTTP2.Types.UInt32 (Max_Body_Bytes))) =>
          Outcome = Precheck_Payload_Too_Large
          and then HTTP_Status = Status_413_Payload_Too_Large
          and then not Is_OK (Bind_Err),

        not Head.Content_Length_Bad
        and then not Body_Overflowed
        and then Body_Len <= Max_Body_Bytes
        and then (not Head.Has_Content_Length
                  or else Head.Content_Length <=
                            HTTP2.Types.UInt32 (Max_Body_Bytes))
        and then Check_Content_Type
        and then (not Head.Has_Content_Type
                  or else Head.Content_Type_Too_Long) =>
          Outcome = Precheck_Unsupported_Media_Type
          and then HTTP_Status = Status_415_Unsupported_Media_Type
          and then not Is_OK (Bind_Err),

        others =>
          (if Outcome = Precheck_OK then
             HTTP_Status = Status_200_OK and then Is_OK (Bind_Err)
           else
             Outcome = Precheck_Unsupported_Media_Type
             and then HTTP_Status = Status_415_Unsupported_Media_Type
             and then not Is_OK (Bind_Err)));

   procedure Build_JSON_Response_Headers
     (Status   : HTTP_Status_Code;
      Body_Len : Interfaces.Unsigned_64;
      Fields   : out HTTP2.HPACK.Field_List)
     with Post => Fields.Count = 4 and then Fields.Arena_Len <= 128;

   Max_JSON_Error_Body_Size : constant := 128;

   --  Builds HTTP/2 JSON response headers and structured error body:
   --    {"error":"<code>","offset":<n>,"field_index":<n>}
   --  Respects HEAD requests by setting Body_Len = 0 while keeping the exact
   --  content-length header.
   procedure Build_JSON_Error_Response
     (HTTP_Status : HTTP_Status_Code;
      Err_Status  : Bind_Status;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
     with Pre  => Body_Buf'Length >= Max_JSON_Error_Body_Size,
          Post => Body_Len <= Body_Buf'Length
                  and then Body_Len <= Max_JSON_Error_Body_Size
                  and then Headers.Count = 4
                  and then Headers.Arena_Len <= 128
                  and then (if Head_Only then Body_Len = 0);

   --  Generic typed JSON response encoder for endpoints without a JSON request
   --  body (e.g., GET/DELETE handlers returning a typed Ada record).
   generic
      type Response_Type is private;
      Default_Response : Response_Type;
      with procedure Encode_Response
        (State  : in out Writer_State;
         Output : in out JSON_Parser.Types.Octet_Array;
         Value  : Response_Type;
         Status : out Bind_Status);
   procedure Encode_Typed_Response
     (Value             : Response_Type;
      Status_Code       : HTTP_Status_Code;
      Head_Only         : Boolean;
      Response_Headers  : out HTTP2.HPACK.Field_List;
      Response_Body     : out HTTP2.Types.Octet_Array;
      Response_Body_Len : out Natural;
      HTTP_Status       : out HTTP_Status_Code;
      Encode_Status     : out Bind_Status;
      Max_Depth         : JSON_Parser.Types.Depth_Limit := 32)
     with Pre  => Response_Body'Length >= Max_JSON_Error_Body_Size,
          Post => Response_Body_Len <= Response_Body'Length
                  and then Response_Headers.Count = 4
                  and then Response_Headers.Arena_Len <= 128
                  and then (if Head_Only then Response_Body_Len = 0);

   --  Appends extra response headers (e.g. Set-Cookie, Cache-Control) to a
   --  JSON response Field_List built by Encode_Typed_Response or
   --  Build_JSON_Response_Headers.
   procedure Append_Extra_Headers
     (Target : in out HTTP2.HPACK.Field_List;
      Extra  : HTTP2.HPACK.Field_List)
     with Always_Terminates,
          Pre  => Target.Count + Extra.Count <= HTTP2.HPACK.Max_Header_Fields
                  and then Target.Arena_Len <=
                             HTTP2.HPACK.Max_Field_Arena_Bytes
                             - Extra.Arena_Len,
          Post => Target.Count = Target'Old.Count + Extra.Count
                  and then Target.Arena_Len =
                             Target'Old.Arena_Len + Extra.Arena_Len;

end HTTP2_Router.JSON_Glue;
