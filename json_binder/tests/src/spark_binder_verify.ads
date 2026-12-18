--  SPARK_Mode => On verification unit instantiating JSON_Binder generics
--  (including a nested DTO through Codec and Endpoint) so GNATprove proves
--  every VC inside generic bodies.

with Interfaces;
with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Routing; use JSON_Binder.Routing;
with JSON_Binder.Bounded_Strings;
with JSON_Binder.Codec;
with JSON_Binder.Endpoint;

package Spark_Binder_Verify
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.IEEE_Float_64;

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
   subtype Tag_Count_Type is Natural range 0 .. 8;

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

   --  Realistic nested DTO exercising bounded strings, tight signed/modular
   --  subtypes, IEEE float64, nullable nested object, and bounded array.
   type Address_DTO is record
      City : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
      Zip  : Port_Number := 1;
   end record;

   Default_Address : constant Address_DTO :=
     (City => (Length => 0, Data => [others => 0]),
      Zip  => 1);

   type Order_DTO is record
      Id           : Interfaces.Integer_64       := 0;
      Customer     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
      Port         : Port_Number                 := 1;
      Priority     : Priority_Byte               := 0;
      Amount       : Interfaces.IEEE_Float_64    := 0.0;
      Expedited    : Boolean                     := False;
      Has_Shipping : Boolean                     := False;
      Shipping     : Address_DTO                 := Default_Address;
      Tag_Count    : Tag_Count_Type              := 0;
      Tags         : Int_List_8                  := [others => 0];
   end record;

   Default_Order : constant Order_DTO :=
     (Id           => 0,
      Customer     => (Length => 0, Data => [others => 0]),
      Port         => 1,
      Priority     => 0,
      Amount       => 0.0,
      Expedited    => False,
      Has_Shipping => False,
      Shipping     => Default_Address,
      Tag_Count    => 0,
      Tags         => [others => 0]);

   type Order_Response_DTO is record
      Accepted : Boolean                     := False;
      Order_Id : Interfaces.Integer_64       := 0;
      Total    : Interfaces.IEEE_Float_64    := 0.0;
      Note     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
   end record;

   Default_Order_Response : constant Order_Response_DTO :=
     (Accepted => False,
      Order_Id => 0,
      Total    => 0.0,
      Note     => (Length => 0, Data => [others => 0]));

   procedure Decode_Address
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Address_DTO;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Encode_Address
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Address_DTO;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Decode_Nullable_Address is new Decode_Nullable
     (Inner_Type    => Address_DTO,
      Default_Inner => Default_Address,
      Decode_Inner  => Decode_Address);

   procedure Decode_Order
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Order_DTO;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Encode_Order
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Order_DTO;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Decode_Order_Response
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Order_Response_DTO;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Encode_Order_Response
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Order_Response_DTO;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Handle_Order
     (Request     : Order_DTO;
      Response    : out Order_Response_DTO;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);

   package Order_Codec is new JSON_Binder.Codec
     (Value_Type    => Order_DTO,
      Default_Value => Default_Order,
      Decode_Value  => Decode_Order,
      Encode_Value  => Encode_Order);

   package Order_Endpoint is new JSON_Binder.Endpoint
     (Request_Type     => Order_DTO,
      Default_Request  => Default_Order,
      Response_Type    => Order_Response_DTO,
      Default_Response => Default_Order_Response,
      Decode_Request   => Decode_Order,
      Encode_Response  => Encode_Order_Response,
      Handle_Request   => Handle_Order);

end Spark_Binder_Verify;
