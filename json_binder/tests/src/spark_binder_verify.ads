--  SPARK_Mode => On verification unit instantiating JSON_Binder generics so
--  GNATprove proves every VC inside generic bodies.

with Interfaces;
with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;

package Spark_Binder_Verify
  with SPARK_Mode => On
is
   subtype Port_Number is Positive range 1 .. 65_535;
   subtype Priority_Byte is Interfaces.Unsigned_8 range 0 .. 255;

   procedure Decode_Port is new Decode_Bounded_Int (Target_Int => Port_Number);
   procedure Decode_Priority is new Decode_Bounded_Mod
     (Target_Mod => Priority_Byte);

   procedure Decode_Int64_Plain
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Integer_64;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Decode_Nullable_Int is new Decode_Nullable
     (Inner_Type    => Interfaces.Integer_64,
      Default_Inner => 0,
      Decode_Inner  => Decode_Int64_Plain);

   type Int_List is array (Positive range <>) of Interfaces.Integer_64;
   subtype Int_List_8 is Int_List (1 .. 8);

   procedure Decode_Int_Array is new Decode_Array
     (Element_Type    => Interfaces.Integer_64,
      Default_Element => 0,
      Max_Elements    => 8,
      Element_Array   => Int_List,
      Decode_Element  => Decode_Int64_Plain);

   procedure Encode_Int64_Plain
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Encode_Int_Array is new Encode_Array
     (Element_Type   => Interfaces.Integer_64,
      Element_Array  => Int_List,
      Encode_Element => Encode_Int64_Plain);

   package Name_Strings is new JSON_Binder.Bounded_Strings (Max_Length => 64);

end Spark_Binder_Verify;
