--  Implementation of PG_Wire.Backend message decoders and iterators.

with PG_Wire.Codec; use PG_Wire.Codec;

package body PG_Wire.Backend
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   procedure Decode_Pre_Auth_Response
     (Data        : Octet_Array;
      Accept_Byte : Octet;
      Reject_Byte : Octet;
      Accepted    : out Boolean;
      Status      : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length = 1
          and then Accepted = (Data (Data'First) = Accept_Byte)
        else
          not Accepted);

   procedure Read_Int16
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out Int16;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Pos >= Payload'First
                     and then Pos <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Payload'Length >= 2
               and then Pos >= Payload'First
               and then Pos <= Payload'Last
               and then Payload'Last - Pos >= 1
               and then Next = Pos + 2
               and then Next <= Payload'Last + 1
               and then Value = Decode_Int16 (Payload, Pos));

   procedure Read_Int32
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out Int32;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Pos >= Payload'First
                     and then Pos <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Payload'Length >= 4
               and then Pos >= Payload'First
               and then Pos <= Payload'Last
               and then Payload'Last - Pos >= 3
               and then Next = Pos + 4
               and then Next <= Payload'Last + 1
               and then Value = Decode_Int32 (Payload, Pos));

   procedure Read_UInt32
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out UInt32;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Pos >= Payload'First
                     and then Pos <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Payload'Length >= 4
               and then Pos >= Payload'First
               and then Pos <= Payload'Last
               and then Payload'Last - Pos >= 3
               and then Next = Pos + 4
               and then Next <= Payload'Last + 1
               and then Value = Decode_UInt32 (Payload, Pos));

   procedure Parse_UInt64_Token
     (Buf    : Octet_Array;
      First  : Byte_Index;
      Last   : Byte_Index;
      Next   : out Cursor_Index;
      Value  : out UInt64;
      Valid  : out Boolean)
     with Pre  => First >= Buf'First
                  and then First <= Buf'Last
                  and then Last >= First
                  and then Last <= Buf'Last,
          Post =>
            (if Valid then
               Next >= First + 1 and then Next <= Last + 1);

   procedure Store_Error_Field
     (Fields  : in out Error_Notice_Fields;
      Payload : Octet_Array;
      Code    : Octet;
      Value   : Byte_Span)
     with Pre  => Span_In_Bounds (Value, Payload)
                  and then All_Error_Spans_In_Bounds (Fields, Payload),
          Post => All_Error_Spans_In_Bounds (Fields, Payload);

   procedure Skip_CString
     (Payload : Octet_Array;
      Offset  : Cursor_Index;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Offset >= Payload'First
                     and then Offset <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Payload'Length > 0
               and then Offset <= Payload'Last
               and then Next > Offset
               and then Next <= Payload'Last + 1);

   procedure Decode_Pre_Auth_Response
     (Data        : Octet_Array;
      Accept_Byte : Octet;
      Reject_Byte : Octet;
      Accepted    : out Boolean;
      Status      : out Wire_Status)
   is
      B : Octet;
   begin
      Accepted := False;

      if Data'Length = 0 then
         Status := Make_Error (Need_More_Data);
         return;
      end if;

      B := Data (Data'First);
      if B = Accept_Byte then
         if Data'Length > 1 then
            --  CVE-2021-23222: reject extra bytes stuffed after 'S'/'G'.
            Status := Make_Error (Buffer_Stuffing_Detected, 1);
            return;
         end if;
         Accepted := True;
         Status   := Status_OK;
      elsif B = Reject_Byte then
         if Data'Length > 1 then
            Status := Make_Error (Buffer_Stuffing_Detected, 1);
            return;
         end if;
         Accepted := False;
         Status   := Status_OK;
      elsif B = Backend_Tag_Error_Response then
         --  CVE-2024-10977: server sent ErrorResponse before authentication;
         --  do not expose unauthenticated server error text.
         Status := Make_Error (Untrusted_Pre_Auth_Error);
      else
         Status := Make_Error (Invalid_Tag);
      end if;
   end Decode_Pre_Auth_Response;

   procedure Read_Int16
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out Int16;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
   is
   begin
      Value := 0;
      Next  := Pos;

      if Payload'Length = 0
        or else Pos > Payload'Last
        or else Payload'Last - Pos < 1
      then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Value  := Decode_Int16 (Payload, Pos);
      Next   := Pos + 2;
      Status := Status_OK;
   end Read_Int16;

   procedure Read_Int32
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out Int32;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
   is
   begin
      Value := 0;
      Next  := Pos;

      if Payload'Length = 0
        or else Pos > Payload'Last
        or else Payload'Last - Pos < 3
      then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Value  := Decode_Int32 (Payload, Pos);
      Next   := Pos + 4;
      Status := Status_OK;
   end Read_Int32;

   procedure Read_UInt32
     (Payload : Octet_Array;
      Pos     : Cursor_Index;
      Value   : out UInt32;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
   is
   begin
      Value := 0;
      Next  := Pos;

      if Payload'Length = 0
        or else Pos > Payload'Last
        or else Payload'Last - Pos < 3
      then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Value  := Decode_UInt32 (Payload, Pos);
      Next   := Pos + 4;
      Status := Status_OK;
   end Read_UInt32;

   procedure Parse_UInt64_Token
     (Buf    : Octet_Array;
      First  : Byte_Index;
      Last   : Byte_Index;
      Next   : out Cursor_Index;
      Value  : out UInt64;
      Valid  : out Boolean)
   is
      Acc   : UInt64 := 0;
      Pos   : Cursor_Index := First;
      Digit : UInt64;
   begin
      Value := 0;
      Next  := First;
      Valid := False;

      while Pos <= Last loop
         pragma Loop_Invariant (Pos >= First and then Pos <= Last + 1);
         declare
            B : constant Octet := Buf (Pos);
         begin
            exit when B < 16#30# or else B > 16#39#;
            Digit := UInt64 (B - 16#30#);
            if Acc > (UInt64'Last - Digit) / 10 then
               return;
            end if;
            Acc := Acc * 10 + Digit;
            Pos := Pos + 1;
         end;
      end loop;

      if Pos = First then
         return;
      end if;

      Value := Acc;
      Next  := Pos;
      Valid := True;
   end Parse_UInt64_Token;

   procedure Store_Error_Field
     (Fields  : in out Error_Notice_Fields;
      Payload : Octet_Array;
      Code    : Octet;
      Value   : Byte_Span)
   is
   begin
      if Code = Err_Field_Severity then
         Fields.Has_Severity := True;
         Fields.Severity     := Value;
      elsif Code = Err_Field_Severity_Unloc then
         Fields.Has_Severity_Unloc := True;
         Fields.Severity_Unloc     := Value;
      elsif Code = Err_Field_Code then
         Fields.Has_Code := True;
         Fields.Code     := Value;
      elsif Code = Err_Field_Message then
         Fields.Has_Message := True;
         Fields.Message     := Value;
      elsif Code = Err_Field_Detail then
         Fields.Has_Detail := True;
         Fields.Detail     := Value;
      elsif Code = Err_Field_Hint then
         Fields.Has_Hint := True;
         Fields.Hint     := Value;
      elsif Code = Err_Field_Position then
         Fields.Has_Position := True;
         Fields.Position     := Value;
      elsif Code = Err_Field_Internal_Position then
         Fields.Has_Internal_Position := True;
         Fields.Internal_Position     := Value;
      elsif Code = Err_Field_Internal_Query then
         Fields.Has_Internal_Query := True;
         Fields.Internal_Query     := Value;
      elsif Code = Err_Field_Where then
         Fields.Has_Where := True;
         Fields.Where     := Value;
      elsif Code = Err_Field_Schema_Name then
         Fields.Has_Schema_Name := True;
         Fields.Schema_Name     := Value;
      elsif Code = Err_Field_Table_Name then
         Fields.Has_Table_Name := True;
         Fields.Table_Name     := Value;
      elsif Code = Err_Field_Column_Name then
         Fields.Has_Column_Name := True;
         Fields.Column_Name     := Value;
      elsif Code = Err_Field_Data_Type_Name then
         Fields.Has_Data_Type_Name := True;
         Fields.Data_Type_Name     := Value;
      elsif Code = Err_Field_Constraint_Name then
         Fields.Has_Constraint_Name := True;
         Fields.Constraint_Name     := Value;
      elsif Code = Err_Field_File then
         Fields.Has_File := True;
         Fields.File     := Value;
      elsif Code = Err_Field_Line then
         Fields.Has_Line := True;
         Fields.Line     := Value;
      elsif Code = Err_Field_Routine then
         Fields.Has_Routine := True;
         Fields.Routine     := Value;
      end if;
   end Store_Error_Field;

   procedure Skip_CString
     (Payload : Octet_Array;
      Offset  : Cursor_Index;
      Next    : out Cursor_Index;
      Status  : out Wire_Status)
   is
   begin
      Next := Offset;

      if Payload'Length = 0 or else Offset > Payload'Last then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      for I in Offset .. Payload'Last loop
         if Payload (I) = 0 then
            Next   := I + 1;
            Status := Status_OK;
            return;
         end if;
      end loop;

      Status := Make_Error (Missing_Null_Terminator, Offset - Payload'First);
   end Skip_CString;

   function Classify_Backend_Tag (Tag : Octet) return Backend_Message_Kind is
   begin
      if Tag = Backend_Tag_Authentication then
         return Msg_Authentication;
      elsif Tag = Backend_Tag_Backend_Key_Data then
         return Msg_Backend_Key_Data;
      elsif Tag = Backend_Tag_Bind_Complete then
         return Msg_Bind_Complete;
      elsif Tag = Backend_Tag_Close_Complete then
         return Msg_Close_Complete;
      elsif Tag = Backend_Tag_Command_Complete then
         return Msg_Command_Complete;
      elsif Tag = Backend_Tag_Copy_Data then
         return Msg_Copy_Data;
      elsif Tag = Backend_Tag_Copy_Done then
         return Msg_Copy_Done;
      elsif Tag = Backend_Tag_Copy_In_Response then
         return Msg_Copy_In_Response;
      elsif Tag = Backend_Tag_Copy_Out_Response then
         return Msg_Copy_Out_Response;
      elsif Tag = Backend_Tag_Copy_Both_Response then
         return Msg_Copy_Both_Response;
      elsif Tag = Backend_Tag_Data_Row then
         return Msg_Data_Row;
      elsif Tag = Backend_Tag_Empty_Query then
         return Msg_Empty_Query_Response;
      elsif Tag = Backend_Tag_Error_Response then
         return Msg_Error_Response;
      elsif Tag = Backend_Tag_Function_Response then
         return Msg_Function_Call_Response;
      elsif Tag = Backend_Tag_Negotiate_Version then
         return Msg_Negotiate_Protocol_Version;
      elsif Tag = Backend_Tag_No_Data then
         return Msg_No_Data;
      elsif Tag = Backend_Tag_Notice_Response then
         return Msg_Notice_Response;
      elsif Tag = Backend_Tag_Notification then
         return Msg_Notification_Response;
      elsif Tag = Backend_Tag_Param_Description then
         return Msg_Parameter_Description;
      elsif Tag = Backend_Tag_Parameter_Status then
         return Msg_Parameter_Status;
      elsif Tag = Backend_Tag_Parse_Complete then
         return Msg_Parse_Complete;
      elsif Tag = Backend_Tag_Portal_Suspended then
         return Msg_Portal_Suspended;
      elsif Tag = Backend_Tag_Ready_For_Query then
         return Msg_Ready_For_Query;
      elsif Tag = Backend_Tag_Row_Description then
         return Msg_Row_Description;
      else
         return Msg_Unknown;
      end if;
   end Classify_Backend_Tag;

   procedure Decode_SSL_Response
     (Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
   is
   begin
      Decode_Pre_Auth_Response
        (Data, SSL_Accept_Byte, SSL_Reject_Byte, Accepted, Status);
   end Decode_SSL_Response;

   procedure Decode_GSSENC_Response
     (Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
   is
   begin
      Decode_Pre_Auth_Response
        (Data, GSS_Accept_Byte, GSS_Reject_Byte, Accepted, Status);
   end Decode_GSSENC_Response;

   procedure Decode_Authentication
     (Payload : Octet_Array;
      Msg     : out Auth_Message;
      Status  : out Wire_Status)
   is
      Raw_Code : Int32;
      Kind     : Auth_Kind;
      Valid    : Boolean;
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Mech     : Byte_Span;
      Count    : Natural := 0;
   begin
      Msg := (Kind              => Auth_Ok,
              MD5_Salt          => [others => 0],
              Data              => Empty_Span,
              SASL_Mech_Count   => 0,
              SASL_Mechs_Offset => 1);

      if Payload'Length < 4 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Raw_Code := Decode_Int32 (Payload, Payload'First);
      From_Wire (Raw_Code, Kind, Valid);
      if not Valid then
         Status := Make_Error (Invalid_Auth_Code);
         return;
      end if;

      Msg.Kind := Kind;

      case Kind is
         when Auth_Ok | Auth_Kerberos_V5 | Auth_Cleartext_Password
            | Auth_GSS | Auth_SSPI =>
            if Payload'Length /= 4 then
               Status := Make_Error (Trailing_Bytes, 4);
               return;
            end if;
            Status := Status_OK;

         when Auth_MD5_Password =>
            if Payload'Length < 8 then
               Status := Make_Error (Truncated_Message, Payload'Length);
               return;
            elsif Payload'Length > 8 then
               Status := Make_Error (Trailing_Bytes, 8);
               return;
            end if;
            for I in 1 .. 4 loop
               Msg.MD5_Salt (I) := Payload (Payload'First + 3 + I);
            end loop;
            Status := Status_OK;

         when Auth_GSS_Continue | Auth_SASL_Continue | Auth_SASL_Final =>
            if Payload'Length > 4 then
               Msg.Data := (First  => Payload'First + 4,
                            Length => Payload'Length - 4);
            end if;
            Status := Status_OK;

         when Auth_SASL =>
            if Payload'Length < 5 then
               Status := Make_Error (Missing_Null_Terminator, 4);
               return;
            end if;

            Msg.SASL_Mechs_Offset := Payload'First + 4;
            Msg.Data := (First  => Payload'First + 4,
                         Length => Payload'Length - 4);
            Pos := Payload'First + 4;

            loop
               pragma Loop_Invariant
                 (Pos >= Payload'First + 4
                  and then Pos <= Payload'Last + 1);
               Decode_CString (Payload, Pos, Mech, Next_Pos, Status);
               if not Is_OK (Status) then
                  return;
               end if;

               if Mech.Length = 0 then
                  if Next_Pos /= Payload'Last + 1 then
                     Status := Make_Error
                       (Trailing_Bytes, Next_Pos - Payload'First);
                     return;
                  end if;
                  Msg.SASL_Mech_Count := Count;
                  Status := Status_OK;
                  return;
               end if;

               if Count = Natural'Last then
                  Status := Make_Error (Message_Too_Large);
                  return;
               end if;
               Count := Count + 1;
               Pos   := Next_Pos;
            end loop;
      end case;
   end Decode_Authentication;

   procedure Next_SASL_Mechanism
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Mechanism : out Byte_Span;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
   begin
      Mechanism := Empty_Span;
      Has_More  := False;

      if Payload'Length = 0 or else Cursor > Payload'Last then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      Decode_CString (Payload, Cursor, Mechanism, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Cursor := Next_Pos;
      if Mechanism.Length = 0 then
         Has_More := False;
      else
         Has_More := True;
      end if;
      Status := Status_OK;
   end Next_SASL_Mechanism;

   procedure Decode_Backend_Key_Data
     (Payload : Octet_Array;
      Version : Protocol_Version;
      Key     : out Cancel_Key;
      Status  : out Wire_Status)
   is
      Key_Len : Byte_Count;
   begin
      Key := (Backend_PID => 0,
              Key_Length  => Min_Cancel_Key_Length,
              Key_Bytes   => [others => 0]);

      if not Is_Supported_Version (Version) then
         Status := Make_Error (Unsupported_Version);
         return;
      end if;

      if Payload'Length < 4 + Min_Cancel_Key_Length then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Key_Len := Payload'Length - 4;
      if not Valid_Cancel_Key_Length (Key_Len, Version) then
         Status := Make_Error (Invalid_Cancel_Key_Length, 4);
         return;
      end if;

      Key.Backend_PID := Decode_Int32 (Payload, Payload'First);
      Key.Key_Length  := Key_Len;

      for I in 1 .. Key_Len loop
         Key.Key_Bytes (I) := Payload (Payload'First + 3 + I);
      end loop;

      Status := Status_OK;
   end Decode_Backend_Key_Data;

   procedure Decode_Negotiate_Protocol_Version
     (Payload : Octet_Array;
      Info    : out Negotiate_Version_Info;
      Status  : out Wire_Status)
   is
      Raw_Ver   : UInt32;
      Raw_Count : Int32;
      Pos       : Cursor_Index;
      Next_Pos  : Cursor_Index;
   begin
      Info := (Newest_Version     => Protocol_Version_3_0,
               Raw_Newest_Version => 0,
               Unrecognized_Count => 0,
               Options_Offset     => 1);

      if Payload'Length < 8 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Raw_Ver   := Decode_UInt32 (Payload, Payload'First);
      Raw_Count := Decode_Int32 (Payload, Payload'First + 4);

      if Raw_Count < 0 then
         Status := Make_Error (Malformed_Payload, 4);
         return;
      end if;

      Pos := Payload'First + 8;

      if Raw_Count > 0 then
         for I in 1 .. Natural (Raw_Count) loop
            pragma Loop_Invariant
              (Pos >= Payload'First + 8 and then Pos <= Payload'Last + 1);
            Skip_CString (Payload, Pos, Next_Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Pos := Next_Pos;
         end loop;
      end if;

      if Pos /= Payload'Last + 1 then
         Status := Make_Error (Trailing_Bytes, Pos - Payload'First);
         return;
      end if;

      Info := (Newest_Version     => Decode_Version (Raw_Ver),
               Raw_Newest_Version => Raw_Ver,
               Unrecognized_Count => Natural (Raw_Count),
               Options_Offset     => Payload'First + 8);
      Status := Status_OK;
   end Decode_Negotiate_Protocol_Version;

   procedure Next_Unrecognized_Option
     (Payload     : Octet_Array;
      Cursor      : in out Cursor_Index;
      Remaining   : in out Natural;
      Option_Name : out Byte_Span;
      Has_More    : out Boolean;
      Status      : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
   begin
      Option_Name := Empty_Span;
      Has_More    := False;

      if Remaining = 0 then
         Status := Status_OK;
         return;
      end if;

      Decode_CString (Payload, Cursor, Option_Name, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Cursor    := Next_Pos;
      Remaining := Remaining - 1;
      Has_More  := True;
      Status    := Status_OK;
   end Next_Unrecognized_Option;

   procedure Decode_Parameter_Status
     (Payload : Octet_Array;
      Info    : out Parameter_Status_Info;
      Status  : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Name_S   : Byte_Span;
      Val_S    : Byte_Span;
   begin
      Info := (Name => Empty_Span, Value => Empty_Span);

      if Payload'Length < 3 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Pos := Payload'First;
      Decode_CString (Payload, Pos, Name_S, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Name_S.Length = 0 then
         Status := Make_Error (Invalid_Parameter_Name, 0);
         return;
      end if;

      Pos := Next_Pos;
      Decode_CString (Payload, Pos, Val_S, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Next_Pos /= Payload'Last + 1 then
         Status := Make_Error
           (Trailing_Bytes, Next_Pos - Payload'First);
         return;
      end if;

      Info   := (Name => Name_S, Value => Val_S);
      Status := Status_OK;
   end Decode_Parameter_Status;

   procedure Decode_Ready_For_Query
     (Payload : Octet_Array;
      Tx      : out Transaction_Status;
      Status  : out Wire_Status)
   is
      Valid : Boolean;
   begin
      Tx := Tx_Idle;

      if Payload'Length = 0 then
         Status := Make_Error (Truncated_Message);
         return;
      elsif Payload'Length > 1 then
         Status := Make_Error (Trailing_Bytes, 1);
         return;
      end if;

      From_Wire (Payload (Payload'First), Tx, Valid);
      if not Valid then
         Status := Make_Error (Invalid_Transaction_Status, 0);
         return;
      end if;

      Status := Status_OK;
   end Decode_Ready_For_Query;

   procedure Parse_Command_Tag
     (Buf  : Octet_Array;
      Tag  : Byte_Span;
      Info : out Command_Tag_Info)
   is
      Pfx_Insert : constant Octet_Array := From_String ("INSERT ");
      Pfx_Delete : constant Octet_Array := From_String ("DELETE ");
      Pfx_Update : constant Octet_Array := From_String ("UPDATE ");
      Pfx_Merge  : constant Octet_Array := From_String ("MERGE ");
      Pfx_Select : constant Octet_Array := From_String ("SELECT ");
      Pfx_Move   : constant Octet_Array := From_String ("MOVE ");
      Pfx_Fetch  : constant Octet_Array := From_String ("FETCH ");
      Pfx_Copy_S : constant Octet_Array := From_String ("COPY ");
      Pfx_Copy   : constant Octet_Array := From_String ("COPY");

      procedure Parse_Single_Count
        (Kind    : Command_Kind;
         Pfx_Len : Byte_Count)
        with Pre  => Span_In_Bounds (Tag, Buf)
                     and then Info.Raw_Tag = Tag,
             Post => Info.Raw_Tag = Tag;

      procedure Parse_Single_Count
        (Kind      : Command_Kind;
         Pfx_Len   : Byte_Count)
      is
         Start_Pos : Byte_Index;
         End_Pos   : Byte_Index;
         Next_Pos  : Cursor_Index;
         Val       : UInt64;
         Ok        : Boolean;
      begin
         Info.Kind := Kind;
         if Tag.Length <= Pfx_Len then
            return;
         end if;
         Start_Pos := Tag.First + Pfx_Len;
         End_Pos   := Tag.First + Tag.Length - 1;
         Parse_UInt64_Token
           (Buf, Start_Pos, End_Pos, Next_Pos, Val, Ok);
         if Ok and then Next_Pos = End_Pos + 1 then
            Info.Has_Row_Count := True;
            Info.Row_Count     := Val;
         end if;
      end Parse_Single_Count;
   begin
      Info := (Raw_Tag       => Tag,
               Kind          => Cmd_Other,
               Has_Row_Count => False,
               Row_Count     => 0,
               Insert_OID    => 0);

      if Tag.Length = 0 then
         return;
      end if;

      if Span_Starts_With (Buf, Tag, Pfx_Insert) then
         Info.Kind := Cmd_Insert;
         if Tag.Length > Pfx_Insert'Length then
            declare
               Start_Pos : constant Byte_Index :=
                 Tag.First + Pfx_Insert'Length;
               End_Pos   : constant Byte_Index :=
                 Tag.First + Tag.Length - 1;
               Next_Pos  : Cursor_Index;
               Oid_Val   : UInt64;
               Row_Val   : UInt64;
               Ok        : Boolean;
            begin
               Parse_UInt64_Token
                 (Buf, Start_Pos, End_Pos, Next_Pos, Oid_Val, Ok);
               if Ok
                 and then Oid_Val <= UInt64 (OID'Last)
                 and then Next_Pos <= End_Pos
                 and then Buf (Next_Pos) = 16#20#
                 and then Next_Pos < End_Pos
               then
                  Info.Insert_OID := OID (Oid_Val);
                  Parse_UInt64_Token
                    (Buf, Next_Pos + 1, End_Pos, Next_Pos, Row_Val, Ok);
                  if Ok and then Next_Pos = End_Pos + 1 then
                     Info.Has_Row_Count := True;
                     Info.Row_Count     := Row_Val;
                  end if;
               end if;
            end;
         end if;
      elsif Span_Starts_With (Buf, Tag, Pfx_Delete) then
         Parse_Single_Count (Cmd_Delete, Pfx_Delete'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Update) then
         Parse_Single_Count (Cmd_Update, Pfx_Update'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Merge) then
         Parse_Single_Count (Cmd_Merge, Pfx_Merge'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Select) then
         Parse_Single_Count (Cmd_Select, Pfx_Select'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Move) then
         Parse_Single_Count (Cmd_Move, Pfx_Move'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Fetch) then
         Parse_Single_Count (Cmd_Fetch, Pfx_Fetch'Length);
      elsif Span_Starts_With (Buf, Tag, Pfx_Copy_S) then
         Parse_Single_Count (Cmd_Copy, Pfx_Copy_S'Length);
      elsif Span_Equals (Buf, Tag, Pfx_Copy) then
         Info.Kind := Cmd_Copy;
      end if;
   end Parse_Command_Tag;

   procedure Decode_Command_Complete
     (Payload : Octet_Array;
      Info    : out Command_Tag_Info;
      Status  : out Wire_Status)
   is
      Tag_Span : Byte_Span;
      Next_Pos : Cursor_Index;
   begin
      Info := (Raw_Tag       => Empty_Span,
               Kind          => Cmd_Other,
               Has_Row_Count => False,
               Row_Count     => 0,
               Insert_OID    => 0);

      if Payload'Length = 0 then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      Decode_CString (Payload, Payload'First, Tag_Span, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Next_Pos /= Payload'Last + 1 then
         Status := Make_Error
           (Trailing_Bytes, Next_Pos - Payload'First);
         return;
      end if;

      Parse_Command_Tag (Payload, Tag_Span, Info);
      Status := Status_OK;
   end Decode_Command_Complete;

   procedure Decode_Empty_Frame
     (Payload : Octet_Array;
      Status  : out Wire_Status)
   is
   begin
      if Payload'Length /= 0 then
         Status := Make_Error (Trailing_Bytes, 0);
      else
         Status := Status_OK;
      end if;
   end Decode_Empty_Frame;

   procedure Decode_Error_Or_Notice
     (Payload : Octet_Array;
      Fields  : out Error_Notice_Fields;
      Status  : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Code     : Octet;
      Val_Span : Byte_Span;
   begin
      Fields := (others => <>);

      if Payload'Length = 0 then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      Pos := Payload'First;
      loop
         pragma Loop_Invariant
           (Pos >= Payload'First
            and then Pos <= Payload'Last + 1
            and then All_Error_Spans_In_Bounds (Fields, Payload));

         if Pos > Payload'Last then
            Status := Make_Error
              (Missing_Null_Terminator, Pos - Payload'First);
            return;
         end if;

         Code := Payload (Pos);
         Pos  := Pos + 1;

         if Code = 0 then
            if Pos /= Payload'Last + 1 then
               Status := Make_Error
                 (Trailing_Bytes, Pos - Payload'First);
               return;
            end if;
            Status := Status_OK;
            return;
         end if;

         Decode_CString (Payload, Pos, Val_Span, Next_Pos, Status);
         if not Is_OK (Status) then
            return;
         end if;

         Store_Error_Field (Fields, Payload, Code, Val_Span);
         if Fields.Field_Count < Natural'Last then
            Fields.Field_Count := Fields.Field_Count + 1;
         end if;
         Pos := Next_Pos;
      end loop;
   end Decode_Error_Or_Notice;

   procedure Next_Error_Field
     (Payload  : Octet_Array;
      Cursor   : in out Cursor_Index;
      Entry_V  : out Error_Field_Entry;
      Has_More : out Boolean;
      Status   : out Wire_Status)
   is
      Code     : Octet;
      Next_Pos : Cursor_Index;
   begin
      Entry_V  := (Code => 0, Value => Empty_Span);
      Has_More := False;

      if Payload'Length = 0 or else Cursor > Payload'Last then
         Status := Make_Error (Missing_Null_Terminator);
         return;
      end if;

      Code := Payload (Cursor);
      if Code = 0 then
         Cursor   := Cursor + 1;
         Has_More := False;
         Status   := Status_OK;
         return;
      end if;

      Decode_CString
        (Payload, Cursor + 1, Entry_V.Value, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Entry_V.Code := Code;
      Cursor       := Next_Pos;
      Has_More     := True;
      Status       := Status_OK;
   end Next_Error_Field;

   procedure Decode_Row_Description
     (Payload : Octet_Array;
      Info    : out Row_Description_Info;
      Status  : out Wire_Status)
   is
      Pos       : Cursor_Index;
      Next_Pos  : Cursor_Index;
      Col_Count : Int16;
      Raw_Fmt   : Int16;
   begin
      Info := (Column_Count => 0, Fields_Offset => 1);

      if Payload'Length < 2 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Pos := Payload'First;
      Read_Int16 (Payload, Pos, Col_Count, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Pos := Next_Pos;

      if Col_Count < 0 then
         Status := Make_Error (Malformed_Payload, 0);
         return;
      end if;

      if Col_Count > 0 then
         for I in 1 .. Natural (Col_Count) loop
            pragma Loop_Invariant
              (Pos >= Payload'First + 2
               and then Pos <= Payload'Last + 1);
            Skip_CString (Payload, Pos, Next_Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Pos := Next_Pos;

            --  18 fixed bytes: table_oid(4) + attr(2) + type_oid(4)
            --  + type_len(2) + type_mod(4) + format(2).
            if Pos > Payload'Last or else Payload'Last - Pos < 17 then
               Status := Make_Error
                 (Truncated_Message, Pos - Payload'First);
               return;
            end if;

            Raw_Fmt := Decode_Int16 (Payload, Pos + 16);
            if Raw_Fmt /= 0 and then Raw_Fmt /= 1 then
               Status := Make_Error
                 (Invalid_Format_Code, Pos + 16 - Payload'First);
               return;
            end if;

            Pos := Pos + 18;
         end loop;
      end if;

      if Pos /= Payload'Last + 1 then
         Status := Make_Error (Trailing_Bytes, Pos - Payload'First);
         return;
      end if;

      Info := (Column_Count  => Natural (Col_Count),
               Fields_Offset => Payload'First + 2);
      Status := Status_OK;
   end Decode_Row_Description;

   procedure Next_Row_Field
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Column    : out Column_Description;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
   is
      Next_Pos  : Cursor_Index;
      Name_Span : Byte_Span;
      Raw_Fmt   : Int16;
      Fmt       : Format_Code;
      Valid_Fmt : Boolean;
   begin
      Column   := (others => <>);
      Has_More := False;

      if Remaining = 0 then
         Status := Status_OK;
         return;
      end if;

      Decode_CString (Payload, Cursor, Name_Span, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Next_Pos > Payload'Last or else Payload'Last - Next_Pos < 17 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Raw_Fmt := Decode_Int16 (Payload, Next_Pos + 16);
      From_Wire (Raw_Fmt, Fmt, Valid_Fmt);
      if not Valid_Fmt then
         Status := Make_Error (Invalid_Format_Code);
         return;
      end if;

      Column :=
        (Name        => Name_Span,
         Table_OID   => Decode_UInt32 (Payload, Next_Pos),
         Column_Attr => Decode_Int16 (Payload, Next_Pos + 4),
         Type_OID    => Decode_UInt32 (Payload, Next_Pos + 6),
         Type_Size   => Decode_Int16 (Payload, Next_Pos + 10),
         Type_Mod    => Decode_Int32 (Payload, Next_Pos + 12),
         Format      => Fmt);

      Cursor    := Next_Pos + 18;
      Remaining := Remaining - 1;
      Has_More  := True;
      Status    := Status_OK;
   end Next_Row_Field;

   procedure Decode_Data_Row
     (Payload : Octet_Array;
      Info    : out Data_Row_Info;
      Status  : out Wire_Status)
   is
      Pos       : Cursor_Index;
      Next_Pos  : Cursor_Index;
      Col_Count : Int16;
      Col_Len   : Int32;
   begin
      Info := (Column_Count => 0, Columns_Offset => 1);

      if Payload'Length < 2 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Pos := Payload'First;
      Read_Int16 (Payload, Pos, Col_Count, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Pos := Next_Pos;

      if Col_Count < 0 then
         Status := Make_Error (Malformed_Payload, 0);
         return;
      end if;

      if Col_Count > 0 then
         for I in 1 .. Natural (Col_Count) loop
            pragma Loop_Invariant
              (Pos >= Payload'First + 2
               and then Pos <= Payload'Last + 1);
            Read_Int32 (Payload, Pos, Col_Len, Next_Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Pos := Next_Pos;

            if Col_Len = -1 then
               null;
            elsif Col_Len < -1 then
               Status := Make_Error
                 (Malformed_Payload, Pos - 4 - Payload'First);
               return;
            else
               if Int64 (Col_Len) > Int64 (Payload'Last + 1 - Pos) then
                  Status := Make_Error
                    (Truncated_Message, Pos - Payload'First);
                  return;
               end if;
               Pos := Pos + Byte_Count (Col_Len);
            end if;
         end loop;
      end if;

      if Pos /= Payload'Last + 1 then
         Status := Make_Error (Trailing_Bytes, Pos - Payload'First);
         return;
      end if;

      Info := (Column_Count   => Natural (Col_Count),
               Columns_Offset => Payload'First + 2);
      Status := Status_OK;
   end Decode_Data_Row;

   procedure Next_Data_Column
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Value     : out Nullable_Span;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
      Col_Len  : Int32;
      Len_BC   : Byte_Count;
   begin
      Value    := (Is_Null => True, Span => Empty_Span);
      Has_More := False;

      if Remaining = 0 then
         Status := Status_OK;
         return;
      end if;

      Read_Int32 (Payload, Cursor, Col_Len, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Col_Len = -1 then
         Cursor    := Next_Pos;
         Remaining := Remaining - 1;
         Has_More  := True;
         Status    := Status_OK;
      elsif Col_Len < -1 then
         Status := Make_Error (Malformed_Payload);
      elsif Int64 (Col_Len) > Int64 (Payload'Last + 1 - Next_Pos) then
         Status := Make_Error (Truncated_Message);
      else
         Len_BC := Byte_Count (Col_Len);
         if Len_BC = 0 then
            Value := (Is_Null => False, Span => Empty_Span);
         else
            Value := (Is_Null => False,
                      Span    => (First => Next_Pos, Length => Len_BC));
         end if;
         Cursor    := Next_Pos + Len_BC;
         Remaining := Remaining - 1;
         Has_More  := True;
         Status    := Status_OK;
      end if;
   end Next_Data_Column;

   procedure Decode_Parameter_Description
     (Payload : Octet_Array;
      Info    : out Parameter_Description_Info;
      Status  : out Wire_Status)
   is
      Param_Count : Int16;
   begin
      Info := (Param_Count => 0, Params_Offset => 1);

      if Payload'Length < 2 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Param_Count := Decode_Int16 (Payload, Payload'First);
      if Param_Count < 0 then
         Status := Make_Error (Malformed_Payload, 0);
         return;
      end if;

      if Payload'Length - 2 < 4 * Natural (Param_Count) then
         Status := Make_Error (Truncated_Message);
         return;
      elsif Payload'Length - 2 > 4 * Natural (Param_Count) then
         Status := Make_Error
           (Trailing_Bytes, 2 + 4 * Natural (Param_Count));
         return;
      end if;

      Info := (Param_Count   => Natural (Param_Count),
               Params_Offset => Payload'First + 2);
      Status := Status_OK;
   end Decode_Parameter_Description;

   procedure Next_Param_OID
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Param_OID : out OID;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
   begin
      Param_OID := 0;
      Has_More  := False;

      if Remaining = 0 then
         Status := Status_OK;
         return;
      end if;

      Read_UInt32 (Payload, Cursor, Param_OID, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Cursor    := Next_Pos;
      Remaining := Remaining - 1;
      Has_More  := True;
      Status    := Status_OK;
   end Next_Param_OID;

   procedure Decode_Copy_Response
     (Payload : Octet_Array;
      Info    : out Copy_Response_Info;
      Status  : out Wire_Status)
   is
      Overall_Byte : Octet;
      Overall_Fmt  : Format_Code;
      Col_Count    : Int16;
      Pos          : Cursor_Index;
      Next_Pos     : Cursor_Index;
      Raw_Fmt      : Int16;
      Col_Fmt      : Format_Code;
      Valid_Fmt    : Boolean;
   begin
      Info := (Overall_Format => Format_Text,
               Column_Count   => 0,
               Formats_Offset => 1);

      if Payload'Length < 3 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Overall_Byte := Payload (Payload'First);
      if Overall_Byte = 0 then
         Overall_Fmt := Format_Text;
      elsif Overall_Byte = 1 then
         Overall_Fmt := Format_Binary;
      else
         Status := Make_Error (Invalid_Copy_Format, 0);
         return;
      end if;

      Col_Count := Decode_Int16 (Payload, Payload'First + 1);
      if Col_Count < 0 then
         Status := Make_Error (Malformed_Payload, 1);
         return;
      end if;

      if Payload'Length - 3 < 2 * Natural (Col_Count) then
         Status := Make_Error (Truncated_Message);
         return;
      elsif Payload'Length - 3 > 2 * Natural (Col_Count) then
         Status := Make_Error
           (Trailing_Bytes, 3 + 2 * Natural (Col_Count));
         return;
      end if;

      Pos := Payload'First + 3;
      if Col_Count > 0 then
         for I in 1 .. Natural (Col_Count) loop
            pragma Loop_Invariant
              (Pos >= Payload'First + 3
               and then Pos <= Payload'Last + 1);
            Read_Int16 (Payload, Pos, Raw_Fmt, Next_Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
            From_Wire (Raw_Fmt, Col_Fmt, Valid_Fmt);
            if not Valid_Fmt then
               Status := Make_Error
                 (Invalid_Format_Code, Pos - Payload'First);
               return;
            end if;

            if Overall_Fmt = Format_Text and then Col_Fmt /= Format_Text then
               Status := Make_Error
                 (Invalid_Copy_Format, Pos - Payload'First);
               return;
            end if;

            Pos := Next_Pos;
         end loop;
      end if;

      Info := (Overall_Format => Overall_Fmt,
               Column_Count   => Natural (Col_Count),
               Formats_Offset => Payload'First + 3);
      Status := Status_OK;
   end Decode_Copy_Response;

   procedure Next_Copy_Column_Format
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Code      : out Format_Code;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
   is
      Next_Pos  : Cursor_Index;
      Raw_Fmt   : Int16;
      Valid_Fmt : Boolean;
   begin
      Code     := Format_Text;
      Has_More := False;

      if Remaining = 0 then
         Status := Status_OK;
         return;
      end if;

      Read_Int16 (Payload, Cursor, Raw_Fmt, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      From_Wire (Raw_Fmt, Code, Valid_Fmt);
      if not Valid_Fmt then
         Status := Make_Error (Invalid_Format_Code);
         return;
      end if;

      Cursor    := Next_Pos;
      Remaining := Remaining - 1;
      Has_More  := True;
      Status    := Status_OK;
   end Next_Copy_Column_Format;

   procedure Decode_Copy_Data
     (Payload : Octet_Array;
      Data    : out Byte_Span;
      Status  : out Wire_Status)
   is
   begin
      if Payload'Length = 0 then
         Data := Empty_Span;
      else
         Data := (First => Payload'First, Length => Payload'Length);
      end if;
      Status := Status_OK;
   end Decode_Copy_Data;

   procedure Decode_Notification_Response
     (Payload : Octet_Array;
      Info    : out Notification_Info;
      Status  : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      PID      : Int32;
      Chan_S   : Byte_Span;
      Pay_S    : Byte_Span;
   begin
      Info := (Sender_PID => 0,
               Channel    => Empty_Span,
               Payload    => Empty_Span);

      if Payload'Length < 6 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Read_Int32 (Payload, Payload'First, PID, Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Decode_CString (Payload, Pos, Chan_S, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Pos := Next_Pos;

      Decode_CString (Payload, Pos, Pay_S, Next_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Next_Pos /= Payload'Last + 1 then
         Status := Make_Error
           (Trailing_Bytes, Next_Pos - Payload'First);
         return;
      end if;

      Info   := (Sender_PID => PID, Channel => Chan_S, Payload => Pay_S);
      Status := Status_OK;
   end Decode_Notification_Response;

   procedure Decode_Function_Call_Response
     (Payload : Octet_Array;
      Value   : out Nullable_Span;
      Status  : out Wire_Status)
   is
      Len : Int32;
   begin
      Value := (Is_Null => True, Span => Empty_Span);

      if Payload'Length < 4 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      Len := Decode_Int32 (Payload, Payload'First);
      if Len = -1 then
         if Payload'Length /= 4 then
            Status := Make_Error (Trailing_Bytes, 4);
            return;
         end if;
         Status := Status_OK;
      elsif Len < -1 then
         Status := Make_Error (Malformed_Payload, 0);
      elsif Int64 (Len) > Int64 (Payload'Length - 4) then
         Status := Make_Error (Truncated_Message, Payload'Length);
      elsif Int64 (Len) < Int64 (Payload'Length - 4) then
         Status := Make_Error (Trailing_Bytes, 4 + Byte_Count (Len));
      else
         if Len = 0 then
            Value := (Is_Null => False, Span => Empty_Span);
         else
            Value :=
              (Is_Null => False,
               Span    => (First  => Payload'First + 4,
                           Length => Byte_Count (Len)));
         end if;
         Status := Status_OK;
      end if;
   end Decode_Function_Call_Response;

end PG_Wire.Backend;
