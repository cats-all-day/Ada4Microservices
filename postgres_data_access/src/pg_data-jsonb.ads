--  PostgreSQL JSONB binary/text wire codec (version byte 0x01 + RFC 8259
--  UTF-8 JSON), Param_List/Row_View integration, and generic typed record
--  binding over json_parser and json_binder with zero heap allocations.

with Interfaces;
with PG_Wire.Types;       use PG_Wire.Types;
with PG_Data.Types;       use PG_Data.Types;
with PG_Data.Values;      use PG_Data.Values;
with JSON_Parser.Types;
with JSON_Binder.Types;
with JSON_Binder.Decoder;
with JSON_Binder.Writer;

package PG_Data.JSONB
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   --  PostgreSQL binary JSONB wire format version prefix byte.
   JSONB_Binary_Version : constant Octet := 16#01#;

   --  Validate that JSON_Bytes is a complete, well-formed RFC 8259 JSON text.
   procedure Validate_JSON_Payload
     (JSON_Bytes : Octet_Array;
      Valid      : out Boolean;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Post => (if JSON_Bytes'Length = 0 then not Valid);

   --  Encode validated RFC 8259 JSON bytes into PostgreSQL binary JSONB wire
   --  format: [0x01] & JSON_Bytes.
   procedure Encode_JSONB_Binary
     (JSON_Bytes : Octet_Array;
      Output     : in out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Post =>
       (if Status = Data_OK then
          JSON_Bytes'Length >= 1
          and then JSON_Bytes'Length < Max_Buffer_Length
          and then Written = JSON_Bytes'Length + 1
          and then Written <= Output'Length
          and then Output (Output'First) = JSONB_Binary_Version
        else
          Written = 0);

   --  Decode PostgreSQL binary JSONB wire bytes ([0x01] & JSON) into Dest
   --  after validating the version byte and RFC 8259 JSON payload.
   procedure Decode_JSONB_Binary
     (Wire_Bytes : Octet_Array;
      Dest       : out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Post =>
       (if Status = Data_OK then
          Wire_Bytes'Length >= 2
          and then Wire_Bytes (Wire_Bytes'First) = JSONB_Binary_Version
          and then Written = Wire_Bytes'Length - 1
          and then Written <= Dest'Length
        else
          Written = 0);

   --  Bind validated RFC 8259 JSON bytes as a binary OID_JSONB parameter.
   procedure Bind_JSONB
     (Params     : in out Param_List;
      JSON_Bytes : Octet_Array;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                       and then Params.OIDs (Params.Count) = OID_JSONB
                       and then Params.Formats (Params.Count) = Format_Binary
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   --  Convenience overload binding an Ada String as a binary OID_JSONB param.
   procedure Bind_JSONB_String
     (Params    : in out Param_List;
      JSON_Text : String;
      Status    : out Data_Status;
      Options   : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                       and then Params.OIDs (Params.Count) = OID_JSONB
                       and then Params.Formats (Params.Count) = Format_Binary
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   --  Read a binary (0x01-prefixed) or text JSONB column from Row into Dest,
   --  validating the JSON payload with json_parser.
   procedure Read_JSONB
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out Octet_Array;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => Len <= Dest'Length
                  and then (if Is_Null then Len = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   --  Compile-time typed JSONB record binder/reader over json_binder.
   generic
      type Value_Type is private;
      Default_Value  : Value_Type;
      Max_JSON_Bytes : Positive := Max_Param_Buffer;
      with procedure Decode_Value
        (Input  : JSON_Parser.Types.Octet_Array;
         State  : in out JSON_Binder.Decoder.Decoder_State;
         Value  : out Value_Type;
         Status : out JSON_Binder.Types.Bind_Status);
      with procedure Encode_Value
        (State  : in out JSON_Binder.Writer.Writer_State;
         Output : in out JSON_Parser.Types.Octet_Array;
         Value  : Value_Type;
         Status : out JSON_Binder.Types.Bind_Status);
   package Typed_JSONB is

      procedure Bind_Param
        (Params    : in out Param_List;
         Value     : Value_Type;
         Status    : out Data_Status;
         Max_Depth : JSON_Parser.Types.Depth_Limit := 32)
        with Pre  => Is_Valid_Params (Params)
                     and then Max_JSON_Bytes < Max_Param_Buffer,
             Post => Is_Valid_Params (Params)
                     and then
                       (if Status = Data_OK then
                          Params.Count = Params.Count'Old + 1
                          and then Params.OIDs (Params.Count) = OID_JSONB
                          and then
                            Params.Formats (Params.Count) = Format_Binary
                        else
                          Params.Count = Params.Count'Old
                          and then Params.Buf_Used = Params.Buf_Used'Old);

      procedure Read_Column
        (Row        : Row_View;
         Data       : Octet_Array;
         Col        : Column_Index;
         Allow_Null : Boolean;
         Value      : out Value_Type;
         Is_Null    : out Boolean;
         Status     : out Data_Status;
         Options    : JSON_Binder.Types.Bind_Options :=
           JSON_Binder.Types.Default_Bind_Options)
        with Pre  => Row_Spans_In_Bounds (Row, Data)
                     and then Max_JSON_Bytes <= Max_Buffer_Length,
             Post => (if not Allow_Null and then Status = Data_OK then
                        not Is_Null);

   end Typed_JSONB;

end PG_Data.JSONB;
