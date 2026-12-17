--  Implementation of strict RFC 3629 UTF-8 decoding, encoding, and validation.

package body JSON_Parser.UTF8
  with SPARK_Mode => On
is

   function Is_Continuation (B : Octet) return Boolean is
     ((B and 16#C0#) = 16#80#);

   procedure Decode_Code_Point
     (Data    : Octet_Array;
      Pos     : Byte_Index;
      CP      : out Code_Point;
      Seq_Len : out UTF8_Byte_Len;
      Valid   : out Boolean)
   is
      B0, B1, B2, B3 : Octet;
      Val            : Interfaces.Unsigned_32;
      Rem_After_Pos  : constant Natural := Data'Last - Pos;
   begin
      CP      := 0;
      Seq_Len := 1;
      Valid   := False;

      B0 := Data (Pos);

      if B0 <= 16#7F# then
         CP      := Code_Point (B0);
         Seq_Len := 1;
         Valid   := True;
         return;
      end if;

      if B0 in 16#C2# .. 16#DF# then
         if Rem_After_Pos < 1 then
            return;
         end if;
         B1 := Data (Pos + 1);
         if not Is_Continuation (B1) then
            return;
         end if;
         Val :=
           Interfaces.Shift_Left (Interfaces.Unsigned_32 (B0 and 16#1F#), 6)
           or Interfaces.Unsigned_32 (B1 and 16#3F#);
         if Val in 16#80# .. 16#7FF# then
            CP      := Val;
            Seq_Len := 2;
            Valid   := True;
         end if;
         return;
      end if;

      if B0 in 16#E0# .. 16#EF# then
         if Rem_After_Pos < 2 then
            return;
         end if;
         B1 := Data (Pos + 1);
         B2 := Data (Pos + 2);
         if not Is_Continuation (B1) or else not Is_Continuation (B2) then
            return;
         end if;
         --  Reject E0 overlongs and ED UTF-16 surrogates per RFC 3629.
         if B0 = 16#E0# and then B1 < 16#A0# then
            return;
         end if;
         if B0 = 16#ED# and then B1 > 16#9F# then
            return;
         end if;
         Val := Interfaces.Shift_Left
                  (Interfaces.Unsigned_32 (B0 and 16#0F#), 12)
                or Interfaces.Shift_Left
                     (Interfaces.Unsigned_32 (B1 and 16#3F#), 6)
                or Interfaces.Unsigned_32 (B2 and 16#3F#);
         if Val in 16#800# .. 16#FFFF#
           and then not (Val in 16#D800# .. 16#DFFF#)
         then
            CP      := Val;
            Seq_Len := 3;
            Valid   := True;
         end if;
         return;
      end if;

      if B0 in 16#F0# .. 16#F4# then
         if Rem_After_Pos < 3 then
            return;
         end if;
         B1 := Data (Pos + 1);
         B2 := Data (Pos + 2);
         B3 := Data (Pos + 3);
         if not Is_Continuation (B1)
           or else not Is_Continuation (B2)
           or else not Is_Continuation (B3)
         then
            return;
         end if;
         --  Reject F0 overlongs and F4 > U+10FFFF per RFC 3629.
         if B0 = 16#F0# and then B1 < 16#90# then
            return;
         end if;
         if B0 = 16#F4# and then B1 > 16#8F# then
            return;
         end if;
         Val := Interfaces.Shift_Left
                  (Interfaces.Unsigned_32 (B0 and 16#07#), 18)
                or Interfaces.Shift_Left
                     (Interfaces.Unsigned_32 (B1 and 16#3F#), 12)
                or Interfaces.Shift_Left
                     (Interfaces.Unsigned_32 (B2 and 16#3F#), 6)
                or Interfaces.Unsigned_32 (B3 and 16#3F#);
         if Val in 16#10000# .. 16#10FFFF# then
            CP      := Val;
            Seq_Len := 4;
            Valid   := True;
         end if;
         return;
      end if;
   end Decode_Code_Point;

   procedure Encode_Code_Point
     (CP      : Code_Point;
      Output  : in out Octet_Array;
      Pos     : Byte_Index;
      Written : out UTF8_Byte_Len)
   is
      V : constant Interfaces.Unsigned_32 := CP;
   begin
      if V <= 16#7F# then
         Output (Pos) := Octet (V);
         Written := 1;
      elsif V <= 16#7FF# then
         Output (Pos) := Octet (16#C0# or Interfaces.Shift_Right (V, 6));
         Output (Pos + 1) := Octet (16#80# or (V and 16#3F#));
         Written := 2;
      elsif V <= 16#FFFF# then
         Output (Pos) := Octet (16#E0# or Interfaces.Shift_Right (V, 12));
         Output (Pos + 1) :=
           Octet (16#80# or (Interfaces.Shift_Right (V, 6) and 16#3F#));
         Output (Pos + 2) := Octet (16#80# or (V and 16#3F#));
         Written := 3;
      else
         Output (Pos) := Octet (16#F0# or Interfaces.Shift_Right (V, 18));
         Output (Pos + 1) :=
           Octet (16#80# or (Interfaces.Shift_Right (V, 12) and 16#3F#));
         Output (Pos + 2) :=
           Octet (16#80# or (Interfaces.Shift_Right (V, 6) and 16#3F#));
         Output (Pos + 3) := Octet (16#80# or (V and 16#3F#));
         Written := 4;
      end if;
   end Encode_Code_Point;

   function Is_Valid_UTF8 (Data : Octet_Array) return Boolean is
      Pos     : Cursor_Index;
      CP      : Code_Point;
      Seq_Len : UTF8_Byte_Len;
      Valid   : Boolean;
   begin
      if Data'Length = 0 then
         return True;
      end if;

      Pos := Data'First;
      while Pos <= Data'Last loop
         pragma Loop_Invariant (Pos in Data'Range);
         pragma Loop_Variant (Increases => Pos);

         Decode_Code_Point (Data, Pos, CP, Seq_Len, Valid);
         if not Valid or else not Is_Scalar_Value (CP) then
            return False;
         end if;

         exit when Seq_Len - 1 = Data'Last - Pos;
         Pos := Pos + Seq_Len;
      end loop;

      return True;
   end Is_Valid_UTF8;

end JSON_Parser.UTF8;
