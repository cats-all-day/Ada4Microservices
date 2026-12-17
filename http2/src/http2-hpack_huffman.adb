with Interfaces;

package body HTTP2.HPACK_Huffman
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   procedure Huffman_Decode
     (Input   : Octet_Array;
      Output  : out Octet_Array;
      Out_Len : out Natural;
      Status  : out Protocol_Status)
   is
      Node     : Valid_Node_Index := Root_Node;
      Next     : Node_Ref;
      Pad_Bits : Natural := 0;
      All_Ones : Boolean := True;
      Byte_Val : Octet;
      Bit_Val  : Octet;
      Idx      : Octet_Index;
   begin
      Output  := [others => 0];
      Out_Len := 0;

      for I in 0 .. Input'Length - 1 loop
         pragma Loop_Invariant (Out_Len <= Output'Length);
         pragma Loop_Invariant (Pad_Bits <= 30);

         Idx      := Input'First + I;
         Byte_Val := Input (Idx);

         for Shift in reverse 0 .. 7 loop
            pragma Loop_Invariant (Out_Len <= Output'Length);
            pragma Loop_Invariant (Pad_Bits <= 30);

            Bit_Val := Interfaces.Shift_Right (Byte_Val, Shift) and 1;
            if Pad_Bits = 30 then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;
            Pad_Bits := Pad_Bits + 1;
            if Bit_Val = 0 then
               All_Ones := False;
            end if;

            if Bit_Val = 0 then
               Next := Decode_Trie (Node).Child_0;
            else
               Next := Decode_Trie (Node).Child_1;
            end if;

            if Next = Invalid_Node then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;

            if Decode_Trie (Next).Is_Leaf then
               if Out_Len = Output'Length then
                  Status := Make_Connection_Error (Err_Compression_Error);
                  return;
               end if;
               Output (Output'First + Out_Len) := Decode_Trie (Next).Symbol;
               Out_Len  := Out_Len + 1;
               Node     := Root_Node;
               Pad_Bits := 0;
               All_Ones := True;
            else
               Node := Next;
            end if;
         end loop;
      end loop;

      --  RFC 7541 Section 5.2: Trailing incomplete code MUST be <= 7 bits
      --  and consist solely of 1-bits (the MSB prefix of EOS).
      if Node /= Root_Node then
         if not All_Ones or else Pad_Bits > 7 then
            Status := Make_Connection_Error (Err_Compression_Error);
            return;
         end if;
      end if;

      Status := Status_OK;
   end Huffman_Decode;

   procedure Huffman_Encode
     (Input   : Octet_Array;
      Output  : out Octet_Array;
      Out_Len : out Natural;
      OK      : out Boolean)
   is
      subtype Bit_Count_Type is Natural range 0 .. 37;
      Acc       : Interfaces.Unsigned_64 := 0;
      Bit_Count : Bit_Count_Type := 0;
      Entry_Val : Huffman_Code;
      Shift_Amt : Natural;
      Byte_Out  : Interfaces.Unsigned_64;
      Pad_Mask  : Interfaces.Unsigned_64;
   begin
      Output  := [others => 0];
      Out_Len := 0;

      for I in 0 .. Input'Length - 1 loop
         pragma Loop_Invariant (Out_Len <= Output'Length);
         pragma Loop_Invariant (Bit_Count <= 7);

         Entry_Val := Encode_Table (Input (Input'First + I));
         Acc := Interfaces.Shift_Left (Acc, Entry_Val.Bits)
           or Interfaces.Unsigned_64 (Entry_Val.Code);
         Bit_Count := Bit_Count + Entry_Val.Bits;

         while Bit_Count >= 8 loop
            pragma Loop_Invariant (Out_Len <= Output'Length);
            pragma Loop_Invariant (Bit_Count in 8 .. 37);
            pragma Loop_Variant (Decreases => Bit_Count);

            if Out_Len = Output'Length then
               OK := False;
               return;
            end if;

            Shift_Amt := Bit_Count - 8;
            Byte_Out :=
              Interfaces.Shift_Right (Acc, Shift_Amt) and 16#FF#;
            Output (Output'First + Out_Len) := Octet (Byte_Out);
            Out_Len   := Out_Len + 1;
            Bit_Count := Bit_Count - 8;
         end loop;
      end loop;

      if Bit_Count > 0 then
         if Out_Len = Output'Length then
            OK := False;
            return;
         end if;
         Shift_Amt := 8 - Bit_Count;
         Pad_Mask :=
           Interfaces.Shift_Left (Interfaces.Unsigned_64'(1), Shift_Amt) - 1;
         Byte_Out :=
           (Interfaces.Shift_Left (Acc, Shift_Amt) and 16#FF#) or Pad_Mask;
         Output (Output'First + Out_Len) := Octet (Byte_Out);
         Out_Len := Out_Len + 1;
      end if;

      OK := True;
   end Huffman_Encode;

end HTTP2.HPACK_Huffman;
