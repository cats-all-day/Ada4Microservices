--  Implementation of PG_Wire.Codec network-byte-order and framing helpers.

package body PG_Wire.Codec
  with SPARK_Mode => On
is

   function UInt64_To_Int64 (U : UInt64) return Int64 is
   begin
      if U <= 16#7FFF_FFFF_FFFF_FFFF# then
         return Int64 (U);
      elsif U = 16#8000_0000_0000_0000# then
         return Int64'First;
      else
         declare
            D : constant UInt64 := UInt64'Last - U;
            V : constant Int64  := -Int64 (D) - 1;
         begin
            pragma Assert (D < 16#7FFF_FFFF_FFFF_FFFF#);
            pragma Assert (V < 0 and then V /= Int64'First);
            pragma Assert (-(V + 1) = Int64 (D));
            pragma Assert (UInt64 (-(V + 1)) = D);
            pragma Assert
              (Int64_To_UInt64 (V) = UInt64'Last - UInt64 (-(V + 1)));
            pragma Assert (UInt64'Last - D = U);
            pragma Assert (Int64_To_UInt64 (V) = U);
            return V;
         end;
      end if;
   end UInt64_To_Int64;

   procedure Encode_UInt16
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt16)
   is
   begin
      Buf (Offset)     := Octet (Interfaces.Shift_Right (Value, 8));
      Buf (Offset + 1) := Octet (Value and 16#00FF#);
   end Encode_UInt16;

   procedure Encode_Int16
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int16)
   is
   begin
      Encode_UInt16 (Buf, Offset, Int16_To_UInt16 (Value));
   end Encode_Int16;

   procedure Encode_UInt32
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt32)
   is
   begin
      Buf (Offset)     := Octet (Interfaces.Shift_Right (Value, 24));
      Buf (Offset + 1) := Octet (Interfaces.Shift_Right (Value, 16)
                                 and 16#FF#);
      Buf (Offset + 2) := Octet (Interfaces.Shift_Right (Value, 8)
                                 and 16#FF#);
      Buf (Offset + 3) := Octet (Value and 16#FF#);
   end Encode_UInt32;

   procedure Encode_Int32
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int32)
   is
   begin
      Encode_UInt32 (Buf, Offset, Int32_To_UInt32 (Value));
   end Encode_Int32;

   procedure Encode_UInt64
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : UInt64)
   is
   begin
      Buf (Offset)     := Octet (Interfaces.Shift_Right (Value, 56));
      Buf (Offset + 1) := Octet (Interfaces.Shift_Right (Value, 48)
                                 and 16#FF#);
      Buf (Offset + 2) := Octet (Interfaces.Shift_Right (Value, 40)
                                 and 16#FF#);
      Buf (Offset + 3) := Octet (Interfaces.Shift_Right (Value, 32)
                                 and 16#FF#);
      Buf (Offset + 4) := Octet (Interfaces.Shift_Right (Value, 24)
                                 and 16#FF#);
      Buf (Offset + 5) := Octet (Interfaces.Shift_Right (Value, 16)
                                 and 16#FF#);
      Buf (Offset + 6) := Octet (Interfaces.Shift_Right (Value, 8)
                                 and 16#FF#);
      Buf (Offset + 7) := Octet (Value and 16#FF#);
   end Encode_UInt64;

   procedure Encode_Int64
     (Buf    : in out Octet_Array;
      Offset : Byte_Index;
      Value  : Int64)
   is
   begin
      Encode_UInt64 (Buf, Offset, Int64_To_UInt64 (Value));
   end Encode_Int64;

   function Has_Embedded_Null (Data : Octet_Array) return Boolean is
   begin
      for I in Data'Range loop
         pragma Loop_Invariant
           (for all K in Data'First .. I - 1 => Data (K) /= 0);
         if Data (I) = 0 then
            return True;
         end if;
      end loop;
      return False;
   end Has_Embedded_Null;

   procedure Encode_CString
     (Value  : Octet_Array;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Has_Embedded_Null (Value) then
         Next   := Offset;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Offset > Output'Last
        or else Output'Last - Offset < Value'Length
      then
         Next   := Offset;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      if Value'Length > 0 then
         for I in 0 .. Value'Length - 1 loop
            pragma Loop_Invariant
              (for all K in 0 .. I - 1 =>
                 Output (Offset + K) = Value (Value'First + K));
            pragma Loop_Invariant
              (for all K in Output'Range =>
                 (if K < Offset or else K >= Offset + I then
                    Output (K) = Output'Loop_Entry (K)));
            Output (Offset + I) := Value (Value'First + I);
         end loop;
      end if;

      Output (Offset + Value'Length) := 0;
      Next   := Offset + Value'Length + 1;
      Status := Status_OK;
   end Encode_CString;

   procedure Decode_CString
     (Payload : Octet_Array;
      Offset  : Cursor_Index;
      Span    : out Byte_Span;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
   is
   begin
      Span := (First => 1, Length => 0);
      Next := Offset;

      if Payload'Length = 0 or else Offset > Payload'Last then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      for I in Offset .. Payload'Last loop
         pragma Loop_Invariant
           (for all K in Offset .. I - 1 => Payload (K) /= 0);
         if Payload (I) = 0 then
            Span := (First => Offset, Length => I - Offset);
            Next := I + 1;
            Status := Status_OK;
            return;
         end if;
      end loop;

      Status := Make_Error (Missing_Null_Terminator, Offset - Payload'First);
   end Decode_CString;

   procedure Inspect_Typed_Frame
     (Data   : Octet_Array;
      Header : out Message_Header;
      Status : out Wire_Status)
   is
      Tag     : Octet;
      Raw_Len : Int32;
      Pay_Len : Byte_Count;
      Total   : Byte_Count;
   begin
      Header := (Tag            => 0,
                 Wire_Length    => 4,
                 Payload_Length => 0,
                 Total_Size     => 5);

      if Data'Length < 5 then
         Status := Make_Error (Need_More_Data);
         return;
      end if;

      Tag     := Data (Data'First);
      Raw_Len := Decode_Int32 (Data, Data'First + 1);

      if Raw_Len < 4 then
         Status := Make_Error (Invalid_Frame_Length, 1);
         return;
      end if;

      if Int64 (Raw_Len) - 4 > Int64 (Max_Frame_Payload) then
         Status := Make_Error (Message_Too_Large, 1);
         return;
      end if;

      Pay_Len := Byte_Count (Raw_Len - 4);
      Total   := 5 + Pay_Len;
      Header  := (Tag            => Tag,
                  Wire_Length    => Raw_Len,
                  Payload_Length => Pay_Len,
                  Total_Size     => Total);

      if Data'Length < Total then
         Status := Make_Error (Need_More_Data);
         return;
      end if;

      Status := Status_OK;
   end Inspect_Typed_Frame;

   procedure Inspect_Startup_Frame
     (Data   : Octet_Array;
      Info   : out Startup_Frame_Info;
      Status : out Wire_Status)
   is
      Raw_Len : Int32;
      Total   : Byte_Count;
   begin
      Info := (Wire_Length    => 8,
               Payload_Length => 4,
               Total_Size     => 8);

      if Data'Length < 4 then
         Status := Make_Error (Need_More_Data);
         return;
      end if;

      Raw_Len := Decode_Int32 (Data, Data'First);

      if Raw_Len < 8 then
         Status := Make_Error (Invalid_Frame_Length, 0);
         return;
      end if;

      if Int64 (Raw_Len) > Int64 (Max_Buffer_Length) then
         Status := Make_Error (Message_Too_Large, 0);
         return;
      end if;

      Total := Byte_Count (Raw_Len);
      Info  := (Wire_Length    => Raw_Len,
                Payload_Length => Total - 4,
                Total_Size     => Total);

      if Data'Length < Total then
         Status := Make_Error (Need_More_Data);
         return;
      end if;

      Status := Status_OK;
   end Inspect_Startup_Frame;

   procedure Write_Typed_Header
     (Output         : in out Octet_Array;
      Offset         : Byte_Index;
      Tag            : Octet;
      Payload_Length : Byte_Count)
   is
   begin
      Output (Offset) := Tag;
      Encode_Int32 (Output, Offset + 1, Int32 (Payload_Length + 4));
   end Write_Typed_Header;

end PG_Wire.Codec;
