--  Thin status-mapping wrappers delegating to Standard.Crypto.Encoding.

package body PG_Wire.Crypto
  with SPARK_Mode => On
is
   function Map_Status
     (S : Standard.Crypto.Types.Crypto_Status) return Wire_Status
     with Post =>
       Is_OK (Map_Status'Result) = Standard.Crypto.Types.Is_OK (S);

   function Map_Status
     (S : Standard.Crypto.Types.Crypto_Status) return Wire_Status
   is
   begin
      case S is
         when Standard.Crypto.Types.Status_OK =>
            return Status_OK;
         when Standard.Crypto.Types.Status_Buffer_Too_Small =>
            return Make_Error (Buffer_Too_Small);
         when Standard.Crypto.Types.Status_Input_Too_Large =>
            return Make_Error (Message_Too_Large);
         when Standard.Crypto.Types.Status_Invalid_Base64 =>
            return Make_Error (Invalid_Base64);
      end case;
   end Map_Status;

   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      C_Stat : Standard.Crypto.Types.Crypto_Status;
   begin
      Standard.Crypto.Encoding.To_Hex_Lower (Data, Output, Last, C_Stat);
      Status := Map_Status (C_Stat);
   end To_Hex_Lower;

   procedure Base64_Encode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      C_Stat : Standard.Crypto.Types.Crypto_Status;
   begin
      Standard.Crypto.Encoding.Base64_Encode (Input, Output, Last, C_Stat);
      Status := Map_Status (C_Stat);
   end Base64_Encode;

   procedure Base64_Decode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      C_Stat : Standard.Crypto.Types.Crypto_Status;
   begin
      Standard.Crypto.Encoding.Base64_Decode (Input, Output, Last, C_Stat);
      Status := Map_Status (C_Stat);
   end Base64_Decode;

end PG_Wire.Crypto;
