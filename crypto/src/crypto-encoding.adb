--  Implementation of Crypto.Encoding.

package body Crypto.Encoding
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;

   B64_Alphabet : constant Octet_Array (1 .. 64) :=
     [16#41#, 16#42#, 16#43#, 16#44#, 16#45#, 16#46#, 16#47#, 16#48#,
      16#49#, 16#4A#, 16#4B#, 16#4C#, 16#4D#, 16#4E#, 16#4F#, 16#50#,
      16#51#, 16#52#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#,
      16#59#, 16#5A#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#,
      16#67#, 16#68#, 16#69#, 16#6A#, 16#6B#, 16#6C#, 16#6D#, 16#6E#,
      16#6F#, 16#70#, 16#71#, 16#72#, 16#73#, 16#74#, 16#75#, 16#76#,
      16#77#, 16#78#, 16#79#, 16#7A#, 16#30#, 16#31#, 16#32#, 16#33#,
      16#34#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#2B#, 16#2F#];

   subtype B64URL_Index is Natural range 0 .. 63;

   B64URL_Alphabet : constant array (B64URL_Index) of Octet :=
     [16#41#, 16#42#, 16#43#, 16#44#, 16#45#, 16#46#, 16#47#, 16#48#,
      16#49#, 16#4A#, 16#4B#, 16#4C#, 16#4D#, 16#4E#, 16#4F#, 16#50#,
      16#51#, 16#52#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#,
      16#59#, 16#5A#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#,
      16#67#, 16#68#, 16#69#, 16#6A#, 16#6B#, 16#6C#, 16#6D#, 16#6E#,
      16#6F#, 16#70#, 16#71#, 16#72#, 16#73#, 16#74#, 16#75#, 16#76#,
      16#77#, 16#78#, 16#79#, 16#7A#, 16#30#, 16#31#, 16#32#, 16#33#,
      16#34#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#2D#, 16#5F#];

   Hex_Digits : constant Octet_Array (1 .. 16) :=
     [16#30#, 16#31#, 16#32#, 16#33#, 16#34#, 16#35#, 16#36#, 16#37#,
      16#38#, 16#39#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#];

   function Encode_B64URL_Sextet (V : B64URL_Index) return Octet
     with Post => Is_Base64URL_Byte (Encode_B64URL_Sextet'Result);

   function Encode_B64URL_Sextet (V : B64URL_Index) return Octet is
   begin
      return B64URL_Alphabet (V);
   end Encode_B64URL_Sextet;

   procedure Decode_B64_Char
     (Ch     : Octet;
      Val    : out Natural;
      Is_Pad : out Boolean;
      Valid  : out Boolean)
     with Post =>
       Is_Pad = (Ch = Character'Pos ('='))
       and then (if Valid and then not Is_Pad then Val <= 63 else Val = 0);

   procedure Decode_B64_Char
     (Ch     : Octet;
      Val    : out Natural;
      Is_Pad : out Boolean;
      Valid  : out Boolean)
   is
   begin
      Val    := 0;
      Is_Pad := False;
      Valid  := False;

      if Ch >= Character'Pos ('A') and then Ch <= Character'Pos ('Z') then
         Val   := Natural (Ch - Character'Pos ('A'));
         Valid := True;
      elsif Ch >= Character'Pos ('a') and then Ch <= Character'Pos ('z') then
         Val   := 26 + Natural (Ch - Character'Pos ('a'));
         Valid := True;
      elsif Ch >= Character'Pos ('0') and then Ch <= Character'Pos ('9') then
         Val   := 52 + Natural (Ch - Character'Pos ('0'));
         Valid := True;
      elsif Ch = Character'Pos ('+') then
         Val   := 62;
         Valid := True;
      elsif Ch = Character'Pos ('/') then
         Val   := 63;
         Valid := True;
      elsif Ch = Character'Pos ('=') then
         Is_Pad := True;
         Valid  := True;
      end if;
   end Decode_B64_Char;

   procedure Decode_B64URL_Char
     (Ch    : Octet;
      Val   : out Natural;
      Valid : out Boolean)
     with Post =>
       Valid = Is_Base64URL_Byte (Ch)
       and then (if Valid then Val <= 63 else Val = 0);

   procedure Decode_B64URL_Char
     (Ch    : Octet;
      Val   : out Natural;
      Valid : out Boolean)
   is
   begin
      Val   := 0;
      Valid := False;

      if Ch >= Character'Pos ('A') and then Ch <= Character'Pos ('Z') then
         Val   := Natural (Ch - Character'Pos ('A'));
         Valid := True;
      elsif Ch >= Character'Pos ('a') and then Ch <= Character'Pos ('z') then
         Val   := 26 + Natural (Ch - Character'Pos ('a'));
         Valid := True;
      elsif Ch >= Character'Pos ('0') and then Ch <= Character'Pos ('9') then
         Val   := 52 + Natural (Ch - Character'Pos ('0'));
         Valid := True;
      elsif Ch = Character'Pos ('-') then
         Val   := 62;
         Valid := True;
      elsif Ch = Character'Pos ('_') then
         Val   := 63;
         Valid := True;
      end if;
   end Decode_B64URL_Char;

   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
   is
      B  : Octet;
      Hi : Positive;
      Lo : Positive;
   begin
      if Data'Length > Max_Buffer_Length / 2 then
         Last   := 0;
         Status := Status_Input_Too_Large;
         return;
      end if;

      if Output'Length < 2 * Data'Length then
         Last   := 0;
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      if Data'Length > 0 then
         for I in 0 .. Data'Length - 1 loop
            B  := Data (Data'First + I);
            Hi := Natural (Interfaces.Shift_Right (B, 4)) + 1;
            Lo := Natural (B and 16#0F#) + 1;
            Output (Output'First + 2 * I)     := Hex_Digits (Hi);
            Output (Output'First + 2 * I + 1) := Hex_Digits (Lo);
         end loop;
      end if;

      Last   := 2 * Data'Length;
      Status := Status_OK;
   end To_Hex_Lower;

   procedure Base64_Encode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
   is
      Need    : Byte_Count;
      Out_Pos : Cursor_Index;
      In_Pos  : Cursor_Index;
      Rem_B   : Byte_Count;
      B0      : UInt32;
      B1      : UInt32;
      B2      : UInt32;
      V       : UInt32;
   begin
      if Input'Length > Max_Base64_Input_Length then
         Last   := 0;
         Status := Status_Input_Too_Large;
         return;
      end if;

      Need := Base64_Encoded_Length (Input'Length);
      if Output'Length < Need then
         Last   := 0;
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      if Input'Length = 0 then
         Last   := 0;
         Status := Status_OK;
         return;
      end if;

      Out_Pos := Output'First;
      In_Pos  := Input'First;
      Rem_B   := Input'Length;

      while Rem_B >= 3 loop
         pragma Loop_Variant (Decreases => Rem_B);
         pragma Loop_Invariant
           (In_Pos >= Input'First
            and then In_Pos <= Input'Last - 2
            and then Input'Last - In_Pos + 1 = Rem_B
            and then Out_Pos >= Output'First
            and then Out_Pos <= Output'Last
            and then Output'Last - Out_Pos + 1 >=
                     ((Rem_B + 2) / 3) * 4);
         B0 := UInt32 (Input (In_Pos));
         B1 := UInt32 (Input (In_Pos + 1));
         B2 := UInt32 (Input (In_Pos + 2));
         V  := Interfaces.Shift_Left (B0, 16)
               or Interfaces.Shift_Left (B1, 8)
               or B2;
         Output (Out_Pos)     :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 18)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 1) :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 12)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 2) :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 6)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 3) :=
           B64_Alphabet (Natural (V and 16#3F#) + 1);
         In_Pos  := In_Pos + 3;
         Out_Pos := Out_Pos + 4;
         Rem_B   := Rem_B - 3;
      end loop;

      if Rem_B = 1 then
         B0 := UInt32 (Input (In_Pos));
         V  := Interfaces.Shift_Left (B0, 16);
         Output (Out_Pos)     :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 18)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 1) :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 12)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 2) := Character'Pos ('=');
         Output (Out_Pos + 3) := Character'Pos ('=');
      elsif Rem_B = 2 then
         B0 := UInt32 (Input (In_Pos));
         B1 := UInt32 (Input (In_Pos + 1));
         V  := Interfaces.Shift_Left (B0, 16)
               or Interfaces.Shift_Left (B1, 8);
         Output (Out_Pos)     :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 18)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 1) :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 12)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 2) :=
           B64_Alphabet (Natural (Interfaces.Shift_Right (V, 6)
                                  and 16#3F#) + 1);
         Output (Out_Pos + 3) := Character'Pos ('=');
      end if;

      Last   := Need;
      Status := Status_OK;
   end Base64_Encode;

   procedure Base64_Decode
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
   is
      Quanta         : Byte_Count;
      Pad            : Natural := 0;
      Max_Out        : Byte_Count;
      Out_Pos        : Cursor_Index;
      In_Pos         : Cursor_Index;
      V0, V1, V2, V3 : Natural;
      P0, P1, P2, P3 : Boolean;
      K0, K1, K2, K3 : Boolean;
      Acc            : UInt32;
   begin
      if Input'Length = 0 then
         Last   := 0;
         Status := Status_OK;
         return;
      end if;

      if Input'Length mod 4 /= 0 then
         Last   := 0;
         Status := Status_Invalid_Base64;
         return;
      end if;

      Quanta := Input'Length / 4;

      if Input (Input'Last) = Character'Pos ('=') then
         Pad := 1;
         if Input (Input'Last - 1) = Character'Pos ('=') then
            Pad := 2;
         end if;
      end if;

      Max_Out := Quanta * 3 - Pad;
      if Output'Length < Max_Out then
         Last   := 0;
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Out_Pos := Output'First;
      In_Pos  := Input'First;

      for Q in 1 .. Quanta loop
         pragma Loop_Invariant
           (In_Pos = Input'First + (Q - 1) * 4
            and then In_Pos <= Input'Last - 3
            and then Out_Pos = Output'First + (Q - 1) * 3
            and then (if Q < Quanta then
                        Output'Last - Out_Pos + 1 >= 3
                      else
                        Output'Last - Out_Pos + 1 >= 3 - Pad));

         Decode_B64_Char (Input (In_Pos), V0, P0, K0);
         Decode_B64_Char (Input (In_Pos + 1), V1, P1, K1);
         Decode_B64_Char (Input (In_Pos + 2), V2, P2, K2);
         Decode_B64_Char (Input (In_Pos + 3), V3, P3, K3);

         if not K0 or else not K1 or else not K2 or else not K3 then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;

         if P0 or else P1 then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;

         if Q < Quanta and then (P2 or else P3) then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;

         if P2 and then not P3 then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;

         if Q = Quanta then
            pragma Assert (In_Pos + 2 = Input'Last - 1);
            pragma Assert (In_Pos + 3 = Input'Last);
            pragma Assert (P3 = (Input (Input'Last) = Character'Pos ('=')));
            pragma Assert
              (P2 = (Input (Input'Last - 1) = Character'Pos ('=')));
            pragma Assert ((if P2 then Pad = 2));
            pragma Assert ((if not P2 and then P3 then Pad = 1));
            pragma Assert ((if not P3 then Pad = 0));
         end if;

         if P2 then
            --  Two padding chars: bottom 4 bits of V1 must be 0.
            if (UInt32 (V1) and 16#0F#) /= 0 then
               Last   := 0;
               Status := Status_Invalid_Base64;
               return;
            end if;
            Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                   or Interfaces.Shift_Left (UInt32 (V1), 12);
            Output (Out_Pos) := Octet (Interfaces.Shift_Right (Acc, 16));
            Out_Pos := Out_Pos + 1;
         elsif P3 then
            --  One padding char: bottom 2 bits of V2 must be 0.
            if (UInt32 (V2) and 16#03#) /= 0 then
               Last   := 0;
               Status := Status_Invalid_Base64;
               return;
            end if;
            Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                   or Interfaces.Shift_Left (UInt32 (V1), 12)
                   or Interfaces.Shift_Left (UInt32 (V2), 6);
            Output (Out_Pos)     :=
              Octet (Interfaces.Shift_Right (Acc, 16));
            Output (Out_Pos + 1) :=
              Octet (Interfaces.Shift_Right (Acc, 8) and 16#FF#);
            Out_Pos := Out_Pos + 2;
         else
            Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                   or Interfaces.Shift_Left (UInt32 (V1), 12)
                   or Interfaces.Shift_Left (UInt32 (V2), 6)
                   or UInt32 (V3);
            Output (Out_Pos)     :=
              Octet (Interfaces.Shift_Right (Acc, 16));
            Output (Out_Pos + 1) :=
              Octet (Interfaces.Shift_Right (Acc, 8) and 16#FF#);
            Output (Out_Pos + 2) := Octet (Acc and 16#FF#);
            Out_Pos := Out_Pos + 3;
         end if;

         In_Pos := In_Pos + 4;
      end loop;

      Last   := Max_Out;
      Status := Status_OK;
   end Base64_Decode;

   procedure Base64URL_Encode_Unpadded
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
   is
      Need    : Byte_Count;
      Quanta  : Byte_Count;
      Rem_B   : Byte_Count;
      Out_Pos : Cursor_Index;
      In_Pos  : Cursor_Index;
      B0      : UInt32;
      B1      : UInt32;
      B2      : UInt32;
      V       : UInt32;
   begin
      if Input'Length > Max_Base64_Input_Length then
         Last   := 0;
         Status := Status_Input_Too_Large;
         return;
      end if;

      Need := Base64URL_Encoded_Length (Input'Length);
      if Output'Length < Need then
         Last   := 0;
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      if Input'Length = 0 then
         Last   := 0;
         Status := Status_OK;
         return;
      end if;

      Quanta  := Input'Length / 3;
      Rem_B   := Input'Length mod 3;
      Out_Pos := Output'First;
      In_Pos  := Input'First;

      for Q in 1 .. Quanta loop
         pragma Loop_Invariant (In_Pos = Input'First + (Q - 1) * 3);
         pragma Loop_Invariant (Out_Pos = Output'First + (Q - 1) * 4);
         pragma Loop_Invariant
           (for all K in 0 .. (Q - 1) * 4 - 1 =>
              Is_Base64URL_Byte (Output (Output'First + K)));

         B0 := UInt32 (Input (In_Pos));
         B1 := UInt32 (Input (In_Pos + 1));
         B2 := UInt32 (Input (In_Pos + 2));
         V  := Interfaces.Shift_Left (B0, 16)
               or Interfaces.Shift_Left (B1, 8)
               or B2;

         Output (Out_Pos)     :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 18) and 16#3F#));
         Output (Out_Pos + 1) :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 12) and 16#3F#));
         Output (Out_Pos + 2) :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 6) and 16#3F#));
         Output (Out_Pos + 3) :=
           Encode_B64URL_Sextet (Natural (V and 16#3F#));

         In_Pos  := In_Pos + 3;
         Out_Pos := Out_Pos + 4;
      end loop;

      if Rem_B = 1 then
         B0 := UInt32 (Input (In_Pos));
         V  := Interfaces.Shift_Left (B0, 16);
         Output (Out_Pos)     :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 18) and 16#3F#));
         Output (Out_Pos + 1) :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 12) and 16#3F#));
      elsif Rem_B = 2 then
         B0 := UInt32 (Input (In_Pos));
         B1 := UInt32 (Input (In_Pos + 1));
         V  := Interfaces.Shift_Left (B0, 16)
               or Interfaces.Shift_Left (B1, 8);
         Output (Out_Pos)     :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 18) and 16#3F#));
         Output (Out_Pos + 1) :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 12) and 16#3F#));
         Output (Out_Pos + 2) :=
           Encode_B64URL_Sextet
             (Natural (Interfaces.Shift_Right (V, 6) and 16#3F#));
      end if;

      Last   := Need;
      Status := Status_OK;
   end Base64URL_Encode_Unpadded;

   procedure Base64URL_Decode_Unpadded
     (Input  : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Crypto_Status)
   is
      Quanta         : Byte_Count;
      Rem_C          : Natural;
      Out_Len        : Byte_Count;
      Out_Pos        : Cursor_Index;
      In_Pos         : Cursor_Index;
      V0, V1, V2, V3 : Natural;
      K0, K1, K2, K3 : Boolean;
      Acc            : UInt32;
   begin
      if Input'Length = 0 then
         Last   := 0;
         Status := Status_OK;
         return;
      end if;

      Rem_C := Input'Length mod 4;
      if Rem_C = 1 then
         Last   := 0;
         Status := Status_Invalid_Base64;
         return;
      end if;

      Quanta  := Input'Length / 4;
      Out_Len := Quanta * 3 + (if Rem_C = 0 then 0
                               elsif Rem_C = 2 then 1
                               else 2);

      if Output'Length < Out_Len then
         Last   := 0;
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Out_Pos := Output'First;
      In_Pos  := Input'First;

      for Q in 1 .. Quanta loop
         pragma Loop_Invariant (In_Pos = Input'First + (Q - 1) * 4);
         pragma Loop_Invariant (Out_Pos = Output'First + (Q - 1) * 3);

         Decode_B64URL_Char (Input (In_Pos), V0, K0);
         Decode_B64URL_Char (Input (In_Pos + 1), V1, K1);
         Decode_B64URL_Char (Input (In_Pos + 2), V2, K2);
         Decode_B64URL_Char (Input (In_Pos + 3), V3, K3);

         if not K0 or else not K1 or else not K2 or else not K3 then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;

         Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                or Interfaces.Shift_Left (UInt32 (V1), 12)
                or Interfaces.Shift_Left (UInt32 (V2), 6)
                or UInt32 (V3);
         Output (Out_Pos)     :=
           Octet (Interfaces.Shift_Right (Acc, 16));
         Output (Out_Pos + 1) :=
           Octet (Interfaces.Shift_Right (Acc, 8) and 16#FF#);
         Output (Out_Pos + 2) := Octet (Acc and 16#FF#);

         In_Pos  := In_Pos + 4;
         Out_Pos := Out_Pos + 3;
      end loop;

      if Rem_C = 2 then
         Decode_B64URL_Char (Input (In_Pos), V0, K0);
         Decode_B64URL_Char (Input (In_Pos + 1), V1, K1);
         if not K0 or else not K1
           or else (UInt32 (V1) and 16#0F#) /= 0
         then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;
         Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                or Interfaces.Shift_Left (UInt32 (V1), 12);
         Output (Out_Pos) := Octet (Interfaces.Shift_Right (Acc, 16));
      elsif Rem_C = 3 then
         Decode_B64URL_Char (Input (In_Pos), V0, K0);
         Decode_B64URL_Char (Input (In_Pos + 1), V1, K1);
         Decode_B64URL_Char (Input (In_Pos + 2), V2, K2);
         if not K0 or else not K1 or else not K2
           or else (UInt32 (V2) and 16#03#) /= 0
         then
            Last   := 0;
            Status := Status_Invalid_Base64;
            return;
         end if;
         Acc := Interfaces.Shift_Left (UInt32 (V0), 18)
                or Interfaces.Shift_Left (UInt32 (V1), 12)
                or Interfaces.Shift_Left (UInt32 (V2), 6);
         Output (Out_Pos)     :=
           Octet (Interfaces.Shift_Right (Acc, 16));
         Output (Out_Pos + 1) :=
           Octet (Interfaces.Shift_Right (Acc, 8) and 16#FF#);
      end if;

      Last   := Out_Len;
      Status := Status_OK;
   end Base64URL_Decode_Unpadded;

end Crypto.Encoding;
