--  Uniform composable zero-allocation document codec contract wrapping any
--  typed record decoder and writer with trailing-data rejection, dry-run
--  sizing, and two-pass atomic encoding.

with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;

generic
   type Value_Type is private;
   Default_Value : Value_Type;
   with procedure Decode_Value
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Value_Type;
      Status : out Bind_Status);
   with procedure Encode_Value
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Value_Type;
      Status : out Bind_Status);
package JSON_Binder.Codec
  with SPARK_Mode => On
is

   procedure Decode
     (Input   : Octet_Array;
      Value   : out Value_Type;
      Status  : out Bind_Status;
      Options : Bind_Options := Default_Bind_Options);

   procedure Measure
     (Value     : Value_Type;
      Length    : out Byte_Count;
      Status    : out Bind_Status;
      Max_Depth : Depth_Limit := 32)
     with Post => (if not Is_OK (Status) then Length = 0);

   procedure Encode
     (Value     : Value_Type;
      Output    : in out Octet_Array;
      Written   : out Byte_Count;
      Status    : out Bind_Status;
      Max_Depth : Depth_Limit := 32)
     with Post => (if Is_OK (Status) then Written <= Output'Length
                   else Written = 0);

end JSON_Binder.Codec;
