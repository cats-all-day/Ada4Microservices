package body HTTP2.Frames
  with SPARK_Mode => On
is
   function Decode_UInt31 (Input : Octet_Array; Offset : Natural) return UInt31
     with Pre  => Offset <= Input'Length - 4
                  and then Input'Length >= 4,
          Post =>
            Decode_UInt31'Result =
              UInt31 (Input (Input'First + Offset) and 16#7F#) * 16_777_216
              + UInt31 (Input (Input'First + Offset + 1)) * 65_536
              + UInt31 (Input (Input'First + Offset + 2)) * 256
              + UInt31 (Input (Input'First + Offset + 3));

   procedure Encode_UInt31
     (Value  : UInt31;
      Output : in out Octet_Array;
      Offset : Natural)
     with Pre  => Offset <= Output'Length - 4
                  and then Output'Length >= 4,
          Post =>
            (Output (Output'First + Offset) and 16#80#) = 0
            and then
              UInt31 (Output (Output'First + Offset) and 16#7F#) * 16_777_216
              + UInt31 (Output (Output'First + Offset + 1)) * 65_536
              + UInt31 (Output (Output'First + Offset + 2)) * 256
              + UInt31 (Output (Output'First + Offset + 3)) = Value
            and then
              (for all I in Output'Range =>
                 (if I < Output'First + Offset
                    or else I > Output'First + Offset + 3
                  then Output (I) = Output'Old (I)));

   function Decode_UInt32 (Input : Octet_Array; Offset : Natural) return UInt32
     with Pre  => Offset <= Input'Length - 4
                  and then Input'Length >= 4,
          Post =>
            Decode_UInt32'Result =
              (Interfaces.Shift_Left
                 (UInt32 (Input (Input'First + Offset)), 24)
               or Interfaces.Shift_Left
                    (UInt32 (Input (Input'First + Offset + 1)), 16)
               or Interfaces.Shift_Left
                    (UInt32 (Input (Input'First + Offset + 2)), 8)
               or UInt32 (Input (Input'First + Offset + 3)));

   procedure Encode_UInt32
     (Value  : UInt32;
      Output : in out Octet_Array;
      Offset : Natural)
     with Pre  => Offset <= Output'Length - 4
                  and then Output'Length >= 4,
          Post =>
            Decode_UInt32 (Output, Offset) = Value
            and then
              (for all I in Output'Range =>
                 (if I < Output'First + Offset
                    or else I > Output'First + Offset + 3
                  then Output (I) = Output'Old (I)));

   function Decode_UInt31
     (Input  : Octet_Array;
      Offset : Natural) return UInt31
   is
      Base : constant Octet_Index := Input'First + Offset;
   begin
      return UInt31 (Input (Base) and 16#7F#) * 16_777_216
        + UInt31 (Input (Base + 1)) * 65_536
        + UInt31 (Input (Base + 2)) * 256
        + UInt31 (Input (Base + 3));
   end Decode_UInt31;

   procedure Encode_UInt31
     (Value  : UInt31;
      Output : in out Octet_Array;
      Offset : Natural)
   is
      Base : constant Octet_Index := Output'First + Offset;
      R3   : constant UInt31 := Value / 256;
      D3   : constant UInt31 := Value mod 256;
      R2   : constant UInt31 := R3 / 256;
      D2   : constant UInt31 := R3 mod 256;
      D0   : constant UInt31 := R2 / 256;
      D1   : constant UInt31 := R2 mod 256;
      B0   : constant Octet := Octet (D0);
      B1   : constant Octet := Octet (D1);
      B2   : constant Octet := Octet (D2);
      B3   : constant Octet := Octet (D3);
   begin
      pragma Assert (Value = R3 * 256 + D3);
      pragma Assert (R3 = R2 * 256 + D2);
      pragma Assert (R2 = D0 * 256 + D1);
      pragma Assert
        (D0 * 16_777_216 + D1 * 65_536 + D2 * 256 + D3 = Value);
      pragma Assert (B0 < 128);
      pragma Assert ((B0 and 16#80#) = 0);
      pragma Assert ((B0 and 16#7F#) = B0);
      pragma Assert (UInt31 (B0) = D0);
      pragma Assert (UInt31 (B1) = D1);
      pragma Assert (UInt31 (B2) = D2);
      pragma Assert (UInt31 (B3) = D3);
      Output (Base)     := B0;
      Output (Base + 1) := B1;
      Output (Base + 2) := B2;
      Output (Base + 3) := B3;
   end Encode_UInt31;

   function Decode_UInt32
     (Input  : Octet_Array;
      Offset : Natural) return UInt32
   is
      Base : constant Octet_Index := Input'First + Offset;
   begin
      return Interfaces.Shift_Left (UInt32 (Input (Base)), 24)
        or Interfaces.Shift_Left (UInt32 (Input (Base + 1)), 16)
        or Interfaces.Shift_Left (UInt32 (Input (Base + 2)), 8)
        or UInt32 (Input (Base + 3));
   end Decode_UInt32;

   procedure Encode_UInt32
     (Value  : UInt32;
      Output : in out Octet_Array;
      Offset : Natural)
   is
      Base : constant Octet_Index := Output'First + Offset;
   begin
      Output (Base) :=
        Octet (Interfaces.Shift_Right (Value, 24) and 16#FF#);
      Output (Base + 1) :=
        Octet (Interfaces.Shift_Right (Value, 16) and 16#FF#);
      Output (Base + 2) :=
        Octet (Interfaces.Shift_Right (Value, 8) and 16#FF#);
      Output (Base + 3) := Octet (Value and 16#FF#);
   end Encode_UInt32;

   function Decode_Header (Input : Octet_Array) return Frame_Header is
      Base : constant Octet_Index := Input'First;
      Len  : constant UInt24 :=
        UInt24 (Input (Base)) * 65_536
        + UInt24 (Input (Base + 1)) * 256
        + UInt24 (Input (Base + 2));
      SID  : constant Stream_ID := Decode_UInt31 (Input, 5);
   begin
      return
        (Length     => Len,
         Frame_Type => Input (Base + 3),
         Flags      => Input (Base + 4),
         Stream     => SID);
   end Decode_Header;

   procedure Encode_Header
     (Header : Frame_Header;
      Output : out Octet_Array)
   is
      Base : constant Octet_Index := Output'First;
      R1   : constant UInt24 := Header.Length / 256;
      D2   : constant UInt24 := Header.Length mod 256;
      D0   : constant UInt24 := R1 / 256;
      D1   : constant UInt24 := R1 mod 256;
   begin
      pragma Assert (Header.Length = R1 * 256 + D2);
      pragma Assert (R1 = D0 * 256 + D1);
      pragma Assert (D0 * 65_536 + D1 * 256 + D2 = Header.Length);
      Output := [others => 0];
      Output (Base)     := Octet (D0);
      Output (Base + 1) := Octet (D1);
      Output (Base + 2) := Octet (D2);
      Output (Base + 3) := Header.Frame_Type;
      Output (Base + 4) := Sanitize_Flags (Header.Frame_Type, Header.Flags);
      pragma Assert (UInt24 (Output (Base)) = D0);
      pragma Assert (UInt24 (Output (Base + 1)) = D1);
      pragma Assert (UInt24 (Output (Base + 2)) = D2);
      Encode_UInt31 (Header.Stream, Output, 5);
   end Encode_Header;

   function Validate_Frame_Header
     (Header   : Frame_Header;
      Max_Size : Max_Frame_Size) return Protocol_Status
   is
   begin
      --  RFC 9113 Section 4.2: Check maximum frame payload size first.
      if Header.Length > Max_Size then
         if Header.Frame_Type in Frame_Headers | Frame_Push_Promise
              | Frame_Continuation | Frame_Settings
           or else Header.Stream = Connection_Stream_ID
         then
            return Make_Connection_Error (Err_Frame_Size_Error);
         else
            return Make_Stream_Error (Header.Stream, Err_Frame_Size_Error);
         end if;
      end if;

      case Header.Frame_Type is
         when Frame_Data | Frame_Headers | Frame_Continuation =>
            if Header.Stream = Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            end if;
            return Status_OK;

         when Frame_Priority =>
            if Header.Stream = Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Header.Length /= Priority_Payload_Size then
               return Make_Stream_Error (Header.Stream, Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_RST_Stream =>
            if Header.Stream = Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Header.Length /= RST_Stream_Payload_Size then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_Settings =>
            if Header.Stream /= Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Has_Flag (Header.Flags, Flag_Ack) then
               if Header.Length /= 0 then
                  return Make_Connection_Error (Err_Frame_Size_Error);
               end if;
            elsif Header.Length mod Setting_Entry_Size /= 0 then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_Push_Promise =>
            if Header.Stream = Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Header.Length < Push_Promise_Min_Size then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_Ping =>
            if Header.Stream /= Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Header.Length /= Ping_Payload_Size then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_GoAway =>
            if Header.Stream /= Connection_Stream_ID then
               return Make_Connection_Error (Err_Protocol_Error);
            elsif Header.Length < GoAway_Min_Size then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when Frame_Window_Update =>
            if Header.Length /= Window_Update_Payload_Size then
               return Make_Connection_Error (Err_Frame_Size_Error);
            end if;
            return Status_OK;

         when others =>
            --  RFC 9113 Section 4.1 & 5.5: Unknown frame types are permitted
            --  (discarded at the connection layer outside field blocks).
            return Status_OK;
      end case;
   end Validate_Frame_Header;

   procedure Decode_Data_Payload
     (Flags   : Frame_Flags;
      Payload : Octet_Array;
      Data    : out Payload_Slice;
      Pad_Len : out Octet;
      Status  : out Protocol_Status)
   is
   begin
      Data    := (Offset => 0, Length => 0);
      Pad_Len := 0;

      if Has_Flag (Flags, Flag_Padded) then
         if Payload'Length = 0 then
            Status := Make_Connection_Error (Err_Frame_Size_Error);
            return;
         end if;

         Pad_Len := Payload (Payload'First);
         if Natural (Pad_Len) >= Payload'Length then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;

         Data :=
           (Offset => 1,
            Length => UInt24 (Payload'Length - 1 - Natural (Pad_Len)));
         Status := Status_OK;
      else
         Data   := (Offset => 0, Length => UInt24 (Payload'Length));
         Status := Status_OK;
      end if;
   end Decode_Data_Payload;

   function Decode_Priority (Input : Octet_Array) return Priority_Spec is
      Base : constant Octet_Index := Input'First;
   begin
      return
        (Exclusive  => (Input (Base) and 16#80#) /= 0,
         Dependency => Decode_UInt31 (Input, 0),
         Weight     => Input (Base + 4));
   end Decode_Priority;

   procedure Encode_Priority
     (Spec   : Priority_Spec;
      Output : out Octet_Array)
   is
      Base : constant Octet_Index := Output'First;
   begin
      Output := [others => 0];
      Encode_UInt31 (Spec.Dependency, Output, 0);
      if Spec.Exclusive then
         Output (Base) := Output (Base) or 16#80#;
      end if;
      Output (Base + 4) := Spec.Weight;
   end Encode_Priority;

   procedure Decode_Headers_Payload
     (Flags        : Frame_Flags;
      Payload      : Octet_Array;
      Has_Priority : out Boolean;
      Priority     : out Priority_Spec;
      Fragment     : out Payload_Slice;
      Pad_Len      : out Octet;
      Status       : out Protocol_Status)
   is
      Offset  : Natural := 0;
      Is_Pad  : constant Boolean := Has_Flag (Flags, Flag_Padded);
      Is_Prio : constant Boolean := Has_Flag (Flags, Flag_Priority);
   begin
      Has_Priority := Is_Prio;
      Priority     := (Exclusive => False, Dependency => 0, Weight => 0);
      Fragment     := (Offset => 0, Length => 0);
      Pad_Len      := 0;

      if Is_Pad then
         if Payload'Length = 0 then
            Status := Make_Connection_Error (Err_Frame_Size_Error);
            return;
         end if;
         Pad_Len := Payload (Payload'First);
         if Natural (Pad_Len) >= Payload'Length then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
         Offset := 1;
      end if;

      if Is_Prio then
         if Payload'Length - Offset < Priority_Payload_Size then
            Status := Make_Connection_Error (Err_Frame_Size_Error);
            return;
         end if;
         Priority :=
           Decode_Priority
             (Payload
                (Payload'First + Offset ..
                   Payload'First + Offset + Priority_Payload_Size - 1));
         Offset := Offset + Priority_Payload_Size;
      end if;

      if Offset + Natural (Pad_Len) > Payload'Length then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Fragment :=
        (Offset => UInt24 (Offset),
         Length => UInt24 (Payload'Length - Offset - Natural (Pad_Len)));
      Status := Status_OK;
   end Decode_Headers_Payload;

   function Decode_RST_Stream (Input : Octet_Array) return Error_Code is
   begin
      return Decode_UInt32 (Input, 0);
   end Decode_RST_Stream;

   procedure Encode_RST_Stream
     (Code   : Error_Code;
      Output : out Octet_Array)
   is
   begin
      Output := [others => 0];
      Encode_UInt32 (Code, Output, 0);
   end Encode_RST_Stream;

   function Decode_Setting (Input : Octet_Array) return Setting_Entry is
      Base : constant Octet_Index := Input'First;
      ID   : constant Setting_ID :=
        Interfaces.Shift_Left (UInt16 (Input (Base)), 8)
        or UInt16 (Input (Base + 1));
   begin
      return (ID => ID, Value => Decode_UInt32 (Input, 2));
   end Decode_Setting;

   procedure Encode_Setting
     (Entry_Item : Setting_Entry;
      Output     : out Octet_Array)
   is
      Base : constant Octet_Index := Output'First;
   begin
      Output := [others => 0];
      Output (Base) :=
        Octet (Interfaces.Shift_Right (Entry_Item.ID, 8) and 16#FF#);
      Output (Base + 1) := Octet (Entry_Item.ID and 16#FF#);
      Encode_UInt32 (Entry_Item.Value, Output, 2);
   end Encode_Setting;

   procedure Decode_Push_Promise_Payload
     (Flags           : Frame_Flags;
      Payload         : Octet_Array;
      Promised_Stream : out Stream_ID;
      Fragment        : out Payload_Slice;
      Pad_Len         : out Octet;
      Status          : out Protocol_Status)
   is
      Offset : Natural := 0;
      Is_Pad : constant Boolean := Has_Flag (Flags, Flag_Padded);
   begin
      Promised_Stream := Connection_Stream_ID;
      Fragment        := (Offset => 0, Length => 0);
      Pad_Len         := 0;

      if Is_Pad then
         if Payload'Length = 0 then
            Status := Make_Connection_Error (Err_Frame_Size_Error);
            return;
         end if;
         Pad_Len := Payload (Payload'First);
         if Natural (Pad_Len) >= Payload'Length then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
         Offset := 1;
      end if;

      if Payload'Length - Offset < Push_Promise_Min_Size then
         Status := Make_Connection_Error (Err_Frame_Size_Error);
         return;
      end if;

      Promised_Stream := Decode_UInt31 (Payload, Offset);
      Offset := Offset + Push_Promise_Min_Size;

      if Offset + Natural (Pad_Len) > Payload'Length then
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Fragment :=
        (Offset => UInt24 (Offset),
         Length => UInt24 (Payload'Length - Offset - Natural (Pad_Len)));
      Status := Status_OK;
   end Decode_Push_Promise_Payload;

   procedure Encode_Push_Promise_Prefix
     (Promised_Stream : Non_Zero_Stream_ID;
      Output          : out Octet_Array)
   is
   begin
      Output := [others => 0];
      Encode_UInt31 (Promised_Stream, Output, 0);
   end Encode_Push_Promise_Prefix;

   function Decode_Ping (Input : Octet_Array) return Ping_Data is
      Result : Ping_Data := [others => 0];
   begin
      for I in Ping_Data'Range loop
         Result (I) := Input (Input'First + I);
         pragma Loop_Invariant
           (for all J in 0 .. I => Result (J) = Input (Input'First + J));
      end loop;
      return Result;
   end Decode_Ping;

   procedure Encode_Ping
     (Data   : Ping_Data;
      Output : out Octet_Array)
   is
   begin
      Output := [others => 0];
      for I in Ping_Data'Range loop
         Output (Output'First + I) := Data (I);
         pragma Loop_Invariant
           (for all J in 0 .. I => Output (Output'First + J) = Data (J));
      end loop;
   end Encode_Ping;

   procedure Decode_GoAway_Payload
     (Payload : Octet_Array;
      Info    : out GoAway_Info;
      Status  : out Protocol_Status)
   is
   begin
      Info :=
        (Last_Stream => Connection_Stream_ID,
         Error       => Err_No_Error,
         Debug_Data  => (Offset => 0, Length => 0));

      if Payload'Length < GoAway_Min_Size then
         Status := Make_Connection_Error (Err_Frame_Size_Error);
         return;
      end if;

      Info :=
        (Last_Stream => Decode_UInt31 (Payload, 0),
         Error       => Decode_UInt32 (Payload, 4),
         Debug_Data  =>
           (Offset => GoAway_Min_Size,
            Length => UInt24 (Payload'Length - GoAway_Min_Size)));
      Status := Status_OK;
   end Decode_GoAway_Payload;

   procedure Encode_GoAway_Prefix
     (Last_Stream : Stream_ID;
      Error       : Error_Code;
      Output      : out Octet_Array)
   is
   begin
      Output := [others => 0];
      Encode_UInt31 (Last_Stream, Output, 0);
      Encode_UInt32 (Error, Output, 4);
   end Encode_GoAway_Prefix;

   procedure Decode_Window_Update
     (Stream    : Stream_ID;
      Payload   : Octet_Array;
      Increment : out Window_Increment;
      Status    : out Protocol_Status)
   is
      Raw : constant UInt31 := Decode_UInt31 (Payload, 0);
   begin
      if Raw = 0 then
         Increment := 1;
         if Stream = Connection_Stream_ID then
            Status := Make_Connection_Error (Err_Protocol_Error);
         else
            Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         end if;
      else
         Increment := Raw;
         Status    := Status_OK;
      end if;
   end Decode_Window_Update;

   procedure Encode_Window_Update
     (Increment : Window_Increment;
      Output    : out Octet_Array)
   is
   begin
      Output := [others => 0];
      Encode_UInt31 (Increment, Output, 0);
   end Encode_Window_Update;

end HTTP2.Frames;
