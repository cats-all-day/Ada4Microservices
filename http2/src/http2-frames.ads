--  RFC 9113 Sections 4 and 6: HTTP/2 binary frame header and payload codecs.

with Interfaces;
with HTTP2.Types; use HTTP2.Types;

package HTTP2.Frames
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;

   --  RFC 9113 Section 4.1: 9-octet HTTP/2 frame header.
   type Frame_Header is record
      Length     : UInt24          := 0;
      Frame_Type : Frame_Type_Code := Frame_Data;
      Flags      : Frame_Flags     := Flag_None;
      Stream     : Stream_ID       := Connection_Stream_ID;
   end record;

   --  Zero-copy slice relative to the start of a frame payload buffer.
   type Payload_Slice is record
      Offset : UInt24 := 0;
      Length : UInt24 := 0;
   end record;

   --  RFC 9113 Section 6.2 & 6.3: Deprecated priority fields (5 octets).
   Priority_Payload_Size : constant := 5;
   type Priority_Spec is record
      Exclusive  : Boolean   := False;
      Dependency : Stream_ID := Connection_Stream_ID;
      Weight     : Octet     := 0;
   end record;

   --  RFC 9113 Section 6.4: RST_STREAM payload (4 octets).
   RST_Stream_Payload_Size : constant := 4;

   --  RFC 9113 Section 6.5.1: Single SETTINGS entry (6 octets).
   Setting_Entry_Size : constant := 6;
   type Setting_Entry is record
      ID    : Setting_ID := 0;
      Value : UInt32     := 0;
   end record;

   --  RFC 9113 Section 6.6: PUSH_PROMISE fixed field (4 octets).
   Push_Promise_Min_Size : constant := 4;

   --  RFC 9113 Section 6.7: PING opaque data (8 octets).
   Ping_Payload_Size : constant := 8;
   subtype Ping_Data is Octet_Array (0 .. Ping_Payload_Size - 1);

   --  RFC 9113 Section 6.8: GOAWAY fixed prefix (8 octets).
   GoAway_Min_Size : constant := 8;
   type GoAway_Info is record
      Last_Stream : Stream_ID     := Connection_Stream_ID;
      Error       : Error_Code    := Err_No_Error;
      Debug_Data  : Payload_Slice := (Offset => 0, Length => 0);
   end record;

   --  RFC 9113 Section 6.9: WINDOW_UPDATE payload (4 octets).
   Window_Update_Payload_Size : constant := 4;

   --  Frame header codec (RFC 9113 Section 4.1).
   function Decode_Header (Input : Octet_Array) return Frame_Header
     with Pre  => Input'Length >= Frame_Header_Size,
          Post =>
            Decode_Header'Result.Length =
              UInt24 (Input (Input'First)) * 65_536
              + UInt24 (Input (Input'First + 1)) * 256
              + UInt24 (Input (Input'First + 2))
            and then Decode_Header'Result.Frame_Type =
              Input (Input'First + 3)
            and then Decode_Header'Result.Flags =
              Input (Input'First + 4)
            and then Decode_Header'Result.Stream =
              Stream_ID (Input (Input'First + 5) and 16#7F#) * 16_777_216
              + Stream_ID (Input (Input'First + 6)) * 65_536
              + Stream_ID (Input (Input'First + 7)) * 256
              + Stream_ID (Input (Input'First + 8));

   procedure Encode_Header
     (Header : Frame_Header;
      Output : out Octet_Array)
     with Pre  => Output'Length >= Frame_Header_Size,
          Post =>
            (Output (Output'First + 5) and 16#80#) = 0
            and then Decode_Header (Output) =
              (Length     => Header.Length,
               Frame_Type => Header.Frame_Type,
               Flags      => Sanitize_Flags (Header.Frame_Type, Header.Flags),
               Stream     => Header.Stream);

   --  RFC 9113 Section 4.2 & Section 6: Validate frame header size, flags,
   --  and stream-ID constraints with exact connection vs stream error scope.
   function Validate_Frame_Header
     (Header   : Frame_Header;
      Max_Size : Max_Frame_Size) return Protocol_Status
     with Contract_Cases =>
       ((Header.Length > Max_Size
         and then ((Header.Frame_Type in Frame_Headers | Frame_Push_Promise
                      | Frame_Continuation | Frame_Settings)
                   or else Header.Stream = Connection_Stream_ID)) =>
          Validate_Frame_Header'Result =
            Make_Connection_Error (Err_Frame_Size_Error),
        (Header.Length > Max_Size
         and then (Header.Frame_Type not in Frame_Headers | Frame_Push_Promise
                     | Frame_Continuation | Frame_Settings)
         and then Header.Stream /= Connection_Stream_ID) =>
          Validate_Frame_Header'Result =
            Make_Stream_Error (Header.Stream, Err_Frame_Size_Error),
        Header.Length <= Max_Size =>
          Validate_Frame_Header'Result.Scope = No_Error
          or else Validate_Frame_Header'Result.Scope = Connection_Error
          or else (Validate_Frame_Header'Result.Scope = Stream_Error
                   and then Header.Frame_Type = Frame_Priority
                   and then Header.Stream /= Connection_Stream_ID
                   and then Validate_Frame_Header'Result.Stream_Err_Code =
                     Err_Frame_Size_Error)),
          Post =>
            (if Is_OK (Validate_Frame_Header'Result) then
               Header.Length <= Max_Size
               and then
                 (if Header.Frame_Type in Frame_Data | Frame_Headers
                       | Frame_Priority | Frame_RST_Stream
                       | Frame_Push_Promise | Frame_Continuation
                  then Header.Stream /= Connection_Stream_ID)
               and then
                 (if Header.Frame_Type in Frame_Settings | Frame_Ping
                       | Frame_GoAway
                  then Header.Stream = Connection_Stream_ID)
               and then
                 (if Header.Frame_Type = Frame_Ping then
                    Header.Length = Ping_Payload_Size)
               and then
                 (if Header.Frame_Type = Frame_Window_Update then
                    Header.Length = Window_Update_Payload_Size)
               and then
                 (if Header.Frame_Type = Frame_RST_Stream then
                    Header.Length = RST_Stream_Payload_Size)
               and then
                 (if Header.Frame_Type = Frame_Priority then
                    Header.Length = Priority_Payload_Size)
               and then
                 (if Header.Frame_Type = Frame_GoAway then
                    Header.Length >= GoAway_Min_Size)
               and then
                 (if Header.Frame_Type = Frame_Push_Promise then
                    Header.Length >= Push_Promise_Min_Size)
               and then
                 (if Header.Frame_Type = Frame_Settings then
                    Header.Length mod Setting_Entry_Size = 0));

   --  RFC 9113 Section 6.1: DATA frame payload unwrapping.
   procedure Decode_Data_Payload
     (Flags   : Frame_Flags;
      Payload : Octet_Array;
      Data    : out Payload_Slice;
      Pad_Len : out Octet;
      Status  : out Protocol_Status)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size),
          Post =>
            (if Is_OK (Status) then
               Natural (Data.Offset) + Natural (Data.Length) <= Payload'Length
               and then (if Has_Flag (Flags, Flag_Padded) then
                           Payload'Length >= 1
                           and then Natural (Pad_Len) < Payload'Length
                           and then Data.Offset = 1
                           and then Natural (Data.Length) =
                             Payload'Length - 1 - Natural (Pad_Len)
                         else
                           Pad_Len = 0
                           and then Data.Offset = 0
                           and then Natural (Data.Length) = Payload'Length)
             else
               Status.Scope = Connection_Error);

   --  RFC 9113 Section 6.2 & 6.3: PRIORITY 5-octet codec.
   function Decode_Priority (Input : Octet_Array) return Priority_Spec
     with Pre  => Input'Length >= Priority_Payload_Size,
          Post =>
            Decode_Priority'Result.Exclusive =
              ((Input (Input'First) and 16#80#) /= 0)
            and then Decode_Priority'Result.Dependency =
              Stream_ID (Input (Input'First) and 16#7F#) * 16_777_216
              + Stream_ID (Input (Input'First + 1)) * 65_536
              + Stream_ID (Input (Input'First + 2)) * 256
              + Stream_ID (Input (Input'First + 3))
            and then Decode_Priority'Result.Weight =
              Input (Input'First + 4);

   procedure Encode_Priority
     (Spec   : Priority_Spec;
      Output : out Octet_Array)
     with Pre  => Output'Length >= Priority_Payload_Size,
          Post => Decode_Priority (Output) = Spec;

   --  RFC 9113 Section 6.2: HEADERS frame payload unwrapping.
   procedure Decode_Headers_Payload
     (Flags        : Frame_Flags;
      Payload      : Octet_Array;
      Has_Priority : out Boolean;
      Priority     : out Priority_Spec;
      Fragment     : out Payload_Slice;
      Pad_Len      : out Octet;
      Status       : out Protocol_Status)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size),
          Post =>
            (if Is_OK (Status) then
               Has_Priority = Has_Flag (Flags, Flag_Priority)
               and then Natural (Fragment.Offset) + Natural (Fragment.Length)
                 <= Payload'Length
               and then (if Has_Flag (Flags, Flag_Padded) then
                           Natural (Pad_Len) < Payload'Length
                         else
                           Pad_Len = 0)
             else
               Status.Scope = Connection_Error);

   --  RFC 9113 Section 6.4: RST_STREAM 4-octet codec.
   function Decode_RST_Stream (Input : Octet_Array) return Error_Code
     with Pre  => Input'Length >= RST_Stream_Payload_Size,
          Post =>
            Decode_RST_Stream'Result =
              (Interfaces.Shift_Left (UInt32 (Input (Input'First)), 24)
               or Interfaces.Shift_Left
                    (UInt32 (Input (Input'First + 1)), 16)
               or Interfaces.Shift_Left (UInt32 (Input (Input'First + 2)), 8)
               or UInt32 (Input (Input'First + 3)));

   procedure Encode_RST_Stream
     (Code   : Error_Code;
      Output : out Octet_Array)
     with Pre  => Output'Length >= RST_Stream_Payload_Size,
          Post => Decode_RST_Stream (Output) = Code;

   --  RFC 9113 Section 6.5.1: SETTINGS 6-octet entry codec.
   function Decode_Setting (Input : Octet_Array) return Setting_Entry
     with Pre  => Input'Length >= Setting_Entry_Size,
          Post =>
            Decode_Setting'Result.ID =
              (Interfaces.Shift_Left (UInt16 (Input (Input'First)), 8)
               or UInt16 (Input (Input'First + 1)))
            and then Decode_Setting'Result.Value =
              (Interfaces.Shift_Left (UInt32 (Input (Input'First + 2)), 24)
               or Interfaces.Shift_Left
                    (UInt32 (Input (Input'First + 3)), 16)
               or Interfaces.Shift_Left (UInt32 (Input (Input'First + 4)), 8)
               or UInt32 (Input (Input'First + 5)));

   procedure Encode_Setting
     (Entry_Item : Setting_Entry;
      Output     : out Octet_Array)
     with Pre  => Output'Length >= Setting_Entry_Size,
          Post => Decode_Setting (Output) = Entry_Item;

   --  RFC 9113 Section 6.6: PUSH_PROMISE payload unwrapping & prefix encoding.
   procedure Decode_Push_Promise_Payload
     (Flags           : Frame_Flags;
      Payload         : Octet_Array;
      Promised_Stream : out Stream_ID;
      Fragment        : out Payload_Slice;
      Pad_Len         : out Octet;
      Status          : out Protocol_Status)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size),
          Post =>
            (if Is_OK (Status) then
               Natural (Fragment.Offset) + Natural (Fragment.Length)
                 <= Payload'Length
               and then (if Has_Flag (Flags, Flag_Padded) then
                           Natural (Pad_Len) < Payload'Length
                         else
                           Pad_Len = 0)
             else
               Status.Scope = Connection_Error);

   procedure Encode_Push_Promise_Prefix
     (Promised_Stream : Non_Zero_Stream_ID;
      Output          : out Octet_Array)
     with Pre  => Output'Length >= Push_Promise_Min_Size,
          Post =>
            (Output (Output'First) and 16#80#) = 0
            and then
              Stream_ID (Output (Output'First) and 16#7F#) * 16_777_216
              + Stream_ID (Output (Output'First + 1)) * 65_536
              + Stream_ID (Output (Output'First + 2)) * 256
              + Stream_ID (Output (Output'First + 3)) = Promised_Stream;

   --  RFC 9113 Section 6.7: PING 8-octet opaque payload codec.
   function Decode_Ping (Input : Octet_Array) return Ping_Data
     with Pre  => Input'Length >= Ping_Payload_Size,
          Post =>
            (for all I in Ping_Data'Range =>
               Decode_Ping'Result (I) = Input (Input'First + I));

   procedure Encode_Ping
     (Data   : Ping_Data;
      Output : out Octet_Array)
     with Pre  => Output'Length >= Ping_Payload_Size,
          Post => Decode_Ping (Output) = Data;

   --  RFC 9113 Section 6.8: GOAWAY payload codec.
   procedure Decode_GoAway_Payload
     (Payload : Octet_Array;
      Info    : out GoAway_Info;
      Status  : out Protocol_Status)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size),
          Post =>
            (if Payload'Length < GoAway_Min_Size then
               Status = Make_Connection_Error (Err_Frame_Size_Error)
             else
               Is_OK (Status)
               and then Info.Debug_Data.Offset = GoAway_Min_Size
               and then Natural (Info.Debug_Data.Length) =
                 Payload'Length - GoAway_Min_Size);

   procedure Encode_GoAway_Prefix
     (Last_Stream : Stream_ID;
      Error       : Error_Code;
      Output      : out Octet_Array)
     with Pre  => Output'Length >= GoAway_Min_Size,
          Post =>
            (Output (Output'First) and 16#80#) = 0
            and then
              Stream_ID (Output (Output'First) and 16#7F#) * 16_777_216
              + Stream_ID (Output (Output'First + 1)) * 65_536
              + Stream_ID (Output (Output'First + 2)) * 256
              + Stream_ID (Output (Output'First + 3)) = Last_Stream
            and then
              (Interfaces.Shift_Left (UInt32 (Output (Output'First + 4)), 24)
               or Interfaces.Shift_Left
                    (UInt32 (Output (Output'First + 5)), 16)
               or Interfaces.Shift_Left (UInt32 (Output (Output'First + 6)), 8)
               or UInt32 (Output (Output'First + 7))) = Error;

   --  RFC 9113 Section 6.9: WINDOW_UPDATE 4-octet codec.
   procedure Decode_Window_Update
     (Stream    : Stream_ID;
      Payload   : Octet_Array;
      Increment : out Window_Increment;
      Status    : out Protocol_Status)
     with Pre  => Payload'Length = Window_Update_Payload_Size,
          Post =>
            (if Is_OK (Status) then
               UInt31 (Increment) =
                 UInt31 (Payload (Payload'First) and 16#7F#) * 16_777_216
                 + UInt31 (Payload (Payload'First + 1)) * 65_536
                 + UInt31 (Payload (Payload'First + 2)) * 256
                 + UInt31 (Payload (Payload'First + 3))
             elsif Stream = Connection_Stream_ID then
               Status = Make_Connection_Error (Err_Protocol_Error)
             else
               Status = Make_Stream_Error (Stream, Err_Protocol_Error));

   procedure Encode_Window_Update
     (Increment : Window_Increment;
      Output    : out Octet_Array)
     with Pre  => Output'Length >= Window_Update_Payload_Size,
          Post =>
            (Output (Output'First) and 16#80#) = 0
            and then
              UInt31 (Output (Output'First) and 16#7F#) * 16_777_216
              + UInt31 (Output (Output'First + 1)) * 65_536
              + UInt31 (Output (Output'First + 2)) * 256
              + UInt31 (Output (Output'First + 3)) =
                UInt31 (Increment);

end HTTP2.Frames;
