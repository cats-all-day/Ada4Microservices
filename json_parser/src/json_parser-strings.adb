--  Implementation of RFC 8259 JSON string scanning, unescaping, and equality.

with Interfaces;
with JSON_Parser.UTF8; use JSON_Parser.UTF8;

package body JSON_Parser.Strings
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   function Is_Hex_Digit (B : Octet) return Boolean is
     ((B in 16#30# .. 16#39#)
      or else (B in 16#41# .. 16#46#)
      or else (B in 16#61# .. 16#66#));

   function Hex_Value (B : Octet) return Interfaces.Unsigned_32
     with Pre  => Is_Hex_Digit (B),
          Post => Hex_Value'Result <= 15;

   function Hex_Value (B : Octet) return Interfaces.Unsigned_32 is
   begin
      if B in 16#30# .. 16#39# then
         return Interfaces.Unsigned_32 (B - 16#30#);
      elsif B in 16#41# .. 16#46# then
         return Interfaces.Unsigned_32 (B - 16#41# + 10);
      else
         return Interfaces.Unsigned_32 (B - 16#61# + 10);
      end if;
   end Hex_Value;

   procedure Parse_Hex4
     (Data      : Octet_Array;
      Hex_Pos   : Byte_Index;
      Last      : Byte_Index;
      Value     : out Code_Point;
      EOF_Hit   : out Boolean;
      Valid_Hex : out Boolean)
     with Pre  => Hex_Pos in Data'Range
                  and then Last in Data'Range
                  and then Hex_Pos <= Last,
          Post => (if Valid_Hex then
                     Last - Hex_Pos >= 3 and then Value <= 16#FFFF#);

   procedure Parse_Hex4
     (Data      : Octet_Array;
      Hex_Pos   : Byte_Index;
      Last      : Byte_Index;
      Value     : out Code_Point;
      EOF_Hit   : out Boolean;
      Valid_Hex : out Boolean)
   is
      B0, B1, B2, B3 : Octet;
      Rem_After      : constant Natural := Last - Hex_Pos;
   begin
      Value     := 0;
      EOF_Hit   := False;
      Valid_Hex := False;

      B0 := Data (Hex_Pos);
      if not Is_Hex_Digit (B0) then
         return;
      end if;

      if Rem_After < 1 then
         EOF_Hit := True;
         return;
      end if;
      B1 := Data (Hex_Pos + 1);
      if not Is_Hex_Digit (B1) then
         return;
      end if;

      if Rem_After < 2 then
         EOF_Hit := True;
         return;
      end if;
      B2 := Data (Hex_Pos + 2);
      if not Is_Hex_Digit (B2) then
         return;
      end if;

      if Rem_After < 3 then
         EOF_Hit := True;
         return;
      end if;
      B3 := Data (Hex_Pos + 3);
      if not Is_Hex_Digit (B3) then
         return;
      end if;

      Value :=
        Hex_Value (B0) * 4096
        + Hex_Value (B1) * 256
        + Hex_Value (B2) * 16
        + Hex_Value (B3);
      Valid_Hex := True;
   end Parse_Hex4;

   procedure Decode_Next_JSON_Char
     (Data         : Octet_Array;
      Pos          : Byte_Index;
      Last         : Byte_Index;
      CP           : out Code_Point;
      Unit_Len     : out UTF8_Byte_Len;
      Consumed     : out Positive;
      Is_End_Quote : out Boolean;
      Status       : out Parse_Status)
     with Pre  => Pos in Data'Range
                  and then Last in Data'Range
                  and then Pos <= Last,
          Post => (if Is_OK (Status) then
                     (if Is_End_Quote then
                        Consumed = 1
                      else
                        Is_Scalar_Value (CP)
                        and then Unit_Len = UTF8_Encoded_Length (CP)
                        and then Consumed - 1 <= Last - Pos
                        and then Unit_Len <= Consumed
                        and then (if Data (Pos) /= 16#5C# then
                                    Unit_Len = Consumed)));

   procedure Decode_Next_JSON_Char
     (Data         : Octet_Array;
      Pos          : Byte_Index;
      Last         : Byte_Index;
      CP           : out Code_Point;
      Unit_Len     : out UTF8_Byte_Len;
      Consumed     : out Positive;
      Is_End_Quote : out Boolean;
      Status       : out Parse_Status)
   is
      B0, B1    : Octet;
      Rem_After : constant Natural := Last - Pos;
      CP1, CP2  : Code_Point;
      EOF_Hit   : Boolean;
      Valid_Hex : Boolean;
      UTF8_OK   : Boolean;
   begin
      CP           := 0;
      Unit_Len     := 1;
      Consumed     := 1;
      Is_End_Quote := False;
      Status       := Status_OK;

      B0 := Data (Pos);

      if B0 = 16#22# then
         Is_End_Quote := True;
         return;
      end if;

      if B0 < 16#20# then
         Status :=
           Make_Error (Error_Unescaped_Control_Char, Pos - Data'First);
         return;
      end if;

      if B0 = 16#5C# then
         if Rem_After < 1 then
            Status :=
              Make_Error (Error_Unexpected_EOF, Last - Data'First + 1);
            return;
         end if;

         B1 := Data (Pos + 1);
         case B1 is
            when 16#22# | 16#5C# | 16#2F# =>
               CP       := Code_Point (B1);
               Consumed := 2;
            when 16#62# =>
               CP       := 16#08#;
               Consumed := 2;
            when 16#66# =>
               CP       := 16#0C#;
               Consumed := 2;
            when 16#6E# =>
               CP       := 16#0A#;
               Consumed := 2;
            when 16#72# =>
               CP       := 16#0D#;
               Consumed := 2;
            when 16#74# =>
               CP       := 16#09#;
               Consumed := 2;
            when 16#75# =>
               if Rem_After < 2 then
                  Status :=
                    Make_Error (Error_Unexpected_EOF, Last - Data'First + 1);
                  return;
               end if;

               Parse_Hex4 (Data, Pos + 2, Last, CP1, EOF_Hit, Valid_Hex);
               if EOF_Hit then
                  Status :=
                    Make_Error (Error_Unexpected_EOF, Last - Data'First + 1);
                  return;
               elsif not Valid_Hex then
                  Status :=
                    Make_Error (Error_Invalid_Unicode_Escape,
                                Pos - Data'First);
                  return;
               end if;

               if Is_Low_Surrogate (CP1) then
                  Status :=
                    Make_Error (Error_Invalid_Surrogate, Pos - Data'First);
                  return;
               elsif Is_High_Surrogate (CP1) then
                  if Rem_After < 6 then
                     Status :=
                       Make_Error (Error_Unexpected_EOF,
                                   Last - Data'First + 1);
                     return;
                  end if;
                  if Data (Pos + 6) /= 16#5C# then
                     Status :=
                       Make_Error (Error_Invalid_Surrogate, Pos - Data'First);
                     return;
                  end if;
                  if Rem_After < 7 then
                     Status :=
                       Make_Error (Error_Unexpected_EOF,
                                   Last - Data'First + 1);
                     return;
                  end if;
                  if Data (Pos + 7) /= 16#75# then
                     Status :=
                       Make_Error (Error_Invalid_Surrogate, Pos - Data'First);
                     return;
                  end if;
                  if Rem_After < 8 then
                     Status :=
                       Make_Error (Error_Unexpected_EOF,
                                   Last - Data'First + 1);
                     return;
                  end if;

                  Parse_Hex4 (Data, Pos + 8, Last, CP2, EOF_Hit, Valid_Hex);
                  if EOF_Hit then
                     Status :=
                       Make_Error (Error_Unexpected_EOF,
                                   Last - Data'First + 1);
                     return;
                  elsif not Valid_Hex then
                     Status :=
                       Make_Error (Error_Invalid_Unicode_Escape,
                                   (Pos + 6) - Data'First);
                     return;
                  elsif not Is_Low_Surrogate (CP2) then
                     Status :=
                       Make_Error (Error_Invalid_Surrogate, Pos - Data'First);
                     return;
                  end if;

                  CP       := Combine_Surrogates (CP1, CP2);
                  Unit_Len := UTF8_Encoded_Length (CP);
                  Consumed := 12;
               else
                  CP       := CP1;
                  Unit_Len := UTF8_Encoded_Length (CP);
                  Consumed := 6;
               end if;
            when others =>
               Status := Make_Error (Error_Invalid_Escape, Pos - Data'First);
         end case;
         return;
      end if;

      if B0 <= 16#7F# then
         CP       := Code_Point (B0);
         Unit_Len := 1;
         Consumed := 1;
         return;
      end if;

      Decode_Code_Point
        (Data (Data'First .. Last), Pos, CP1, Unit_Len, UTF8_OK);
      if not UTF8_OK or else not Is_Scalar_Value (CP1) then
         Status := Make_Error (Error_Invalid_UTF8, Pos - Data'First);
         return;
      end if;

      CP       := CP1;
      Consumed := Unit_Len;
   end Decode_Next_JSON_Char;

   procedure Scan_String
     (Data      : Octet_Array;
      Start_Pos : Byte_Index;
      Info      : out String_Token_Info;
      Next_Pos  : out Cursor_Index;
      Status    : out Parse_Status)
   is
      Inner_First : Byte_Index;
      Pos         : Byte_Index;
      CP          : Code_Point;
      Unit_Len    : UTF8_Byte_Len;
      Consumed    : Positive;
      Is_Quote    : Boolean;
      Saw_Esc     : Boolean := False;
      Decoded_Acc : Byte_Count := 0;
      Char_Status : Parse_Status;
   begin
      Info :=
        (Inner_Span     => (First => 1, Length => 0),
         Has_Escapes    => False,
         Decoded_Length => 0);
      Next_Pos := Start_Pos;

      if Data (Start_Pos) /= 16#22# then
         Status :=
           Make_Error (Error_Unexpected_Token, Start_Pos - Data'First);
         return;
      end if;

      if Start_Pos = Data'Last then
         Status := Make_Error (Error_Unexpected_EOF, Data'Length);
         return;
      end if;

      Inner_First := Start_Pos + 1;
      Pos         := Inner_First;

      loop
         pragma Loop_Invariant (Pos in Inner_First .. Data'Last);
         pragma Loop_Invariant (Decoded_Acc <= Pos - Inner_First);
         pragma Loop_Invariant
           (if not Saw_Esc then Decoded_Acc = Pos - Inner_First);
         pragma Loop_Variant (Increases => Pos);

         Decode_Next_JSON_Char
           (Data         => Data,
            Pos          => Pos,
            Last         => Data'Last,
            CP           => CP,
            Unit_Len     => Unit_Len,
            Consumed     => Consumed,
            Is_End_Quote => Is_Quote,
            Status       => Char_Status);

         if not Is_OK (Char_Status) then
            Status := Char_Status;
            return;
         end if;

         if Is_Quote then
            Info :=
              (Inner_Span     =>
                 (First => Inner_First, Length => Pos - Inner_First),
               Has_Escapes    => Saw_Esc,
               Decoded_Length => Decoded_Acc);
            Next_Pos := Pos + 1;
            Status   := Status_OK;
            return;
         end if;

         if not Is_Scalar_Value (CP) then
            Status :=
              Make_Error (Error_Invalid_Surrogate, Pos - Data'First);
            return;
         end if;

         if Data (Pos) = 16#5C# then
            Saw_Esc := True;
         end if;

         Decoded_Acc := Decoded_Acc + Unit_Len;

         if Consumed - 1 = Data'Last - Pos then
            Status := Make_Error (Error_Unexpected_EOF, Data'Length);
            return;
         end if;

         Pos := Pos + Consumed;
      end loop;
   end Scan_String;

   procedure Unescape_String
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Output     : out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Parse_Status)
   is
      Span_Last   : Byte_Index;
      Pos         : Byte_Index;
      Out_Pos     : Byte_Count := 0;
      CP          : Code_Point;
      Unit_Len    : UTF8_Byte_Len;
      Enc_Len     : UTF8_Byte_Len;
      Consumed    : Positive;
      Is_Quote    : Boolean;
      Char_Status : Parse_Status;
   begin
      Output  := [others => 0];
      Written := 0;
      Status  := Status_OK;

      if Inner_Span.Length = 0 then
         return;
      end if;

      Span_Last := Inner_Span.First + (Inner_Span.Length - 1);
      Pos       := Inner_Span.First;

      loop
         pragma Loop_Invariant (Pos in Inner_Span.First .. Span_Last);
         pragma Loop_Invariant (Out_Pos <= Output'Length);
         pragma Loop_Invariant (Out_Pos <= Pos - Inner_Span.First);
         pragma Loop_Variant (Increases => Pos);

         Decode_Next_JSON_Char
           (Data         => Data,
            Pos          => Pos,
            Last         => Span_Last,
            CP           => CP,
            Unit_Len     => Unit_Len,
            Consumed     => Consumed,
            Is_End_Quote => Is_Quote,
            Status       => Char_Status);

         if not Is_OK (Char_Status) then
            Output  := [others => 0];
            Written := 0;
            Status  := Char_Status;
            return;
         end if;

         if Is_Quote then
            Output  := [others => 0];
            Written := 0;
            Status  :=
              Make_Error (Error_Unexpected_Token, Pos - Data'First);
            return;
         end if;

         if Output'Length - Out_Pos < Unit_Len then
            Output  := [others => 0];
            Written := 0;
            Status  :=
              Make_Error (Error_Buffer_Too_Small, Pos - Data'First);
            return;
         end if;

         Encode_Code_Point
           (CP, Output, Output'First + Out_Pos, Enc_Len);
         Out_Pos := Out_Pos + Enc_Len;

         if Consumed - 1 = Span_Last - Pos then
            exit;
         end if;

         Pos := Pos + Consumed;
      end loop;

      Written := Out_Pos;
   end Unescape_String;

   subtype UTF8_Unit_Buffer is Octet_Array (1 .. 4);

   function String_Equals_UTF8
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Expected   : Octet_Array) return Boolean
   is
      Span_Last   : Byte_Index;
      Pos         : Byte_Index;
      Exp_Done    : Byte_Count := 0;
      CP          : Code_Point;
      Unit_Buf    : UTF8_Unit_Buffer := [others => 0];
      Unit_Len    : UTF8_Byte_Len;
      Enc_Len     : UTF8_Byte_Len;
      Consumed    : Positive;
      Is_Quote    : Boolean;
      Char_Status : Parse_Status;
   begin
      if Inner_Span.Length = 0 then
         return Expected'Length = 0;
      end if;

      if Expected'Length = 0 then
         return False;
      end if;

      Span_Last := Inner_Span.First + (Inner_Span.Length - 1);
      Pos       := Inner_Span.First;

      loop
         pragma Loop_Invariant (Pos in Inner_Span.First .. Span_Last);
         pragma Loop_Invariant (Exp_Done <= Expected'Length);
         pragma Loop_Variant (Increases => Pos);

         Decode_Next_JSON_Char
           (Data         => Data,
            Pos          => Pos,
            Last         => Span_Last,
            CP           => CP,
            Unit_Len     => Unit_Len,
            Consumed     => Consumed,
            Is_End_Quote => Is_Quote,
            Status       => Char_Status);

         if not Is_OK (Char_Status) or else Is_Quote then
            return False;
         end if;

         if Expected'Length - Exp_Done < Unit_Len then
            return False;
         end if;

         Encode_Code_Point (CP, Unit_Buf, 1, Enc_Len);

         for I in 0 .. Enc_Len - 1 loop
            if Expected (Expected'First + Exp_Done + I) /= Unit_Buf (1 + I)
            then
               return False;
            end if;
         end loop;

         Exp_Done := Exp_Done + Enc_Len;

         if Consumed - 1 = Span_Last - Pos then
            exit;
         end if;

         Pos := Pos + Consumed;
      end loop;

      return Exp_Done = Expected'Length;
   end String_Equals_UTF8;

   function String_Equals
     (Data       : Octet_Array;
      Inner_Span : Byte_Span;
      Expected   : String) return Boolean
   is
      Exp_Octets : constant Octet_Array := From_String (Expected);
   begin
      return String_Equals_UTF8 (Data, Inner_Span, Exp_Octets);
   end String_Equals;

   function Strings_Equal
     (Data_A : Octet_Array;
      Span_A : Byte_Span;
      Data_B : Octet_Array;
      Span_B : Byte_Span) return Boolean
   is
      Last_A, Last_B   : Byte_Index;
      Pos_A, Pos_B     : Byte_Index;
      Done_A, Done_B   : Boolean := False;
      CP_A, CP_B       : Code_Point;
      Len_A, Len_B     : UTF8_Byte_Len;
      Cons_A, Cons_B   : Positive;
      Quote_A, Quote_B : Boolean;
      Stat_A, Stat_B   : Parse_Status;
   begin
      if Span_A.Length = 0 and then Span_B.Length = 0 then
         return True;
      end if;

      if Span_A.Length = 0 or else Span_B.Length = 0 then
         return False;
      end if;

      Last_A := Span_A.First + (Span_A.Length - 1);
      Last_B := Span_B.First + (Span_B.Length - 1);
      Pos_A  := Span_A.First;
      Pos_B  := Span_B.First;

      loop
         pragma Loop_Invariant (Pos_A in Span_A.First .. Last_A);
         pragma Loop_Invariant (Pos_B in Span_B.First .. Last_B);
         pragma Loop_Invariant (not Done_A and then not Done_B);
         pragma Loop_Variant (Increases => Pos_A);

         Decode_Next_JSON_Char
           (Data         => Data_A,
            Pos          => Pos_A,
            Last         => Last_A,
            CP           => CP_A,
            Unit_Len     => Len_A,
            Consumed     => Cons_A,
            Is_End_Quote => Quote_A,
            Status       => Stat_A);

         Decode_Next_JSON_Char
           (Data         => Data_B,
            Pos          => Pos_B,
            Last         => Last_B,
            CP           => CP_B,
            Unit_Len     => Len_B,
            Consumed     => Cons_B,
            Is_End_Quote => Quote_B,
            Status       => Stat_B);

         if not Is_OK (Stat_A)
           or else not Is_OK (Stat_B)
           or else Quote_A
           or else Quote_B
         then
            return False;
         end if;

         if CP_A /= CP_B or else Len_A /= Len_B then
            return False;
         end if;

         Done_A := (Cons_A - 1 = Last_A - Pos_A);
         Done_B := (Cons_B - 1 = Last_B - Pos_B);

         if Done_A and then Done_B then
            return True;
         elsif Done_A or else Done_B then
            return False;
         end if;

         Pos_A := Pos_A + Cons_A;
         Pos_B := Pos_B + Cons_B;
      end loop;
   end Strings_Equal;

end JSON_Parser.Strings;
