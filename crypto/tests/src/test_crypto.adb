--  Unit test suite for the standalone Crypto crate.

with Ada.Text_IO;
with Interfaces;
with Crypto.Types;
with Crypto.SHA256;
with Crypto.MD5;
with Crypto.Encoding;
with Crypto.Constant_Time;

procedure Test_Crypto is
   use Crypto.Types;
   use Crypto.SHA256;
   use Crypto.Encoding;
   use Crypto.Constant_Time;
   use type Interfaces.Unsigned_8;

   Passed : Natural := 0;
   Failed : Natural := 0;

   procedure Check (Condition : Boolean; Name : String);
   function From_String (S : String) return Octet_Array;
   function To_String (A : Octet_Array) return String;
   function Hex_Of (Data : Octet_Array) return String;
   procedure Test_SHA256_Vectors;
   procedure Test_HMAC_And_PBKDF2;
   procedure Test_MD5_Vectors;
   procedure Test_Base64;
   procedure Test_Base64URL;
   procedure Test_Constant_Time;

   procedure Check (Condition : Boolean; Name : String) is
   begin
      if Condition then
         Passed := Passed + 1;
      else
         Failed := Failed + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Name);
      end if;
   end Check;

   function From_String (S : String) return Octet_Array is
      Res : Octet_Array (1 .. S'Length) := [others => 0];
   begin
      for I in 0 .. S'Length - 1 loop
         Res (1 + I) := Character'Pos (S (S'First + I));
      end loop;
      return Res;
   end From_String;

   function To_String (A : Octet_Array) return String is
      Res : String (1 .. A'Length);
   begin
      for I in 0 .. A'Length - 1 loop
         Res (1 + I) := Character'Val (A (A'First + I));
      end loop;
      return Res;
   end To_String;

   function Hex_Of (Data : Octet_Array) return String is
      Buf  : Octet_Array (1 .. Data'Length * 2) := [others => 0];
      Last : Byte_Count;
      Stat : Crypto_Status;
   begin
      To_Hex_Lower (Data, Buf, Last, Stat);
      if not Is_OK (Stat) or else Last /= Buf'Length then
         return "";
      end if;
      return To_String (Buf (1 .. Last));
   end Hex_Of;

   procedure Test_SHA256_Vectors is
      Empty_Data : constant Octet_Array (1 .. 0) := [others => 0];
      D_Empty    : constant SHA256_Digest := Crypto.SHA256.Digest (Empty_Data);
      D_ABC      : constant SHA256_Digest :=
        Crypto.SHA256.Digest (From_String ("abc"));
      Ctx        : SHA256_Context;
      D_Inc      : SHA256_Digest;
   begin
      Check
        (Hex_Of (D_Empty) =
         "e3b0c44298fc1c149afbf4c8996fb924"
         & "27ae41e4649b934ca495991b7852b855",
         "SHA-256 empty vector");
      Check
        (Hex_Of (D_ABC) =
         "ba7816bf8f01cfea414140de5dae2223"
         & "b00361a396177a9cb410ff61f20015ad",
         "SHA-256 abc vector");

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, From_String ("a"));
      SHA256_Update (Ctx, From_String ("bc"));
      SHA256_Final (Ctx, D_Inc);
      Check (D_Inc = D_ABC, "SHA-256 incremental matches one-shot");
   end Test_SHA256_Vectors;

   procedure Test_HMAC_And_PBKDF2 is
      Key  : constant Octet_Array (1 .. 20) := [others => 16#0B#];
      Data : constant Octet_Array := From_String ("Hi There");
      Mac  : constant SHA256_Digest := HMAC_SHA256 (Key, Data);
      Mac2 : constant SHA256_Digest :=
        HMAC_SHA256_2 (Key, From_String ("Hi "), From_String ("There"));
      Mac5 : constant SHA256_Digest :=
        HMAC_SHA256_5
          (Key,
           From_String ("H"),
           From_String ("i"),
           From_String (" "),
           From_String ("Th"),
           From_String ("ere"));
      DK1  : constant SHA256_Digest :=
        PBKDF2_HMAC_SHA256
          (From_String ("password"), From_String ("salt"), 1);
      DK2  : constant SHA256_Digest :=
        PBKDF2_HMAC_SHA256
          (From_String ("password"), From_String ("salt"), 2);
   begin
      --  RFC 4231 Test Case 1
      Check
        (Hex_Of (Mac) =
         "b0344c61d8db38535ca8afceaf0bf12b"
         & "881dc200c9833da726e9376c2e32cff7",
         "HMAC-SHA-256 RFC 4231 TC1");
      Check (Mac2 = Mac, "HMAC_SHA256_2 matches HMAC_SHA256");
      Check (Mac5 = Mac, "HMAC_SHA256_5 matches HMAC_SHA256");

      --  RFC 6070 / PBKDF2-HMAC-SHA-256 vectors
      Check
        (Hex_Of (DK1) =
         "120fb6cffcf8b32c43e7225256c4f837"
         & "a86548c92ccc35480805987cb70be17b",
         "PBKDF2-HMAC-SHA-256 iter=1");
      Check
        (Hex_Of (DK2) =
         "ae4d0c95af6b46d32d0adff928f06dd0"
         & "2a303f8ef3c251dfd6e2d85a95474c43",
         "PBKDF2-HMAC-SHA-256 iter=2");
   end Test_HMAC_And_PBKDF2;

   procedure Test_MD5_Vectors is
      Empty_Data : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      Check
        (Hex_Of (Crypto.MD5.Digest (Empty_Data)) =
         "d41d8cd98f00b204e9800998ecf8427e",
         "MD5 empty vector");
      Check
        (Hex_Of (Crypto.MD5.Digest (From_String ("abc"))) =
         "900150983cd24fb0d6963f7d28e17f72",
         "MD5 abc vector");
   end Test_MD5_Vectors;

   procedure Test_Base64 is
      Out_Buf : Octet_Array (1 .. 64) := [others => 0];
      Dec_Buf : Octet_Array (1 .. 64) := [others => 0];
      Last    : Byte_Count;
      Stat    : Crypto_Status;
   begin
      Base64_Encode (From_String ("foobar"), Out_Buf, Last, Stat);
      Check
        (Is_OK (Stat) and then To_String (Out_Buf (1 .. Last)) = "Zm9vYmFy",
         "Base64 encode foobar");

      Base64_Decode (Out_Buf (1 .. Last), Dec_Buf, Last, Stat);
      Check
        (Is_OK (Stat) and then To_String (Dec_Buf (1 .. Last)) = "foobar",
         "Base64 decode foobar");

      Base64_Encode (From_String ("f"), Out_Buf, Last, Stat);
      Check (Is_OK (Stat) and then To_String (Out_Buf (1 .. Last)) = "Zg==",
             "Base64 encode f");

      --  Non-canonical trailing bits must be rejected (Zg== vs Zh==)
      Base64_Decode (From_String ("Zh=="), Dec_Buf, Last, Stat);
      Check (Stat = Status_Invalid_Base64,
             "Base64 rejects non-zero padding bits");

      Base64_Decode (From_String ("abc"), Dec_Buf, Last, Stat);
      Check (Stat = Status_Invalid_Base64,
             "Base64 rejects non-multiple-of-4 length");
   end Test_Base64;

   procedure Test_Base64URL is
      Raw_32  : Octet_Array (1 .. 32);
      Enc_Buf : Octet_Array (1 .. 64) := [others => 0];
      Dec_Buf : Octet_Array (1 .. 64) := [others => 0];
      Last    : Byte_Count;
      Stat    : Crypto_Status;
   begin
      --  Bytes exercising '-' (62) and '_' (63) in Base64URL
      Base64URL_Encode_Unpadded
        ([16#FB#, 16#FF#, 16#BF#], Enc_Buf, Last, Stat);
      Check (Is_OK (Stat) and then To_String (Enc_Buf (1 .. Last)) = "-_-_",
             "Base64URL encodes - and _");

      Base64URL_Decode_Unpadded (Enc_Buf (1 .. Last), Dec_Buf, Last, Stat);
      Check (Is_OK (Stat) and then Last = 3
             and then Dec_Buf (1) = 16#FB#
             and then Dec_Buf (2) = 16#FF#
             and then Dec_Buf (3) = 16#BF#,
             "Base64URL decodes - and _");

      --  32-byte token round-trip (43 unpadded chars)
      for I in Raw_32'Range loop
         Raw_32 (I) := Octet ((I * 13 + 7) mod 256);
      end loop;
      Base64URL_Encode_Unpadded (Raw_32, Enc_Buf, Last, Stat);
      Check (Is_OK (Stat) and then Last = 43,
             "Base64URL 32 bytes -> 43 chars");

      Base64URL_Decode_Unpadded (Enc_Buf (1 .. Last), Dec_Buf, Last, Stat);
      Check (Is_OK (Stat) and then Last = 32
             and then Constant_Time_Equal (Dec_Buf (1 .. 32), Raw_32),
             "Base64URL 32-byte round-trip");

      --  Strict rejections
      Base64URL_Decode_Unpadded (From_String ("A"), Dec_Buf, Last, Stat);
      Check (Stat = Status_Invalid_Base64,
             "Base64URL rejects length mod 4 = 1");

      Base64URL_Decode_Unpadded (From_String ("Zg=="), Dec_Buf, Last, Stat);
      Check (Stat = Status_Invalid_Base64,
             "Base64URL rejects padding =");

      Base64URL_Decode_Unpadded (From_String ("Zh"), Dec_Buf, Last, Stat);
      Check (Stat = Status_Invalid_Base64,
             "Base64URL rejects non-zero trailing bits");
   end Test_Base64URL;

   procedure Test_Constant_Time is
      A : constant Octet_Array := From_String ("secret-token-123");
      B : constant Octet_Array := From_String ("secret-token-123");
      C : constant Octet_Array := From_String ("secret-token-124");
      D : constant Octet_Array := From_String ("short");
   begin
      Check (Constant_Time_Equal (A, B), "Constant_Time_Equal identical");
      Check (not Constant_Time_Equal (A, C), "Constant_Time_Equal diff byte");
      Check (not Constant_Time_Equal (A, D), "Constant_Time_Equal diff len");
   end Test_Constant_Time;

begin
   Test_SHA256_Vectors;
   Test_HMAC_And_PBKDF2;
   Test_MD5_Vectors;
   Test_Base64;
   Test_Base64URL;
   Test_Constant_Time;

   Ada.Text_IO.Put_Line
     ("Crypto tests: "
      & Natural'Image (Passed) & " passed,"
      & Natural'Image (Failed) & " failed.");

   if Failed > 0 then
      raise Program_Error with "Crypto tests failed";
   end if;
end Test_Crypto;
