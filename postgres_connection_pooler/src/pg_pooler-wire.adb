--  Implementation of PG_Pooler.Wire frame inspection and encoders.

package body PG_Pooler.Wire
  with SPARK_Mode => On
is

   function Classify_Frontend_Tag (Tag : Octet) return Frontend_Message_Kind
   is
   begin
      case Tag is
         when Frontend_Tag_Query         => return FMsg_Query;
         when Frontend_Tag_Parse         => return FMsg_Parse;
         when Frontend_Tag_Bind          => return FMsg_Bind;
         when Frontend_Tag_Describe      => return FMsg_Describe;
         when Frontend_Tag_Execute       => return FMsg_Execute;
         when Frontend_Tag_Close         => return FMsg_Close;
         when Frontend_Tag_Flush         => return FMsg_Flush;
         when Frontend_Tag_Sync          => return FMsg_Sync;
         when Frontend_Tag_Function_Call => return FMsg_Function_Call;
         when Frontend_Tag_Copy_Data     => return FMsg_Copy_Data;
         when Frontend_Tag_Copy_Done     => return FMsg_Copy_Done;
         when Frontend_Tag_Copy_Fail     => return FMsg_Copy_Fail;
         when Frontend_Tag_Terminate     => return FMsg_Terminate;
         when others                     => return FMsg_Unknown;
      end case;
   end Classify_Frontend_Tag;

   procedure Inspect_Frontend_Frame
     (Data   : Octet_Array;
      Kind   : out Frontend_Message_Kind;
      Header : out Message_Header;
      Status : out Wire_Status)
   is
   begin
      Kind := FMsg_Unknown;
      Inspect_Typed_Frame (Data, Header, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Kind := Classify_Frontend_Tag (Header.Tag);
      if Kind = FMsg_Unknown then
         Status := Make_Error (Invalid_Tag, 0);
         return;
      end if;

      if Kind in FMsg_Flush | FMsg_Sync | FMsg_Copy_Done | FMsg_Terminate
        and then Header.Payload_Length /= 0
      then
         Kind   := FMsg_Unknown;
         Status := Make_Error (Invalid_Frame_Length, 1);
         return;
      end if;

      if Kind in FMsg_Query | FMsg_Copy_Fail
        and then Header.Payload_Length = 0
      then
         Kind   := FMsg_Unknown;
         Status := Make_Error (Truncated_Message, 5);
         return;
      end if;
   end Inspect_Frontend_Frame;

   procedure Inspect_Backend_Frame
     (Data   : Octet_Array;
      Kind   : out Backend_Message_Kind;
      Header : out Message_Header;
      Status : out Wire_Status)
   is
   begin
      Kind := Msg_Unknown;
      Inspect_Typed_Frame (Data, Header, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Kind := Classify_Backend_Tag (Header.Tag);
      if Kind = Msg_Unknown then
         Status := Make_Error (Invalid_Tag, 0);
         return;
      end if;
   end Inspect_Backend_Frame;

   function Is_Fatal_Error_Fields
     (Payload : Octet_Array;
      Fields  : Error_Notice_Fields) return Boolean
   is
      Fatal_Tag : constant Octet_Array := From_String ("FATAL");
      Panic_Tag : constant Octet_Array := From_String ("PANIC");
   begin
      if Fields.Has_Severity_Unloc then
         if Span_Equals (Payload, Fields.Severity_Unloc, Fatal_Tag)
           or else Span_Equals (Payload, Fields.Severity_Unloc, Panic_Tag)
         then
            return True;
         end if;
      end if;

      if Fields.Has_Severity then
         if Span_Equals (Payload, Fields.Severity, Fatal_Tag)
           or else Span_Equals (Payload, Fields.Severity, Panic_Tag)
         then
            return True;
         end if;
      end if;

      return False;
   end Is_Fatal_Error_Fields;

   procedure Check_Fatal_Error_Response
     (Payload  : Octet_Array;
      Is_Fatal : out Boolean;
      Status   : out Wire_Status)
   is
      Fields : Error_Notice_Fields;
   begin
      Is_Fatal := False;
      Decode_Error_Or_Notice (Payload, Fields, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Is_Fatal := Is_Fatal_Error_Fields (Payload, Fields);
   end Check_Fatal_Error_Response;

   procedure Encode_Backend_Key_Data
     (Key     : Cancel_Key;
      Version : Protocol_Version;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
   is
      Pay_Len : Byte_Count;
      Base    : Byte_Index;
   begin
      if not Is_Supported_Version (Version) then
         Last   := 0;
         Status := Make_Error (Unsupported_Version);
         return;
      end if;

      if not Is_Valid_Cancel_Key (Key, Version) then
         Last   := 0;
         Status := Make_Error (Invalid_Cancel_Key_Length);
         return;
      end if;

      Pay_Len := 4 + Key.Key_Length;
      if Output'Length < 5 + Pay_Len then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Base := Output'First;
      Write_Typed_Header
        (Output         => Output,
         Offset         => Base,
         Tag            => Backend_Tag_Backend_Key_Data,
         Payload_Length => Pay_Len);
      Encode_Int32 (Output, Base + 5, Key.Backend_PID);

      for I in 1 .. Key.Key_Length loop
         Output (Base + 8 + I) := Key.Key_Bytes (I);
         pragma Loop_Invariant
           (Output (Base) = Backend_Tag_Backend_Key_Data);
         pragma Loop_Invariant
           (for all K in Base + 1 .. Base + 8 =>
              Output (K) = Output'Loop_Entry (K));
      end loop;

      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Backend_Key_Data;

   procedure Encode_Error_And_Ready
     (SQLSTATE : Octet_Array;
      Message  : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
      Error_Tag : constant Octet_Array := From_String ("ERROR");
      Pay_Len   : Byte_Count;
      Pos       : Cursor_Index;
      Next_Pos  : Cursor_Index;
      Base      : Byte_Index;
      R_Pos     : Byte_Index;
   begin
      if SQLSTATE'Length /= 5 then
         Last   := 0;
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      if Has_Embedded_Null (SQLSTATE)
        or else Has_Embedded_Null (Message)
      then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Message'Length > Max_Frame_Payload - 24 then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      Pay_Len := 24 + Message'Length;
      if Output'Length < 5 + Pay_Len + 6 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Base := Output'First;
      Write_Typed_Header
        (Output         => Output,
         Offset         => Base,
         Tag            => Backend_Tag_Error_Response,
         Payload_Length => Pay_Len);
      Pos := Base + 5;

      Output (Pos) := Err_Field_Severity;
      Encode_CString (Error_Tag, Output, Pos + 1, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Output (Pos) := Err_Field_Severity_Unloc;
      Encode_CString (Error_Tag, Output, Pos + 1, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Output (Pos) := Err_Field_Code;
      Encode_CString (SQLSTATE, Output, Pos + 1, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Output (Pos) := Err_Field_Message;
      Encode_CString (Message, Output, Pos + 1, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Output (Pos) := 0;
      R_Pos        := Pos + 1;

      Output (R_Pos) := Backend_Tag_Ready_For_Query;
      Encode_Int32 (Output, R_Pos + 1, 5);
      Output (R_Pos + 5) := To_Wire (Tx_Idle);

      Last   := 35 + Message'Length;
      Status := Status_OK;
   end Encode_Error_And_Ready;

end PG_Pooler.Wire;
