--  Implementation of pure Ada/SPARK cryptographic primitives.

package body PG_Wire.Crypto
  with SPARK_Mode => On
is
   type SHA256_K_Array is array (0 .. 63) of UInt32;
   SHA256_K : constant SHA256_K_Array :=
     [16#428A_2F98#, 16#7137_4491#, 16#B5C0_FBCF#, 16#E9B5_DBA5#,
      16#3956_C25B#, 16#59F1_11F1#, 16#923F_82A4#, 16#AB1C_5ED5#,
      16#D807_AA98#, 16#1283_5B01#, 16#2431_85BE#, 16#550C_7DC3#,
      16#72BE_5D74#, 16#80DE_B1FE#, 16#9BDC_06A7#, 16#C19B_F174#,
      16#E49B_69C1#, 16#EFBE_4786#, 16#0FC1_9DC6#, 16#240C_A1CC#,
      16#2DE9_2C6F#, 16#4A74_84AA#, 16#5CB0_A9DC#, 16#76F9_88DA#,
      16#983E_5152#, 16#A831_C66D#, 16#B003_27C8#, 16#BF59_7FC7#,
      16#C6E0_0BF3#, 16#D5A7_9147#, 16#06CA_6351#, 16#1429_2967#,
      16#27B7_0A85#, 16#2E1B_2138#, 16#4D2C_6DFC#, 16#5338_0D13#,
      16#650A_7354#, 16#766A_0ABB#, 16#81C2_C92E#, 16#9272_2C85#,
      16#A2BF_E8A1#, 16#A81A_664B#, 16#C24B_8B70#, 16#C76C_51A3#,
      16#D192_E819#, 16#D699_0624#, 16#F40E_3585#, 16#106A_A070#,
      16#19A4_C116#, 16#1E37_6C08#, 16#2748_774C#, 16#34B0_BCB5#,
      16#391C_0CB3#, 16#4ED8_AA4A#, 16#5B9C_CA4F#, 16#682E_6FF3#,
      16#748F_82EE#, 16#78A5_636F#, 16#84C8_7814#, 16#8CC7_0208#,
      16#90BE_FFFA#, 16#A450_6CEB#, 16#BEF9_A3F7#, 16#C671_78F2#];

   type MD5_K_Array is array (0 .. 63) of UInt32;
   MD5_K : constant MD5_K_Array :=
     [16#D76A_A478#, 16#E8C7_B756#, 16#2420_70DB#, 16#C1BD_CEEE#,
      16#F57C_0FAF#, 16#4787_C62A#, 16#A830_4613#, 16#FD46_9501#,
      16#6980_98D8#, 16#8B44_F7AF#, 16#FFFF_5BB1#, 16#895C_D7BE#,
      16#6B90_1122#, 16#FD98_7193#, 16#A679_438E#, 16#49B4_0821#,
      16#F61E_2562#, 16#C040_B340#, 16#265E_5A51#, 16#E9B6_C7AA#,
      16#D62F_105D#, 16#0244_1453#, 16#D8A1_E681#, 16#E7D3_FBC8#,
      16#21E1_CDE6#, 16#C337_07D6#, 16#F4D5_0D87#, 16#455A_14ED#,
      16#A9E3_E905#, 16#FCEF_A3F8#, 16#676F_02D9#, 16#8D2A_4C8A#,
      16#FFFA_3942#, 16#8771_F681#, 16#6D9D_6122#, 16#FDE5_380C#,
      16#A4BE_EA44#, 16#4BDE_CFA9#, 16#F6BB_4B60#, 16#BEBF_BC70#,
      16#289B_7EC6#, 16#EAA1_27FA#, 16#D4EF_3085#, 16#0488_1D05#,
      16#D9D4_D039#, 16#E6DB_99E5#, 16#1FA2_7CF8#, 16#C4AC_5665#,
      16#F429_2244#, 16#432A_FF97#, 16#AB94_23A7#, 16#FC93_A039#,
      16#655B_59C3#, 16#8F0C_CC92#, 16#FFEF_F47D#, 16#8584_5DD1#,
      16#6FA8_7E4F#, 16#FE2C_E6E0#, 16#A301_4314#, 16#4E08_11A1#,
      16#F753_7E82#, 16#BD3A_F235#, 16#2AD7_D2BB#, 16#EB86_D391#];

   type MD5_Shift_Array is array (0 .. 63) of Natural;
   MD5_S : constant MD5_Shift_Array :=
     [7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,
      5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,
      4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,
      6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21];

   B64_Alphabet : constant Octet_Array (1 .. 64) :=
     [16#41#, 16#42#, 16#43#, 16#44#, 16#45#, 16#46#, 16#47#, 16#48#,
      16#49#, 16#4A#, 16#4B#, 16#4C#, 16#4D#, 16#4E#, 16#4F#, 16#50#,
      16#51#, 16#52#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#,
      16#59#, 16#5A#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#,
      16#67#, 16#68#, 16#69#, 16#6A#, 16#6B#, 16#6C#, 16#6D#, 16#6E#,
      16#6F#, 16#70#, 16#71#, 16#72#, 16#73#, 16#74#, 16#75#, 16#76#,
      16#77#, 16#78#, 16#79#, 16#7A#, 16#30#, 16#31#, 16#32#, 16#33#,
      16#34#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#2B#, 16#2F#];

   Hex_Digits : constant Octet_Array (1 .. 16) :=
     [16#30#, 16#31#, 16#32#, 16#33#, 16#34#, 16#35#, 16#36#, 16#37#,
      16#38#, 16#39#, 16#61#, 16#62#, 16#63#, 16#64#, 16#65#, 16#66#];

   procedure SHA256_Compress
     (State : in out SHA256_State_Words;
      Block : Hash_Block)
     with Post => True;

   procedure MD5_Compress
     (State : in out MD5_State_Words;
      Block : Hash_Block)
     with Post => True;

   procedure HMAC_Prepare_Key
     (Key  : Octet_Array;
      Ipad : out Hash_Block;
      Opad : out Hash_Block)
     with Post => True;

   procedure Decode_B64_Char
     (Ch     : Octet;
      Val    : out Natural;
      Is_Pad : out Boolean;
      Valid  : out Boolean)
     with Post =>
       Is_Pad = (Ch = Character'Pos ('='))
       and then (if Valid and then not Is_Pad then Val <= 63 else Val = 0);

   procedure SHA256_Compress
     (State : in out SHA256_State_Words;
      Block : Hash_Block)
   is
      W    : array (0 .. 63) of UInt32 := [others => 0];
      A    : UInt32 := State (0);
      B    : UInt32 := State (1);
      C    : UInt32 := State (2);
      D    : UInt32 := State (3);
      E    : UInt32 := State (4);
      F    : UInt32 := State (5);
      G    : UInt32 := State (6);
      H    : UInt32 := State (7);
      S0   : UInt32;
      S1   : UInt32;
      Ch   : UInt32;
      Maj  : UInt32;
      T1   : UInt32;
      T2   : UInt32;
   begin
      for I in 0 .. 15 loop
         W (I) :=
           Interfaces.Shift_Left (UInt32 (Block (4 * I)), 24)
           or Interfaces.Shift_Left (UInt32 (Block (4 * I + 1)), 16)
           or Interfaces.Shift_Left (UInt32 (Block (4 * I + 2)), 8)
           or UInt32 (Block (4 * I + 3));
      end loop;

      for I in 16 .. 63 loop
         S0 := Interfaces.Rotate_Right (W (I - 15), 7)
               xor Interfaces.Rotate_Right (W (I - 15), 18)
               xor Interfaces.Shift_Right (W (I - 15), 3);
         S1 := Interfaces.Rotate_Right (W (I - 2), 17)
               xor Interfaces.Rotate_Right (W (I - 2), 19)
               xor Interfaces.Shift_Right (W (I - 2), 10);
         W (I) := W (I - 16) + S0 + W (I - 7) + S1;
      end loop;

      for I in 0 .. 63 loop
         S1  := Interfaces.Rotate_Right (E, 6)
                xor Interfaces.Rotate_Right (E, 11)
                xor Interfaces.Rotate_Right (E, 25);
         Ch  := (E and F) xor ((not E) and G);
         T1  := H + S1 + Ch + SHA256_K (I) + W (I);
         S0  := Interfaces.Rotate_Right (A, 2)
                xor Interfaces.Rotate_Right (A, 13)
                xor Interfaces.Rotate_Right (A, 22);
         Maj := (A and B) xor (A and C) xor (B and C);
         T2  := S0 + Maj;

         H := G;
         G := F;
         F := E;
         E := D + T1;
         D := C;
         C := B;
         B := A;
         A := T1 + T2;
      end loop;

      State (0) := State (0) + A;
      State (1) := State (1) + B;
      State (2) := State (2) + C;
      State (3) := State (3) + D;
      State (4) := State (4) + E;
      State (5) := State (5) + F;
      State (6) := State (6) + G;
      State (7) := State (7) + H;
   end SHA256_Compress;

   procedure MD5_Compress
     (State : in out MD5_State_Words;
      Block : Hash_Block)
   is
      M : array (0 .. 15) of UInt32 := [others => 0];
      A : UInt32 := State (0);
      B : UInt32 := State (1);
      C : UInt32 := State (2);
      D : UInt32 := State (3);
      F : UInt32;
      G : Natural;
      Temp : UInt32;
   begin
      for I in 0 .. 15 loop
         M (I) :=
           UInt32 (Block (4 * I))
           or Interfaces.Shift_Left (UInt32 (Block (4 * I + 1)), 8)
           or Interfaces.Shift_Left (UInt32 (Block (4 * I + 2)), 16)
           or Interfaces.Shift_Left (UInt32 (Block (4 * I + 3)), 24);
      end loop;

      for I in 0 .. 63 loop
         if I <= 15 then
            F := (B and C) or ((not B) and D);
            G := I;
         elsif I <= 31 then
            F := (D and B) or ((not D) and C);
            G := (5 * I + 1) mod 16;
         elsif I <= 47 then
            F := B xor C xor D;
            G := (3 * I + 5) mod 16;
         else
            F := C xor (B or (not D));
            G := (7 * I) mod 16;
         end if;

         Temp := A + F + MD5_K (I) + M (G);
         A    := D;
         D    := C;
         C    := B;
         B    := B + Interfaces.Rotate_Left (Temp, MD5_S (I));
      end loop;

      State (0) := State (0) + A;
      State (1) := State (1) + B;
      State (2) := State (2) + C;
      State (3) := State (3) + D;
   end MD5_Compress;

   procedure HMAC_Prepare_Key
     (Key  : Octet_Array;
      Ipad : out Hash_Block;
      Opad : out Hash_Block)
   is
      K0 : Hash_Block := [others => 0];
   begin
      if Key'Length > 64 then
         declare
            H : constant SHA256_Digest := SHA256 (Key);
         begin
            for I in 0 .. 31 loop
               K0 (I) := H (1 + I);
            end loop;
         end;
      elsif Key'Length > 0 then
         for I in 0 .. Key'Length - 1 loop
            K0 (I) := Key (Key'First + I);
         end loop;
      end if;

      for I in 0 .. 63 loop
         Ipad (I) := K0 (I) xor 16#36#;
         Opad (I) := K0 (I) xor 16#5C#;
      end loop;
   end HMAC_Prepare_Key;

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

   procedure SHA256_Init (Ctx : out SHA256_Context) is
   begin
      Ctx :=
        (State       =>
           [16#6A09_E667#, 16#BB67_AE85#, 16#3C6E_F372#, 16#A54F_F53A#,
            16#510E_527F#, 16#9B05_688C#, 16#1F83_D9AB#, 16#5BE0_CD19#],
         Buffer      => [others => 0],
         Buffered    => 0,
         Total_Bytes => 0);
   end SHA256_Init;

   procedure SHA256_Update
     (Ctx  : in out SHA256_Context;
      Data : Octet_Array)
   is
   begin
      if Data'Length = 0 then
         return;
      end if;

      Ctx.Total_Bytes := Ctx.Total_Bytes + UInt64 (Data'Length);

      for I in Data'Range loop
         pragma Loop_Invariant (Ctx.Buffered < 64);
         Ctx.Buffer (Ctx.Buffered) := Data (I);
         if Ctx.Buffered = 63 then
            SHA256_Compress (Ctx.State, Ctx.Buffer);
            Ctx.Buffered := 0;
         else
            Ctx.Buffered := Ctx.Buffered + 1;
         end if;
      end loop;
   end SHA256_Update;

   procedure SHA256_Final
     (Ctx    : SHA256_Context;
      Digest : out SHA256_Digest)
   is
      Bit_Len : constant UInt64 := Ctx.Total_Bytes * 8;
      State   : SHA256_State_Words := Ctx.State;
      Buffer  : Hash_Block := Ctx.Buffer;
      Pos     : Hash_Block_Count := Ctx.Buffered;
   begin
      Digest := [others => 0];
      Buffer (Pos) := 16#80#;
      Pos := Pos + 1;

      if Pos > 56 then
         for I in Pos .. 63 loop
            Buffer (I) := 0;
         end loop;
         SHA256_Compress (State, Buffer);
         Pos := 0;
      end if;

      for I in Pos .. 55 loop
         Buffer (I) := 0;
      end loop;

      for I in 0 .. 7 loop
         Buffer (56 + I) :=
           Octet (Interfaces.Shift_Right (Bit_Len, (7 - I) * 8)
                  and 16#FF#);
      end loop;

      SHA256_Compress (State, Buffer);

      for I in 0 .. 7 loop
         Digest (4 * I + 1) :=
           Octet (Interfaces.Shift_Right (State (I), 24));
         Digest (4 * I + 2) :=
           Octet (Interfaces.Shift_Right (State (I), 16) and 16#FF#);
         Digest (4 * I + 3) :=
           Octet (Interfaces.Shift_Right (State (I), 8) and 16#FF#);
         Digest (4 * I + 4) := Octet (State (I) and 16#FF#);
      end loop;
   end SHA256_Final;

   function SHA256 (Data : Octet_Array) return SHA256_Digest is
      Ctx    : SHA256_Context;
      Digest : SHA256_Digest;
   begin
      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Data);
      SHA256_Final (Ctx, Digest);
      return Digest;
   end SHA256;

   function HMAC_SHA256
     (Key  : Octet_Array;
      Data : Octet_Array) return SHA256_Digest
   is
      Ipad         : Hash_Block;
      Opad         : Hash_Block;
      Ctx          : SHA256_Context;
      Inner_Digest : SHA256_Digest;
      Outer_Digest : SHA256_Digest;
      Ipad_Arr     : Octet_Array (1 .. 64) := [others => 0];
      Opad_Arr     : Octet_Array (1 .. 64) := [others => 0];
   begin
      HMAC_Prepare_Key (Key, Ipad, Opad);
      for I in 0 .. 63 loop
         Ipad_Arr (1 + I) := Ipad (I);
         Opad_Arr (1 + I) := Opad (I);
      end loop;

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Ipad_Arr);
      SHA256_Update (Ctx, Data);
      SHA256_Final (Ctx, Inner_Digest);

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Opad_Arr);
      SHA256_Update (Ctx, Inner_Digest);
      SHA256_Final (Ctx, Outer_Digest);
      return Outer_Digest;
   end HMAC_SHA256;

   function HMAC_SHA256_2
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array) return SHA256_Digest
   is
      Ipad         : Hash_Block;
      Opad         : Hash_Block;
      Ctx          : SHA256_Context;
      Inner_Digest : SHA256_Digest;
      Outer_Digest : SHA256_Digest;
      Ipad_Arr     : Octet_Array (1 .. 64) := [others => 0];
      Opad_Arr     : Octet_Array (1 .. 64) := [others => 0];
   begin
      HMAC_Prepare_Key (Key, Ipad, Opad);
      for I in 0 .. 63 loop
         Ipad_Arr (1 + I) := Ipad (I);
         Opad_Arr (1 + I) := Opad (I);
      end loop;

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Ipad_Arr);
      SHA256_Update (Ctx, Part1);
      SHA256_Update (Ctx, Part2);
      SHA256_Final (Ctx, Inner_Digest);

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Opad_Arr);
      SHA256_Update (Ctx, Inner_Digest);
      SHA256_Final (Ctx, Outer_Digest);
      return Outer_Digest;
   end HMAC_SHA256_2;

   function HMAC_SHA256_5
     (Key   : Octet_Array;
      Part1 : Octet_Array;
      Part2 : Octet_Array;
      Part3 : Octet_Array;
      Part4 : Octet_Array;
      Part5 : Octet_Array) return SHA256_Digest
   is
      Ipad         : Hash_Block;
      Opad         : Hash_Block;
      Ctx          : SHA256_Context;
      Inner_Digest : SHA256_Digest;
      Outer_Digest : SHA256_Digest;
      Ipad_Arr     : Octet_Array (1 .. 64) := [others => 0];
      Opad_Arr     : Octet_Array (1 .. 64) := [others => 0];
   begin
      HMAC_Prepare_Key (Key, Ipad, Opad);
      for I in 0 .. 63 loop
         Ipad_Arr (1 + I) := Ipad (I);
         Opad_Arr (1 + I) := Opad (I);
      end loop;

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Ipad_Arr);
      SHA256_Update (Ctx, Part1);
      SHA256_Update (Ctx, Part2);
      SHA256_Update (Ctx, Part3);
      SHA256_Update (Ctx, Part4);
      SHA256_Update (Ctx, Part5);
      SHA256_Final (Ctx, Inner_Digest);

      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Opad_Arr);
      SHA256_Update (Ctx, Inner_Digest);
      SHA256_Final (Ctx, Outer_Digest);
      return Outer_Digest;
   end HMAC_SHA256_5;

   function PBKDF2_HMAC_SHA256
     (Password   : Octet_Array;
      Salt       : Octet_Array;
      Iterations : PBKDF2_Iterations) return SHA256_Digest
   is
      Block_Index_1 : constant Octet_Array (1 .. 4) := [0, 0, 0, 1];
      U             : SHA256_Digest :=
        HMAC_SHA256_2 (Password, Salt, Block_Index_1);
      Acc           : SHA256_Digest := U;
   begin
      for Iter in 2 .. Iterations loop
         U := HMAC_SHA256 (Password, U);
         for J in Acc'Range loop
            Acc (J) := Acc (J) xor U (J);
         end loop;
      end loop;
      return Acc;
   end PBKDF2_HMAC_SHA256;

   procedure MD5_Init (Ctx : out MD5_Context) is
   begin
      Ctx :=
        (State       =>
           [16#6745_2301#, 16#EFCD_AB89#, 16#98BA_DCFE#, 16#1032_5476#],
         Buffer      => [others => 0],
         Buffered    => 0,
         Total_Bytes => 0);
   end MD5_Init;

   procedure MD5_Update
     (Ctx  : in out MD5_Context;
      Data : Octet_Array)
   is
   begin
      if Data'Length = 0 then
         return;
      end if;

      Ctx.Total_Bytes := Ctx.Total_Bytes + UInt64 (Data'Length);

      for I in Data'Range loop
         pragma Loop_Invariant (Ctx.Buffered < 64);
         Ctx.Buffer (Ctx.Buffered) := Data (I);
         if Ctx.Buffered = 63 then
            MD5_Compress (Ctx.State, Ctx.Buffer);
            Ctx.Buffered := 0;
         else
            Ctx.Buffered := Ctx.Buffered + 1;
         end if;
      end loop;
   end MD5_Update;

   procedure MD5_Final
     (Ctx    : MD5_Context;
      Digest : out MD5_Digest)
   is
      Bit_Len : constant UInt64 := Ctx.Total_Bytes * 8;
      State   : MD5_State_Words := Ctx.State;
      Buffer  : Hash_Block := Ctx.Buffer;
      Pos     : Hash_Block_Count := Ctx.Buffered;
   begin
      Digest := [others => 0];
      Buffer (Pos) := 16#80#;
      Pos := Pos + 1;

      if Pos > 56 then
         for I in Pos .. 63 loop
            Buffer (I) := 0;
         end loop;
         MD5_Compress (State, Buffer);
         Pos := 0;
      end if;

      for I in Pos .. 55 loop
         Buffer (I) := 0;
      end loop;

      for I in 0 .. 7 loop
         Buffer (56 + I) :=
           Octet (Interfaces.Shift_Right (Bit_Len, I * 8) and 16#FF#);
      end loop;

      MD5_Compress (State, Buffer);

      for I in 0 .. 3 loop
         Digest (4 * I + 1) := Octet (State (I) and 16#FF#);
         Digest (4 * I + 2) :=
           Octet (Interfaces.Shift_Right (State (I), 8) and 16#FF#);
         Digest (4 * I + 3) :=
           Octet (Interfaces.Shift_Right (State (I), 16) and 16#FF#);
         Digest (4 * I + 4) :=
           Octet (Interfaces.Shift_Right (State (I), 24));
      end loop;
   end MD5_Final;

   function MD5 (Data : Octet_Array) return MD5_Digest is
      Ctx    : MD5_Context;
      Digest : MD5_Digest;
   begin
      MD5_Init (Ctx);
      MD5_Update (Ctx, Data);
      MD5_Final (Ctx, Digest);
      return Digest;
   end MD5;

   procedure To_Hex_Lower
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      B  : Octet;
      Hi : Positive;
      Lo : Positive;
   begin
      if Data'Length > Max_Buffer_Length / 2 then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 2 * Data'Length then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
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
      Status : out Wire_Status)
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
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      Need := Base64_Encoded_Length (Input'Length);
      if Output'Length < Need then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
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
      Status : out Wire_Status)
   is
      Quanta   : Byte_Count;
      Pad      : Natural := 0;
      Max_Out  : Byte_Count;
      Out_Pos  : Cursor_Index;
      In_Pos   : Cursor_Index;
      V0, V1, V2, V3 : Natural;
      P0, P1, P2, P3 : Boolean;
      K0, K1, K2, K3 : Boolean;
      Acc      : UInt32;
   begin
      if Input'Length = 0 then
         Last   := 0;
         Status := Status_OK;
         return;
      end if;

      if Input'Length mod 4 /= 0 then
         Last   := 0;
         Status := Make_Error (Invalid_Base64);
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
         Status := Make_Error (Buffer_Too_Small);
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
            Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
            return;
         end if;

         if P0 or else P1 then
            Last   := 0;
            Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
            return;
         end if;

         if Q < Quanta and then (P2 or else P3) then
            Last   := 0;
            Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
            return;
         end if;

         if P2 and then not P3 then
            Last   := 0;
            Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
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
               Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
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
               Status := Make_Error (Invalid_Base64, In_Pos - Input'First);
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

   function Constant_Time_Equal
     (A : Octet_Array;
      B : Octet_Array) return Boolean
   is
      Diff : Octet := 0;
   begin
      if A'Length /= B'Length then
         return False;
      end if;

      if A'Length = 0 then
         return True;
      end if;

      for I in 0 .. A'Length - 1 loop
         pragma Loop_Invariant
           ((Diff = 0) =
              (for all K in 0 .. I - 1 =>
                 A (A'First + K) = B (B'First + K)));
         Diff := Diff or (A (A'First + I) xor B (B'First + I));
      end loop;

      return Diff = 0;
   end Constant_Time_Equal;

end PG_Wire.Crypto;
