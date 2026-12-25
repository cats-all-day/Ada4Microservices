--  Implementation of Crypto.SHA256.

package body Crypto.SHA256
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

   procedure SHA256_Compress
     (State : in out SHA256_State_Words;
      Block : Hash_Block)
     with Post => True;

   procedure HMAC_Prepare_Key
     (Key  : Octet_Array;
      Ipad : out Hash_Block;
      Opad : out Hash_Block)
     with Post => True;

   procedure SHA256_Compress
     (State : in out SHA256_State_Words;
      Block : Hash_Block)
   is
      W   : array (0 .. 63) of UInt32 := [others => 0];
      A   : UInt32 := State (0);
      B   : UInt32 := State (1);
      C   : UInt32 := State (2);
      D   : UInt32 := State (3);
      E   : UInt32 := State (4);
      F   : UInt32 := State (5);
      G   : UInt32 := State (6);
      H   : UInt32 := State (7);
      S0  : UInt32;
      S1  : UInt32;
      Ch  : UInt32;
      Maj : UInt32;
      T1  : UInt32;
      T2  : UInt32;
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

   procedure HMAC_Prepare_Key
     (Key  : Octet_Array;
      Ipad : out Hash_Block;
      Opad : out Hash_Block)
   is
      K0 : Hash_Block := [others => 0];
   begin
      if Key'Length > 64 then
         declare
            H : constant SHA256_Digest := Digest (Key);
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

   function Digest (Data : Octet_Array) return SHA256_Digest is
      Ctx : SHA256_Context;
      Out_Digest : SHA256_Digest;
   begin
      SHA256_Init (Ctx);
      SHA256_Update (Ctx, Data);
      SHA256_Final (Ctx, Out_Digest);
      return Out_Digest;
   end Digest;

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

end Crypto.SHA256;
