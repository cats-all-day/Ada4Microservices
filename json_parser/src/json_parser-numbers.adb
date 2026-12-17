--  Implementation of RFC 8259 Section 6 JSON number scanning and conversion.

package body JSON_Parser.Numbers
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Interfaces.IEEE_Float_64;

   function Is_Digit (B : Octet) return Boolean is
     (B in 16#30# .. 16#39#);

   procedure Scan_Number
     (Data      : Octet_Array;
      Start_Pos : Byte_Index;
      Info      : out Number_Token_Info;
      Next_Pos  : out Cursor_Index;
      Status    : out Parse_Status)
   is
      Pos   : Cursor_Index := Start_Pos;
      Flags : Number_Flags :=
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False);
      B     : Octet;
   begin
      Info :=
        (Span  => (First => 1, Length => 0),
         Flags =>
           (Has_Minus => False, Has_Fraction => False, Has_Exponent => False));
      Next_Pos := Start_Pos;

      if Data (Pos) = 16#2D# then
         Flags.Has_Minus := True;
         if Pos = Data'Last then
            Status :=
              Make_Error (Error_Invalid_Number, Start_Pos - Data'First);
            return;
         end if;
         Pos := Pos + 1;
      end if;

      B := Data (Pos);
      if B = 16#30# then
         Pos := Pos + 1;
         if Pos <= Data'Last and then Is_Digit (Data (Pos)) then
            Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
            return;
         end if;
      elsif B in 16#31# .. 16#39# then
         Pos := Pos + 1;
         while Pos <= Data'Last and then Is_Digit (Data (Pos)) loop
            pragma Loop_Invariant (Pos in Start_Pos + 1 .. Data'Last);
            pragma Loop_Variant (Increases => Pos);
            Pos := Pos + 1;
         end loop;
      else
         Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
         return;
      end if;

      if Pos <= Data'Last and then Data (Pos) = 16#2E# then
         Flags.Has_Fraction := True;
         if Pos = Data'Last then
            Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
            return;
         end if;
         Pos := Pos + 1;
         if not Is_Digit (Data (Pos)) then
            Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
            return;
         end if;
         Pos := Pos + 1;
         while Pos <= Data'Last and then Is_Digit (Data (Pos)) loop
            pragma Loop_Invariant (Pos in Start_Pos + 1 .. Data'Last);
            pragma Loop_Variant (Increases => Pos);
            Pos := Pos + 1;
         end loop;
      end if;

      if Pos <= Data'Last
        and then (Data (Pos) = 16#65# or else Data (Pos) = 16#45#)
      then
         Flags.Has_Exponent := True;
         if Pos = Data'Last then
            Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
            return;
         end if;
         Pos := Pos + 1;
         if Data (Pos) = 16#2B# or else Data (Pos) = 16#2D# then
            if Pos = Data'Last then
               Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
               return;
            end if;
            Pos := Pos + 1;
         end if;
         if not Is_Digit (Data (Pos)) then
            Status := Make_Error (Error_Invalid_Number, Pos - Data'First);
            return;
         end if;
         Pos := Pos + 1;
         while Pos <= Data'Last and then Is_Digit (Data (Pos)) loop
            pragma Loop_Invariant (Pos in Start_Pos + 1 .. Data'Last);
            pragma Loop_Variant (Increases => Pos);
            Pos := Pos + 1;
         end loop;
      end if;

      Info :=
        (Span  => (First => Start_Pos, Length => Pos - Start_Pos),
         Flags => Flags);
      Next_Pos := Pos;
      Status   := Status_OK;
   end Scan_Number;

   procedure Accumulate_UInt64_Digits
     (Data       : Octet_Array;
      First_Dig  : Byte_Index;
      Last_Dig   : Byte_Index;
      Limit      : Interfaces.Unsigned_64;
      Acc        : out Interfaces.Unsigned_64;
      In_Range   : out Boolean)
     with Pre  => First_Dig in Data'Range
                  and then Last_Dig in Data'Range
                  and then First_Dig <= Last_Dig,
          Post => (if In_Range then Acc <= Limit);

   procedure Accumulate_UInt64_Digits
     (Data       : Octet_Array;
      First_Dig  : Byte_Index;
      Last_Dig   : Byte_Index;
      Limit      : Interfaces.Unsigned_64;
      Acc        : out Interfaces.Unsigned_64;
      In_Range   : out Boolean)
   is
      Max_Div10 : constant Interfaces.Unsigned_64 := Limit / 10;
      Max_Mod10 : constant Interfaces.Unsigned_64 := Limit mod 10;
      D         : Interfaces.Unsigned_64;
      B         : Octet;
   begin
      Acc      := 0;
      In_Range := True;

      for P in First_Dig .. Last_Dig loop
         pragma Loop_Invariant (Acc <= Limit);
         B := Data (P);
         if not Is_Digit (B) then
            Acc      := 0;
            In_Range := False;
            return;
         end if;
         D := Interfaces.Unsigned_64 (B - 16#30#);
         if Acc > Max_Div10
           or else (Acc = Max_Div10 and then D > Max_Mod10)
         then
            Acc      := 0;
            In_Range := False;
            return;
         end if;
         Acc := Acc * 10 + D;
      end loop;
   end Accumulate_UInt64_Digits;

   procedure Parse_Int64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.Integer_64;
      Status : out Parse_Status)
   is
      Span_Last : Byte_Index;
      Info      : Number_Token_Info;
      Next_Pos  : Cursor_Index;
      Scan_Stat : Parse_Status;
      Dig_Start : Byte_Index;
      Limit     : Interfaces.Unsigned_64;
      Acc       : Interfaces.Unsigned_64;
      In_Range  : Boolean;
   begin
      Value := 0;

      if Span.Length = 0 then
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Span_Last := Span.First + (Span.Length - 1);
      Scan_Number
        (Data (Data'First .. Span_Last),
         Span.First, Info, Next_Pos, Scan_Stat);
      if not Is_OK (Scan_Stat) then
         Status := Scan_Stat;
         return;
      end if;

      if Next_Pos /= Span_Last + 1 then
         Status := Make_Error (Error_Invalid_Number, Next_Pos - Data'First);
         return;
      end if;

      if not Is_Pure_Integer (Info.Flags) then
         Status := Make_Error (Error_Type_Mismatch, Span.First - Data'First);
         return;
      end if;

      if Info.Flags.Has_Minus then
         if Span.Length < 2 then
            Status :=
              Make_Error (Error_Invalid_Number, Span.First - Data'First);
            return;
         end if;
         Dig_Start := Span.First + 1;
         Limit     := 2**63;
      else
         Dig_Start := Span.First;
         Limit     := 2**63 - 1;
      end if;

      Accumulate_UInt64_Digits
        (Data, Dig_Start, Span_Last, Limit, Acc, In_Range);
      if not In_Range then
         Status :=
           Make_Error (Error_Number_Out_Of_Range, Span.First - Data'First);
         return;
      end if;

      if Info.Flags.Has_Minus then
         if Acc = 0 then
            Value := 0;
         elsif Acc = 2**63 then
            Value := Interfaces.Integer_64'First;
         else
            Value := -Interfaces.Integer_64 (Acc);
         end if;
      else
         Value := Interfaces.Integer_64 (Acc);
      end if;

      Status := Status_OK;
   end Parse_Int64;

   procedure Parse_UInt64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.Unsigned_64;
      Status : out Parse_Status)
   is
      Span_Last : Byte_Index;
      Info      : Number_Token_Info;
      Next_Pos  : Cursor_Index;
      Scan_Stat : Parse_Status;
      Acc       : Interfaces.Unsigned_64;
      In_Range  : Boolean;
   begin
      Value := 0;

      if Span.Length = 0 then
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Span_Last := Span.First + (Span.Length - 1);
      Scan_Number
        (Data (Data'First .. Span_Last),
         Span.First, Info, Next_Pos, Scan_Stat);
      if not Is_OK (Scan_Stat) then
         Status := Scan_Stat;
         return;
      end if;

      if Next_Pos /= Span_Last + 1 then
         Status := Make_Error (Error_Invalid_Number, Next_Pos - Data'First);
         return;
      end if;

      if not Is_Pure_Integer (Info.Flags) then
         Status := Make_Error (Error_Type_Mismatch, Span.First - Data'First);
         return;
      end if;

      if Info.Flags.Has_Minus then
         Status :=
           Make_Error (Error_Number_Out_Of_Range, Span.First - Data'First);
         return;
      end if;

      Accumulate_UInt64_Digits
        (Data, Span.First, Span_Last, Interfaces.Unsigned_64'Last,
         Acc, In_Range);
      if not In_Range then
         Status :=
           Make_Error (Error_Number_Out_Of_Range, Span.First - Data'First);
         return;
      end if;

      Value  := Acc;
      Status := Status_OK;
   end Parse_UInt64;

   --  Subtype-bounded decimal scaling tables for verified IEEE 754 binary64.
   subtype Small_Power_Float is
     Interfaces.IEEE_Float_64 range 1.0 .. 1.0E17;
   subtype Unit_Power_Float is
     Interfaces.IEEE_Float_64 range 1.0 .. 1.0E15;
   subtype Tiny_Power_Float is
     Interfaces.IEEE_Float_64 range 1.0 .. 1.0E3;
   subtype Pos_Step16_Power_Float is
     Interfaces.IEEE_Float_64 range 1.0 .. 1.0E288;
   subtype Step16_Power_Float is
     Interfaces.IEEE_Float_64 range 1.0 .. 1.0E304;

   Pow10_U64 : constant array (0 .. 18) of Interfaces.Unsigned_64 :=
     [1,
      10,
      100,
      1_000,
      10_000,
      100_000,
      1_000_000,
      10_000_000,
      100_000_000,
      1_000_000_000,
      10_000_000_000,
      100_000_000_000,
      1_000_000_000_000,
      10_000_000_000_000,
      100_000_000_000_000,
      1_000_000_000_000_000,
      10_000_000_000_000_000,
      100_000_000_000_000_000,
      1_000_000_000_000_000_000];

   Pow10_Small : constant array (0 .. 17) of Small_Power_Float :=
     [1.0, 1.0E1, 1.0E2, 1.0E3, 1.0E4, 1.0E5,
      1.0E6, 1.0E7, 1.0E8, 1.0E9, 1.0E10, 1.0E11,
      1.0E12, 1.0E13, 1.0E14, 1.0E15, 1.0E16, 1.0E17];

   Pow10_Unit : constant array (0 .. 15) of Unit_Power_Float :=
     [1.0, 1.0E1, 1.0E2, 1.0E3, 1.0E4, 1.0E5, 1.0E6, 1.0E7,
      1.0E8, 1.0E9, 1.0E10, 1.0E11, 1.0E12, 1.0E13, 1.0E14, 1.0E15];

   Pow10_Tiny : constant array (0 .. 3) of Tiny_Power_Float :=
     [1.0, 1.0E1, 1.0E2, 1.0E3];

   Pow10_Step16_Pos : constant array (0 .. 18) of Pos_Step16_Power_Float :=
     [1.0, 1.0E16, 1.0E32, 1.0E48, 1.0E64,
      1.0E80, 1.0E96, 1.0E112, 1.0E128, 1.0E144,
      1.0E160, 1.0E176, 1.0E192, 1.0E208, 1.0E224,
      1.0E240, 1.0E256, 1.0E272, 1.0E288];

   Pow10_Step16 : constant array (0 .. 19) of Step16_Power_Float :=
     [1.0, 1.0E16, 1.0E32, 1.0E48, 1.0E64,
      1.0E80, 1.0E96, 1.0E112, 1.0E128, 1.0E144,
      1.0E160, 1.0E176, 1.0E192, 1.0E208, 1.0E224,
      1.0E240, 1.0E256, 1.0E272, 1.0E288, 1.0E304];

   subtype Sig_Digit_Count is Natural range 0 .. 18;
   subtype Sci_Exp_Range is Interfaces.Integer_64 range -325 .. 308;
   subtype Norm_Float is Interfaces.IEEE_Float_64 range 1.0 .. 10.0;

   procedure Extract_Float_Parts
     (Data        : Octet_Array;
      Span_First  : Byte_Index;
      Span_Last   : Byte_Index;
      Is_Neg      : Boolean;
      Mant        : out Interfaces.Unsigned_64;
      Digit_Count : out Sig_Digit_Count;
      Exp10       : out Interfaces.Integer_64)
     with Pre  => Span_First in Data'Range
                  and then Span_Last in Data'Range
                  and then Span_First <= Span_Last,
          Post => (if Digit_Count = 0 then Mant = 0
                   else Mant >= 1 and then Mant < Pow10_U64 (Digit_Count))
                  and then Exp10 in -150_000_000 .. 150_000_000;

   procedure Extract_Float_Parts
     (Data        : Octet_Array;
      Span_First  : Byte_Index;
      Span_Last   : Byte_Index;
      Is_Neg      : Boolean;
      Mant        : out Interfaces.Unsigned_64;
      Digit_Count : out Sig_Digit_Count;
      Exp10       : out Interfaces.Integer_64)
   is
      Pos        : Cursor_Index;
      Extra_Int  : Byte_Count := 0;
      Frac_Zeros : Byte_Count := 0;
      Dec_Frac   : Byte_Count := 0;
      Exp_Neg    : Boolean := False;
      Parsed_Exp : Natural range 0 .. 100_000_000 := 0;
      Exp_Signed : Interfaces.Integer_64;
      B          : Octet;
   begin
      Mant        := 0;
      Digit_Count := 0;
      Pos         := (if Is_Neg and then Span_First < Span_Last
                      then Span_First + 1 else Span_First);

      while Pos <= Span_Last and then Is_Digit (Data (Pos)) loop
         pragma Loop_Invariant (Pos in Span_First .. Span_Last);
         pragma Loop_Invariant (Mant < Pow10_U64 (Digit_Count));
         pragma Loop_Invariant (if Digit_Count = 0 then Mant = 0);
         pragma Loop_Invariant (if Digit_Count > 0 then Mant >= 1);
         pragma Loop_Invariant (Extra_Int <= Pos - Span_First);
         pragma Loop_Variant (Increases => Pos);

         B := Data (Pos);
         if Digit_Count = 0 then
            if B /= 16#30# then
               Mant        := Interfaces.Unsigned_64 (B - 16#30#);
               Digit_Count := 1;
            end if;
         elsif Digit_Count < 18 then
            Mant := Mant * 10 + Interfaces.Unsigned_64 (B - 16#30#);
            Digit_Count := Digit_Count + 1;
         else
            Extra_Int := Extra_Int + 1;
         end if;
         Pos := Pos + 1;
      end loop;

      if Pos <= Span_Last and then Data (Pos) = 16#2E# then
         Pos := Pos + 1;
         while Pos <= Span_Last and then Is_Digit (Data (Pos)) loop
            pragma Loop_Invariant (Pos in Span_First .. Span_Last);
            pragma Loop_Invariant (Mant < Pow10_U64 (Digit_Count));
            pragma Loop_Invariant (if Digit_Count = 0 then Mant = 0);
            pragma Loop_Invariant (if Digit_Count > 0 then Mant >= 1);
            pragma Loop_Invariant (Frac_Zeros <= Pos - Span_First);
            pragma Loop_Invariant (Dec_Frac <= Pos - Span_First);
            pragma Loop_Variant (Increases => Pos);

            B := Data (Pos);
            if Digit_Count = 0 then
               if B = 16#30# then
                  Frac_Zeros := Frac_Zeros + 1;
               else
                  Mant        := Interfaces.Unsigned_64 (B - 16#30#);
                  Digit_Count := 1;
                  Dec_Frac    := 1;
               end if;
            elsif Digit_Count < 18 then
               Mant := Mant * 10 + Interfaces.Unsigned_64 (B - 16#30#);
               Digit_Count := Digit_Count + 1;
               Dec_Frac    := Dec_Frac + 1;
            end if;
            Pos := Pos + 1;
         end loop;
      end if;

      if Pos <= Span_Last
        and then (Data (Pos) = 16#65# or else Data (Pos) = 16#45#)
      then
         Pos := Pos + 1;
         if Pos <= Span_Last then
            if Data (Pos) = 16#2D# then
               Exp_Neg := True;
               Pos     := Pos + 1;
            elsif Data (Pos) = 16#2B# then
               Pos := Pos + 1;
            end if;
         end if;

         while Pos <= Span_Last and then Is_Digit (Data (Pos)) loop
            pragma Loop_Invariant (Pos in Span_First .. Span_Last);
            pragma Loop_Variant (Increases => Pos);

            B := Data (Pos);
            if Parsed_Exp <= 9_999_999 then
               Parsed_Exp := Parsed_Exp * 10 + Natural (B - 16#30#);
            else
               Parsed_Exp := 100_000_000;
            end if;
            Pos := Pos + 1;
         end loop;
      end if;

      Exp_Signed :=
        (if Exp_Neg then -Interfaces.Integer_64 (Parsed_Exp)
         else Interfaces.Integer_64 (Parsed_Exp));

      Exp10 :=
        Exp_Signed
        + Interfaces.Integer_64 (Extra_Int)
        - Interfaces.Integer_64 (Frac_Zeros)
        - Interfaces.Integer_64 (Dec_Frac);
   end Extract_Float_Parts;

   procedure Scale_Float64
     (F        : Norm_Float;
      Sci_Exp  : Sci_Exp_Range;
      Is_Neg   : Boolean;
      Err_Off  : Byte_Count;
      Value    : out Interfaces.IEEE_Float_64;
      Status   : out Parse_Status)
     with Post => Status.Error in No_Error | Error_Number_Out_Of_Range;

   procedure Scale_Float64
     (F        : Norm_Float;
      Sci_Exp  : Sci_Exp_Range;
      Is_Neg   : Boolean;
      Err_Off  : Byte_Count;
      Value    : out Interfaces.IEEE_Float_64;
      Status   : out Parse_Status)
   is
      Mag     : Interfaces.IEEE_Float_64;
      E_Pos   : Natural range 0 .. 307;
      E_Neg   : Positive range 1 .. 325;
      Q_Pos   : Natural range 0 .. 18;
      Q_Neg   : Natural range 0 .. 19;
      R       : Natural range 0 .. 15;
      Rem_Neg : Positive range 1 .. 21;
   begin
      Value := 0.0;

      if Sci_Exp = 308 then
         if F > 1.797693134862315 then
            Status := Make_Error (Error_Number_Out_Of_Range, Err_Off);
            return;
         end if;
         Mag := F * 1.0E308;
      elsif Sci_Exp >= 0 then
         E_Pos := Natural (Sci_Exp);
         if E_Pos <= 303 then
            Q_Pos := E_Pos / 16;
            R     := E_Pos mod 16;
            Mag   := (F * Pow10_Unit (R)) * Pow10_Step16_Pos (Q_Pos);
         else
            Mag := (F * Pow10_Tiny (E_Pos - 304)) * 1.0E304;
         end if;
      else
         E_Neg := Positive (-Sci_Exp);
         if E_Neg <= 304 then
            Q_Neg := E_Neg / 16;
            R     := E_Neg mod 16;
            Mag   := (F / Pow10_Unit (R)) / Pow10_Step16 (Q_Neg);
         else
            Rem_Neg := E_Neg - 304;
            Q_Neg   := Rem_Neg / 16;
            R       := Rem_Neg mod 16;
            Mag := ((F / 1.0E304) / Pow10_Step16 (Q_Neg)) / Pow10_Unit (R);
         end if;
      end if;

      Value  := (if Is_Neg then -Mag else Mag);
      Status := Status_OK;
   end Scale_Float64;

   procedure Parse_Float64
     (Data   : Octet_Array;
      Span   : Byte_Span;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Parse_Status)
   is
      Span_Last   : Byte_Index;
      Info        : Number_Token_Info;
      Next_Pos    : Cursor_Index;
      Scan_Stat   : Parse_Status;
      Is_Neg      : Boolean;
      Mant        : Interfaces.Unsigned_64;
      Digit_Count : Sig_Digit_Count;
      Exp10       : Interfaces.Integer_64;
      Sci_Exp     : Interfaces.Integer_64;
      K           : Natural range 0 .. 17;
      F_Raw       : Interfaces.IEEE_Float_64;
      F           : Norm_Float;
   begin
      Value := 0.0;

      if Span.Length = 0 then
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Span_Last := Span.First + (Span.Length - 1);
      Scan_Number
        (Data (Data'First .. Span_Last),
         Span.First, Info, Next_Pos, Scan_Stat);
      if not Is_OK (Scan_Stat) then
         Status := Scan_Stat;
         return;
      end if;

      if Next_Pos /= Span_Last + 1 then
         Status := Make_Error (Error_Invalid_Number, Next_Pos - Data'First);
         return;
      end if;

      Is_Neg := Info.Flags.Has_Minus;
      Extract_Float_Parts
        (Data, Span.First, Span_Last, Is_Neg, Mant, Digit_Count, Exp10);

      if Mant = 0 or else Digit_Count = 0 then
         Value  := (if Is_Neg then -0.0 else 0.0);
         Status := Status_OK;
         return;
      end if;

      K       := Digit_Count - 1;
      Sci_Exp := Exp10 + Interfaces.Integer_64 (K);

      if Sci_Exp < -325 then
         Value  := (if Is_Neg then -0.0 else 0.0);
         Status := Status_OK;
         return;
      end if;

      if Sci_Exp > 308 then
         Status :=
           Make_Error (Error_Number_Out_Of_Range, Span.First - Data'First);
         return;
      end if;

      F_Raw := Interfaces.IEEE_Float_64 (Mant) / Pow10_Small (K);
      if F_Raw < 1.0 then
         F := 1.0;
      elsif F_Raw > 10.0 then
         F := 10.0;
      else
         F := F_Raw;
      end if;

      Scale_Float64
        (F, Sci_Exp, Is_Neg, Span.First - Data'First, Value, Status);
   end Parse_Float64;

end JSON_Parser.Numbers;
