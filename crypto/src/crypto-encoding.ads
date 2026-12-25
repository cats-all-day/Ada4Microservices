--  Pure Ada/SPARK encoding primitives: lowercase hexadecimal, strict RFC 4648
--  Base64, and strict unpadded RFC 4648 Section 5 Base64URL.

with Interfaces;
with Crypto.Types; use Crypto.Types;

package Crypto.Encoding
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   --  Lowercase hexadecimal encoding.
   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Data'Length <= Max_Buffer_Length / 2
          and then Last = 2 * Data'Length
          and then Output'Length >= Last
        else
          Last = 0);

   --  RFC 4648 Base64 encoding and strict decoding.
   Max_Base64_Input_Length : constant Byte_Count :=
     (Max_Buffer_Length / 4) * 3;

   function Base64_Encoded_Length
     (Input_Len : Byte_Count) return Byte_Count
   is (((Input_Len + 2) / 3) * 4)
     with Pre => Input_Len <= Max_Base64_Input_Length;

   procedure Base64_Encode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Input'Length <= Max_Base64_Input_Length
          and then Last = Base64_Encoded_Length (Input'Length)
          and then Output'Length >= Last
        else
          Last = 0);

   procedure Base64_Decode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Last <= Output'Length
          and then Last <= Input'Length
        else
          Last = 0);

   --  RFC 4648 Section 5 unpadded Base64URL encoding and strict decoding.
   function Is_Base64URL_Byte (B : Octet) return Boolean is
     ((B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else (B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9'))
      or else B = Character'Pos ('-')
      or else B = Character'Pos ('_'));

   function Base64URL_Encoded_Length
     (Input_Len : Byte_Count) return Byte_Count
   is ((Input_Len / 3) * 4
       + (if Input_Len mod 3 = 0 then 0
          elsif Input_Len mod 3 = 1 then 2
          else 3))
     with Pre => Input_Len <= Max_Base64_Input_Length;

   procedure Base64URL_Encode_Unpadded
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
     with Always_Terminates,
          Post =>
       Is_OK (Status) =
         (Input'Length <= Max_Base64_Input_Length
          and then Output'Length >= Base64URL_Encoded_Length (Input'Length))
       and then
         (if Is_OK (Status) then
            Last = Base64URL_Encoded_Length (Input'Length)
            and then
              (for all I in 0 .. Last - 1 =>
                 Is_Base64URL_Byte (Output (Output'First + I)))
          else
            Last = 0);

   procedure Base64URL_Decode_Unpadded
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
     with Always_Terminates,
          Post =>
       (if Is_OK (Status) then
          Last <= Output'Length
          and then Last <= Input'Length
        else
          Last = 0);

end Crypto.Encoding;
