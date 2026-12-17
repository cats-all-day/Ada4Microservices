--  Core RFC 9113 HTTP/2 scalar types, constants, identifiers, and error types.

with Interfaces;

package HTTP2.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   --  RFC 9113 Section 2.2: Unsigned network-byte-order primitives.
   subtype Octet is Interfaces.Unsigned_8;
   subtype UInt16 is Interfaces.Unsigned_16;
   subtype UInt32 is Interfaces.Unsigned_32;

   type UInt24 is range 0 .. 2**24 - 1;
   type UInt31 is range 0 .. 2**31 - 1;

   --  Bounded index space covering any valid HTTP/2 frame buffer plus
   --  headroom while guaranteeing freedom from 32-bit index arithmetic
   --  overflow in SPARK proofs.
   Max_Buffer_Index : constant := 2**25;
   subtype Octet_Index is Natural range 0 .. Max_Buffer_Index;
   type Octet_Array is array (Octet_Index range <>) of Octet;

   --  RFC 9113 Section 5.1.1: Stream Identifiers (31-bit unsigned).
   subtype Stream_ID is UInt31;
   Connection_Stream_ID : constant Stream_ID := 0;
   subtype Non_Zero_Stream_ID is Stream_ID range 1 .. Stream_ID'Last;

   type Endpoint_Role is (Client, Server);

   function Is_Client_Stream_ID (ID : Stream_ID) return Boolean is
     (ID /= Connection_Stream_ID and then ID mod 2 = 1);

   function Is_Server_Stream_ID (ID : Stream_ID) return Boolean is
     (ID /= Connection_Stream_ID and then ID mod 2 = 0);

   function Is_Local_Initiated
     (Role : Endpoint_Role;
      ID   : Stream_ID) return Boolean
   is (case Role is
         when Client => Is_Client_Stream_ID (ID),
         when Server => Is_Server_Stream_ID (ID));

   function Is_Peer_Initiated
     (Role : Endpoint_Role;
      ID   : Stream_ID) return Boolean
   is (case Role is
         when Client => Is_Server_Stream_ID (ID),
         when Server => Is_Client_Stream_ID (ID));

   --  RFC 9113 Section 3.1: ALPN protocol identifier "h2".
   ALPN_H2 : constant Octet_Array (0 .. 1) := [16#68#, 16#32#];

   --  RFC 9113 Section 3.4: Client connection preface (24 octets):
   --  "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
   Client_Preface_Length : constant := 24;
   Client_Connection_Preface : constant Octet_Array (0 .. 23) :=
     [16#50#, 16#52#, 16#49#, 16#20#, 16#2A#, 16#20#,
      16#48#, 16#54#, 16#54#, 16#50#, 16#2F#, 16#32#,
      16#2E#, 16#30#, 16#0D#, 16#0A#, 16#0D#, 16#0A#,
      16#53#, 16#4D#, 16#0D#, 16#0A#, 16#0D#, 16#0A#];

   function Matches_Client_Preface (Data : Octet_Array) return Boolean
     with Post =>
       Matches_Client_Preface'Result =
         (Data'Length >= Client_Preface_Length
          and then
            (for all I in 0 .. Client_Preface_Length - 1 =>
               Data (Data'First + I) = Client_Connection_Preface (I)));

   --  RFC 9113 Section 4.1 & 4.2: Frame header & payload size bounds.
   Frame_Header_Size  : constant := 9;
   Min_Max_Frame_Size : constant UInt24 := 16_384;
   Max_Max_Frame_Size : constant UInt24 := 16_777_215;

   subtype Max_Frame_Size is
     UInt24 range Min_Max_Frame_Size .. Max_Max_Frame_Size;

   --  RFC 9113 Section 6: Defined 8-bit frame type codes.
   subtype Frame_Type_Code is Octet;

   Frame_Data          : constant Frame_Type_Code := 16#00#;
   Frame_Headers       : constant Frame_Type_Code := 16#01#;
   Frame_Priority      : constant Frame_Type_Code := 16#02#;
   Frame_RST_Stream    : constant Frame_Type_Code := 16#03#;
   Frame_Settings      : constant Frame_Type_Code := 16#04#;
   Frame_Push_Promise  : constant Frame_Type_Code := 16#05#;
   Frame_Ping          : constant Frame_Type_Code := 16#06#;
   Frame_GoAway        : constant Frame_Type_Code := 16#07#;
   Frame_Window_Update : constant Frame_Type_Code := 16#08#;
   Frame_Continuation  : constant Frame_Type_Code := 16#09#;

   function Is_Known_Frame_Type (T : Frame_Type_Code) return Boolean is
     (T <= Frame_Continuation);

   --  RFC 9113 Section 6: Frame flags.
   subtype Frame_Flags is Octet;

   Flag_None        : constant Frame_Flags := 16#00#;
   Flag_End_Stream  : constant Frame_Flags := 16#01#;
   Flag_Ack         : constant Frame_Flags := 16#01#;
   Flag_End_Headers : constant Frame_Flags := 16#04#;
   Flag_Padded      : constant Frame_Flags := 16#08#;
   Flag_Priority    : constant Frame_Flags := 16#20#;

   function Has_Flag
     (Flags : Frame_Flags;
      Mask  : Frame_Flags) return Boolean
   is ((Flags and Mask) = Mask);

   --  Bitmask of flags defined by RFC 9113 for a given frame type.
   --  RFC 9113 Section 4.1: Unused flags MUST be left unset (0x00) on send
   --  and MUST be ignored on receipt.
   function Defined_Flags_Mask
     (Frame_Type : Frame_Type_Code) return Frame_Flags
     with Contract_Cases =>
       (Frame_Type = Frame_Data =>
          Defined_Flags_Mask'Result = (Flag_End_Stream or Flag_Padded),
        Frame_Type = Frame_Headers =>
          Defined_Flags_Mask'Result =
            (Flag_End_Stream or Flag_End_Headers or Flag_Padded
             or Flag_Priority),
        Frame_Type = Frame_Settings or else Frame_Type = Frame_Ping =>
          Defined_Flags_Mask'Result = Flag_Ack,
        Frame_Type = Frame_Push_Promise =>
          Defined_Flags_Mask'Result = (Flag_End_Headers or Flag_Padded),
        Frame_Type = Frame_Continuation =>
          Defined_Flags_Mask'Result = Flag_End_Headers,
        others =>
          Defined_Flags_Mask'Result = Flag_None);

   function Sanitize_Flags
     (Frame_Type : Frame_Type_Code;
      Flags      : Frame_Flags) return Frame_Flags
   is (Flags and Defined_Flags_Mask (Frame_Type));

   --  RFC 9113 Section 6.5.2: Defined setting identifiers and defaults.
   subtype Setting_ID is UInt16;

   Settings_Header_Table_Size      : constant Setting_ID := 16#0001#;
   Settings_Enable_Push            : constant Setting_ID := 16#0002#;
   Settings_Max_Concurrent_Streams : constant Setting_ID := 16#0003#;
   Settings_Initial_Window_Size    : constant Setting_ID := 16#0004#;
   Settings_Max_Frame_Size         : constant Setting_ID := 16#0005#;
   Settings_Max_Header_List_Size   : constant Setting_ID := 16#0006#;

   Default_Header_Table_Size   : constant UInt32 := 4_096;
   Default_Initial_Window_Size : constant UInt31 := 65_535;
   Default_Max_Frame_Size      : constant Max_Frame_Size := Min_Max_Frame_Size;

   --  RFC 9113 Section 5.2.1 & 6.9: Flow-control window types.
   --  Stream windows can become negative when SETTINGS_INITIAL_WINDOW_SIZE
   --  is reduced below bytes already consumed (Section 6.9.2).
   Max_Window_Size : constant := 2**31 - 1;
   Min_Window_Size : constant := -(2**31 - 1);

   type Window_Size is range Min_Window_Size .. Max_Window_Size;
   subtype Non_Negative_Window_Size is Window_Size range 0 .. Max_Window_Size;
   subtype Window_Increment is UInt31 range 1 .. Max_Window_Size;

   --  RFC 9113 Section 7: 32-bit error codes.
   subtype Error_Code is UInt32;

   Err_No_Error            : constant Error_Code := 16#00#;
   Err_Protocol_Error      : constant Error_Code := 16#01#;
   Err_Internal_Error      : constant Error_Code := 16#02#;
   Err_Flow_Control_Error  : constant Error_Code := 16#03#;
   Err_Settings_Timeout    : constant Error_Code := 16#04#;
   Err_Stream_Closed       : constant Error_Code := 16#05#;
   Err_Frame_Size_Error    : constant Error_Code := 16#06#;
   Err_Refused_Stream      : constant Error_Code := 16#07#;
   Err_Cancel              : constant Error_Code := 16#08#;
   Err_Compression_Error   : constant Error_Code := 16#09#;
   Err_Connect_Error       : constant Error_Code := 16#0A#;
   Err_Enhance_Your_Calm   : constant Error_Code := 16#0B#;
   Err_Inadequate_Security : constant Error_Code := 16#0C#;
   Err_HTTP_1_1_Required   : constant Error_Code := 16#0D#;

   --  RFC 9113 Section 5.4: Distinction between no error, stream error, and
   --  connection error.
   type Error_Scope is (No_Error, Stream_Error, Connection_Error);

   type Protocol_Status is record
      Scope           : Error_Scope := No_Error;
      Stream_Err_ID   : Non_Zero_Stream_ID := 1;
      Stream_Err_Code : Error_Code := Err_No_Error;
      Conn_Err_Code   : Error_Code := Err_No_Error;
   end record;

   Status_OK : constant Protocol_Status :=
     (Scope           => No_Error,
      Stream_Err_ID   => 1,
      Stream_Err_Code => Err_No_Error,
      Conn_Err_Code   => Err_No_Error);

   function Make_Stream_Error
     (Stream : Non_Zero_Stream_ID;
      Code   : Error_Code) return Protocol_Status
   is (Scope           => Stream_Error,
       Stream_Err_ID   => Stream,
       Stream_Err_Code => Code,
       Conn_Err_Code   => Err_No_Error);

   function Make_Connection_Error
     (Code : Error_Code) return Protocol_Status
   is (Scope           => Connection_Error,
       Stream_Err_ID   => 1,
       Stream_Err_Code => Err_No_Error,
       Conn_Err_Code   => Code);

   function Is_OK (Status : Protocol_Status) return Boolean is
     (Status.Scope = No_Error);

end HTTP2.Types;
