--  Sans-I/O PostgreSQL Wire Protocol v3.2 frame inspection, severity checks,
--  and pooler synthetic response encoders built on PG_Wire.

with Interfaces;
with PG_Wire.Types;   use PG_Wire.Types;
with PG_Wire.Codec;   use PG_Wire.Codec;
with PG_Wire.Backend; use PG_Wire.Backend;

package PG_Pooler.Wire
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   type Frontend_Message_Kind is
     (FMsg_Unknown,
      FMsg_Query,
      FMsg_Parse,
      FMsg_Bind,
      FMsg_Describe,
      FMsg_Execute,
      FMsg_Close,
      FMsg_Flush,
      FMsg_Sync,
      FMsg_Function_Call,
      FMsg_Copy_Data,
      FMsg_Copy_Done,
      FMsg_Copy_Fail,
      FMsg_Terminate);

   function Classify_Frontend_Tag (Tag : Octet) return Frontend_Message_Kind;

   procedure Inspect_Frontend_Frame
     (Data   : Octet_Array;
      Kind   : out Frontend_Message_Kind;
      Header : out Message_Header;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Kind /= FMsg_Unknown
          and then Header.Wire_Length >= 4
          and then Header.Payload_Length <= Max_Frame_Payload
          and then Header.Total_Size = 5 + Header.Payload_Length
          and then Data'Length >= Header.Total_Size);

   procedure Inspect_Backend_Frame
     (Data   : Octet_Array;
      Kind   : out Backend_Message_Kind;
      Header : out Message_Header;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Kind /= Msg_Unknown
          and then Header.Wire_Length >= 4
          and then Header.Payload_Length <= Max_Frame_Payload
          and then Header.Total_Size = 5 + Header.Payload_Length
          and then Data'Length >= Header.Total_Size);

   function Is_Fatal_Error_Fields
     (Payload : Octet_Array;
      Fields  : Error_Notice_Fields) return Boolean
     with Pre => All_Error_Spans_In_Bounds (Fields, Payload);

   procedure Check_Fatal_Error_Response
     (Payload  : Octet_Array;
      Is_Fatal : out Boolean;
      Status   : out Wire_Status)
     with Post => (if not Is_OK (Status) then not Is_Fatal);

   procedure Encode_Backend_Key_Data
     (Key     : Cancel_Key;
      Version : Protocol_Version;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Is_Supported_Version (Version)
          and then Is_Valid_Cancel_Key (Key, Version)
          and then Last = 9 + Key.Key_Length
          and then Output'Length >= Last
          and then Output (Output'First) = Backend_Tag_Backend_Key_Data
          and then Decode_Int32 (Output, Output'First + 1) =
                   Int32 (8 + Key.Key_Length)
          and then Decode_Int32 (Output, Output'First + 5) =
                   Key.Backend_PID
        else
          Last = 0);

   procedure Encode_Error_And_Ready
     (SQLSTATE : Octet_Array;
      Message  : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          SQLSTATE'Length = 5
          and then Last = 35 + Message'Length
          and then Last <= Output'Length
          and then Output (Output'First) = Backend_Tag_Error_Response
          and then Output (Output'First + Last - 6) =
                   Backend_Tag_Ready_For_Query
          and then Decode_Int32 (Output, Output'First + Last - 5) = 5
          and then Output (Output'First + Last - 1) = To_Wire (Tx_Idle)
        else
          Last = 0);

end PG_Pooler.Wire;
