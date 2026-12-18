--  SPARK_Mode => On verification unit instantiating HTTP2_Router.JSON_Endpoint
--  and HTTP2_Router.JSON_Glue.Encode_Typed_Response on realistic typed DTOs.

with JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;
with HTTP2_Router.Types;  use HTTP2_Router.Types;
with HTTP2_Router.JSON_Glue;
with HTTP2_Router.JSON_Endpoint;

package Spark_Router_Verify
  with SPARK_Mode => On
is
   subtype Item_Quantity is Positive range 1 .. 10_000;
   package Name_Strings is new JSON_Binder.Bounded_Strings (Max_Length => 64);

   type Create_Item_Request is record
      Name     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
      Quantity : Item_Quantity := 1;
   end record;

   Default_Create_Item_Request : constant Create_Item_Request :=
     (Name     => (Length => 0, Data => [others => 0]),
      Quantity => 1);

   type Create_Item_Response is record
      Accepted : Boolean       := False;
      Item_Id  : Item_Quantity := 1;
      Name     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
   end record;

   Default_Create_Item_Response : constant Create_Item_Response :=
     (Accepted => False,
      Item_Id  => 1,
      Name     => (Length => 0, Data => [others => 0]));

   procedure Decode_Create_Item
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Create_Item_Request;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Encode_Create_Item_Response
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Create_Item_Response;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Handle_Create_Item
     (Request     : Create_Item_Request;
      Response    : out Create_Item_Response;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);

   package Create_Item_Endpoint is new HTTP2_Router.JSON_Endpoint
     (Request_Type     => Create_Item_Request,
      Default_Request  => Default_Create_Item_Request,
      Response_Type    => Create_Item_Response,
      Default_Response => Default_Create_Item_Response,
      Decode_Request   => Decode_Create_Item,
      Encode_Response  => Encode_Create_Item_Response,
      Handle_Request   => Handle_Create_Item);

   procedure Encode_Item_GET_Response is
     new HTTP2_Router.JSON_Glue.Encode_Typed_Response
       (Response_Type    => Create_Item_Response,
        Default_Response => Default_Create_Item_Response,
        Encode_Response  => Encode_Create_Item_Response);

end Spark_Router_Verify;
