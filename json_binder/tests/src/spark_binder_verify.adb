--  Implementation of Spark_Binder_Verify helpers.

package body Spark_Binder_Verify
  with SPARK_Mode => On
is

   procedure Decode_Int64_Plain
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Integer_64;
      Status : out Bind_Status)
   is
   begin
      Decode_Int64 (Input, State, Value, Status);
   end Decode_Int64_Plain;

end Spark_Binder_Verify;
