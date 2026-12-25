--  Implementation of Crypto.MD5.

package body Crypto.MD5
  with SPARK_Mode => On
is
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

   procedure MD5_Compress
     (State : in out MD5_State_Words;
      Block : Hash_Block)
     with Post => True;

   procedure MD5_Compress
     (State : in out MD5_State_Words;
      Block : Hash_Block)
   is
      M    : array (0 .. 15) of UInt32 := [others => 0];
      A    : UInt32 := State (0);
      B    : UInt32 := State (1);
      C    : UInt32 := State (2);
      D    : UInt32 := State (3);
      F    : UInt32;
      G    : Natural;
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

   function Digest (Data : Octet_Array) return MD5_Digest is
      Ctx        : MD5_Context;
      Out_Digest : MD5_Digest;
   begin
      MD5_Init (Ctx);
      MD5_Update (Ctx, Data);
      MD5_Final (Ctx, Out_Digest);
      return Out_Digest;
   end Digest;

end Crypto.MD5;
