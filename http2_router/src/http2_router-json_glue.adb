--  Implementation of HTTP2_Router.JSON_Glue.

with JSON_Binder.Decoder;
with JSON_Binder.Codec;

package body HTTP2_Router.JSON_Glue
  with SPARK_Mode => On
is
   use HTTP2.Types;

   procedure Check_JSON_Request_Preconditions
     (Head               : Request_Head;
      Body_Len           : Natural;
      Body_Overflowed    : Boolean;
      Max_Body_Bytes     : Request_Body_Len_Type;
      Check_Content_Type : Boolean;
      Outcome            : out JSON_Precheck_Outcome;
      HTTP_Status        : out HTTP_Status_Code;
      Bind_Err           : out Bind_Status)
   is
   begin
      if Head.Content_Length_Bad then
         Outcome     := Precheck_Bad_Content_Length;
         HTTP_Status := Status_400_Bad_Request;
         Bind_Err    := Make_Error (Error_Invalid_Value);
         return;
      end if;

      if Body_Overflowed
        or else Body_Len > Max_Body_Bytes
        or else (Head.Has_Content_Length
                 and then Head.Content_Length > UInt32 (Max_Body_Bytes))
      then
         Outcome     := Precheck_Payload_Too_Large;
         HTTP_Status := Status_413_Payload_Too_Large;
         Bind_Err    := Make_Error (Error_Buffer_Exhausted);
         return;
      end if;

      if Check_Content_Type then
         if not Head.Has_Content_Type or else Head.Content_Type_Too_Long then
            Outcome     := Precheck_Unsupported_Media_Type;
            HTTP_Status := Status_415_Unsupported_Media_Type;
            Bind_Err    := Make_Error (Error_Type_Mismatch);
            return;
         end if;

         declare
            CT_Len  : constant Header_Text_Length_Type :=
              Head.Content_Type.Length;
            CT_JSON : JSON_Parser.Types.Octet_Array
              (1 .. Max_Header_Text_Length);
         begin
            Copy_HTTP2_To_JSON (Head.Content_Type.Data, CT_JSON, CT_Len);
            if not JSON_Binder.Routing.Is_JSON_Content_Type
                     (CT_JSON (1 .. CT_Len))
            then
               Outcome     := Precheck_Unsupported_Media_Type;
               HTTP_Status := Status_415_Unsupported_Media_Type;
               Bind_Err    := Make_Error (Error_Type_Mismatch);
               return;
            end if;
         end;
      end if;

      Outcome     := Precheck_OK;
      HTTP_Status := Status_200_OK;
      Bind_Err    := JSON_Binder.Types.Status_OK;
   end Check_JSON_Request_Preconditions;

   procedure Build_JSON_Response_Headers
     (Status   : HTTP_Status_Code;
      Body_Len : Interfaces.Unsigned_64;
      Fields   : out HTTP2.HPACK.Field_List)
   is
   begin
      Build_Basic_Response_Headers
        (Status, Content_Type_JSON, Body_Len, Fields);
   end Build_JSON_Response_Headers;

   procedure Build_JSON_Error_Response
     (HTTP_Status : HTTP_Status_Code;
      Err_Status  : Bind_Status;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
   is
      Tmp    : JSON_Parser.Types.Octet_Array
        (1 .. Max_JSON_Error_Body_Size) := [others => 0];
      W_Len  : JSON_Parser.Types.Byte_Count;
      Enc_St : Bind_Status;
   begin
      Body_Buf := [others => 0];
      JSON_Binder.Routing.Encode_Error_Body (Err_Status, Tmp, W_Len, Enc_St);
      if not Is_OK (Enc_St) then
         Build_JSON_Response_Headers (HTTP_Status, 0, Headers);
         Body_Len := 0;
         return;
      end if;

      Build_JSON_Response_Headers
        (HTTP_Status, Interfaces.Unsigned_64 (W_Len), Headers);
      if Head_Only then
         Body_Len := 0;
      else
         Copy_JSON_To_HTTP2 (Tmp, Body_Buf, W_Len);
         Body_Len := W_Len;
      end if;
   end Build_JSON_Error_Response;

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
   is
      procedure Decode_Unused
        (Input  : JSON_Parser.Types.Octet_Array;
         State  : in out JSON_Binder.Decoder.Decoder_State;
         Val    : out Response_Type;
         Status : out Bind_Status)
        with Pre  => JSON_Binder.Decoder.Decoder_Valid (State, Input),
             Post => JSON_Binder.Decoder.Decoder_Valid (State, Input);

      procedure Decode_Unused
        (Input  : JSON_Parser.Types.Octet_Array;
         State  : in out JSON_Binder.Decoder.Decoder_State;
         Val    : out Response_Type;
         Status : out Bind_Status)
      is
      begin
         Val := Default_Response;
         JSON_Binder.Decoder.Decode_Null (Input, State, Status);
      end Decode_Unused;

      package Resp_Codec is new JSON_Binder.Codec
        (Value_Type    => Response_Type,
         Default_Value => Default_Response,
         Decode_Value  => Decode_Unused,
         Encode_Value  => Encode_Response);

      Tmp   : JSON_Parser.Types.Octet_Array (1 .. Max_Response_Body_Size) :=
        [others => 0];
      W_Len : JSON_Parser.Types.Byte_Count;
   begin
      Response_Body := [others => 0];
      Resp_Codec.Encode (Value, Tmp, W_Len, Encode_Status, Max_Depth);
      if not Is_OK (Encode_Status) then
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_JSON_Error_Response
           (Status_500_Internal_Server_Error,
            Encode_Status,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      if W_Len > Response_Body'Length then
         Encode_Status :=
           Make_Error (Error_Buffer_Exhausted, Offset => Response_Body'Length);
         HTTP_Status := Status_500_Internal_Server_Error;
         Build_JSON_Error_Response
           (Status_500_Internal_Server_Error,
            Encode_Status,
            Head_Only,
            Response_Headers,
            Response_Body,
            Response_Body_Len);
         return;
      end if;

      HTTP_Status := Status_Code;
      Build_JSON_Response_Headers
        (Status_Code, Interfaces.Unsigned_64 (W_Len), Response_Headers);
      if Head_Only then
         Response_Body_Len := 0;
      else
         Copy_JSON_To_HTTP2 (Tmp, Response_Body, W_Len);
         Response_Body_Len := W_Len;
      end if;
   end Encode_Typed_Response;

   procedure Append_Extra_Headers
     (Target : in out HTTP2.HPACK.Field_List;
      Extra  : HTTP2.HPACK.Field_List)
   is
      Base : constant HTTP2.HPACK.Arena_Length_Type := Target.Arena_Len;
   begin
      for I in 1 .. Extra.Arena_Len loop
         Target.Arena (Base + I) := Extra.Arena (I);
      end loop;
      Target.Arena_Len := Base + Extra.Arena_Len;

      for I in 1 .. Extra.Count loop
         pragma Loop_Invariant
           (Target.Count = Target'Loop_Entry.Count + I - 1);
         pragma Loop_Invariant
           (Target.Arena_Len = Base + Extra.Arena_Len);
         Target.Count := Target.Count + 1;
         declare
            S : HTTP2.HPACK.Field_Span renames Extra.Spans (I);
         begin
            if HTTP2.HPACK.Span_Valid (S, Extra.Arena_Len) then
               Target.Spans (Target.Count) :=
                 (Name_Offset  => Base + S.Name_Offset,
                  Name_Len     => S.Name_Len,
                  Value_Offset => Base + S.Value_Offset,
                  Value_Len    => S.Value_Len);
            else
               Target.Spans (Target.Count) := HTTP2.HPACK.Empty_Field_Span;
            end if;
         end;
      end loop;
   end Append_Extra_Headers;

end HTTP2_Router.JSON_Glue;
