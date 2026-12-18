--  PostgreSQL Wire Protocol v3.2 (PG 18+) backend (server -> client) message
--  decoders, security validators, and zero-copy iterators.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Wire.Backend
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;

   type Backend_Message_Kind is
     (Msg_Unknown,
      Msg_Authentication,
      Msg_Backend_Key_Data,
      Msg_Bind_Complete,
      Msg_Close_Complete,
      Msg_Command_Complete,
      Msg_Copy_Data,
      Msg_Copy_Done,
      Msg_Copy_In_Response,
      Msg_Copy_Out_Response,
      Msg_Copy_Both_Response,
      Msg_Data_Row,
      Msg_Empty_Query_Response,
      Msg_Error_Response,
      Msg_Function_Call_Response,
      Msg_Negotiate_Protocol_Version,
      Msg_No_Data,
      Msg_Notice_Response,
      Msg_Notification_Response,
      Msg_Parameter_Description,
      Msg_Parameter_Status,
      Msg_Parse_Complete,
      Msg_Portal_Suspended,
      Msg_Ready_For_Query,
      Msg_Row_Description);

   function Classify_Backend_Tag (Tag : Octet) return Backend_Message_Kind;

   --  Pre-startup single-byte encryption responses with CVE-2021-23222
   --  (buffer-stuffing) and CVE-2024-10977 (untrusted pre-auth error) checks.
   procedure Decode_SSL_Response
     (Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length = 1
          and then Accepted = (Data (Data'First) = SSL_Accept_Byte)
        else
          not Accepted);

   procedure Decode_GSSENC_Response
     (Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length = 1
          and then Accepted = (Data (Data'First) = GSS_Accept_Byte)
        else
          not Accepted);

   --  Authentication* ('R').
   subtype MD5_Salt_Bytes is Octet_Array (1 .. 4);

   type Auth_Message is record
      Kind              : Auth_Kind      := Auth_Ok;
      MD5_Salt          : MD5_Salt_Bytes := [others => 0];
      Data              : Byte_Span      := (First => 1, Length => 0);
      SASL_Mech_Count   : Natural        := 0;
      SASL_Mechs_Offset : Cursor_Index   := 1;
   end record;

   procedure Decode_Authentication
     (Payload : Octet_Array;
      Msg     : out Auth_Message;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 4
          and then Span_In_Bounds (Msg.Data, Payload)
          and then
            (if Msg.Kind = Auth_SASL then
               Msg.SASL_Mechs_Offset >= Payload'First + 4
               and then Msg.SASL_Mechs_Offset <= Payload'Last + 1));

   procedure Next_SASL_Mechanism
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Mechanism : out Byte_Span;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Span_In_Bounds (Mechanism, Payload)
               and then
                 (if Has_More then
                    Mechanism.Length > 0
                    and then Cursor > Cursor'Old
                    and then Cursor <= Payload'Last + 1));

   --  BackendKeyData ('K'): 4-byte key in v3.0, 4..256-byte key in v3.2.
   procedure Decode_Backend_Key_Data
     (Payload : Octet_Array;
      Version : Protocol_Version;
      Key     : out Cancel_Key;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Is_Supported_Version (Version)
          and then Is_Valid_Cancel_Key (Key, Version));

   --  NegotiateProtocolVersion ('v').
   type Negotiate_Version_Info is record
      Newest_Version     : Protocol_Version := Protocol_Version_3_0;
      Raw_Newest_Version : UInt32           := 0;
      Unrecognized_Count : Natural          := 0;
      Options_Offset     : Cursor_Index     := 1;
   end record;

   procedure Decode_Negotiate_Protocol_Version
     (Payload : Octet_Array;
      Info    : out Negotiate_Version_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 8
          and then Info.Options_Offset = Payload'First + 8);

   procedure Next_Unrecognized_Option
     (Payload     : Octet_Array;
      Cursor      : in out Cursor_Index;
      Remaining   : in out Natural;
      Option_Name : out Byte_Span;
      Has_More    : out Boolean;
      Status      : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Span_In_Bounds (Option_Name, Payload)
               and then
                 (if Has_More then
                    Remaining = Remaining'Old - 1
                    and then Cursor > Cursor'Old
                    and then Cursor <= Payload'Last + 1));

   --  ParameterStatus ('S').
   type Parameter_Status_Info is record
      Name  : Byte_Span := (First => 1, Length => 0);
      Value : Byte_Span := (First => 1, Length => 0);
   end record;

   procedure Decode_Parameter_Status
     (Payload : Octet_Array;
      Info    : out Parameter_Status_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Info.Name.Length > 0
          and then Span_In_Bounds (Info.Name, Payload)
          and then Span_In_Bounds (Info.Value, Payload));

   --  ReadyForQuery ('Z').
   procedure Decode_Ready_For_Query
     (Payload : Octet_Array;
      Tx      : out Transaction_Status;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then Payload'Length = 1);

   --  CommandComplete ('C').
   type Command_Kind is
     (Cmd_Other,
      Cmd_Insert,
      Cmd_Delete,
      Cmd_Update,
      Cmd_Merge,
      Cmd_Select,
      Cmd_Move,
      Cmd_Fetch,
      Cmd_Copy);

   type Command_Tag_Info is record
      Raw_Tag       : Byte_Span    := (First => 1, Length => 0);
      Kind          : Command_Kind := Cmd_Other;
      Has_Row_Count : Boolean      := False;
      Row_Count     : UInt64       := 0;
      Insert_OID    : OID          := 0;
   end record;

   procedure Parse_Command_Tag
     (Buf  : Octet_Array;
      Tag  : Byte_Span;
      Info : out Command_Tag_Info)
     with Pre  => Span_In_Bounds (Tag, Buf),
          Post => Info.Raw_Tag = Tag;

   procedure Decode_Command_Complete
     (Payload : Octet_Array;
      Info    : out Command_Tag_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then Span_In_Bounds (Info.Raw_Tag, Payload));

   --  Zero-body frames: ParseComplete ('1'), BindComplete ('2'),
   --  CloseComplete ('3'), EmptyQueryResponse ('I'), NoData ('n'),
   --  PortalSuspended ('s'), CopyDone ('c').
   procedure Decode_Empty_Frame
     (Payload : Octet_Array;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then Payload'Length = 0);

   --  ErrorResponse ('E') & NoticeResponse ('N').
   Empty_Span : constant Byte_Span := (First => 1, Length => 0);

   type Error_Notice_Fields is record
      Has_Severity          : Boolean   := False;
      Severity              : Byte_Span := Empty_Span;
      Has_Severity_Unloc    : Boolean   := False;
      Severity_Unloc        : Byte_Span := Empty_Span;
      Has_Code              : Boolean   := False;
      Code                  : Byte_Span := Empty_Span;
      Has_Message           : Boolean   := False;
      Message               : Byte_Span := Empty_Span;
      Has_Detail            : Boolean   := False;
      Detail                : Byte_Span := Empty_Span;
      Has_Hint              : Boolean   := False;
      Hint                  : Byte_Span := Empty_Span;
      Has_Position          : Boolean   := False;
      Position              : Byte_Span := Empty_Span;
      Has_Internal_Position : Boolean   := False;
      Internal_Position     : Byte_Span := Empty_Span;
      Has_Internal_Query    : Boolean   := False;
      Internal_Query        : Byte_Span := Empty_Span;
      Has_Where             : Boolean   := False;
      Where                 : Byte_Span := Empty_Span;
      Has_Schema_Name       : Boolean   := False;
      Schema_Name           : Byte_Span := Empty_Span;
      Has_Table_Name        : Boolean   := False;
      Table_Name            : Byte_Span := Empty_Span;
      Has_Column_Name       : Boolean   := False;
      Column_Name           : Byte_Span := Empty_Span;
      Has_Data_Type_Name    : Boolean   := False;
      Data_Type_Name        : Byte_Span := Empty_Span;
      Has_Constraint_Name   : Boolean   := False;
      Constraint_Name       : Byte_Span := Empty_Span;
      Has_File              : Boolean   := False;
      File                  : Byte_Span := Empty_Span;
      Has_Line              : Boolean   := False;
      Line                  : Byte_Span := Empty_Span;
      Has_Routine           : Boolean   := False;
      Routine               : Byte_Span := Empty_Span;
      Field_Count           : Natural   := 0;
   end record;

   function All_Error_Spans_In_Bounds
     (Fields  : Error_Notice_Fields;
      Payload : Octet_Array) return Boolean
   is (Span_In_Bounds (Fields.Severity, Payload)
       and then Span_In_Bounds (Fields.Severity_Unloc, Payload)
       and then Span_In_Bounds (Fields.Code, Payload)
       and then Span_In_Bounds (Fields.Message, Payload)
       and then Span_In_Bounds (Fields.Detail, Payload)
       and then Span_In_Bounds (Fields.Hint, Payload)
       and then Span_In_Bounds (Fields.Position, Payload)
       and then Span_In_Bounds (Fields.Internal_Position, Payload)
       and then Span_In_Bounds (Fields.Internal_Query, Payload)
       and then Span_In_Bounds (Fields.Where, Payload)
       and then Span_In_Bounds (Fields.Schema_Name, Payload)
       and then Span_In_Bounds (Fields.Table_Name, Payload)
       and then Span_In_Bounds (Fields.Column_Name, Payload)
       and then Span_In_Bounds (Fields.Data_Type_Name, Payload)
       and then Span_In_Bounds (Fields.Constraint_Name, Payload)
       and then Span_In_Bounds (Fields.File, Payload)
       and then Span_In_Bounds (Fields.Line, Payload)
       and then Span_In_Bounds (Fields.Routine, Payload));

   type Error_Field_Entry is record
      Code  : Octet     := 0;
      Value : Byte_Span := Empty_Span;
   end record;

   procedure Decode_Error_Or_Notice
     (Payload : Octet_Array;
      Fields  : out Error_Notice_Fields;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          All_Error_Spans_In_Bounds (Fields, Payload));

   procedure Next_Error_Field
     (Payload  : Octet_Array;
      Cursor   : in out Cursor_Index;
      Entry_V  : out Error_Field_Entry;
      Has_More : out Boolean;
      Status   : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Span_In_Bounds (Entry_V.Value, Payload)
               and then
                 (if Has_More then
                    Entry_V.Code /= 0
                    and then Cursor > Cursor'Old
                    and then Cursor <= Payload'Last + 1));

   --  RowDescription ('T').
   type Column_Description is record
      Name        : Byte_Span   := Empty_Span;
      Table_OID   : OID         := 0;
      Column_Attr : Int16       := 0;
      Type_OID    : OID         := 0;
      Type_Size   : Int16       := 0;
      Type_Mod    : Int32       := 0;
      Format      : Format_Code := Format_Text;
   end record;

   type Row_Description_Info is record
      Column_Count  : Natural      := 0;
      Fields_Offset : Cursor_Index := 1;
   end record;

   procedure Decode_Row_Description
     (Payload : Octet_Array;
      Info    : out Row_Description_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 2
          and then Info.Fields_Offset = Payload'First + 2);

   procedure Next_Row_Field
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Column    : out Column_Description;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               Span_In_Bounds (Column.Name, Payload)
               and then
                 (if Has_More then
                    Remaining = Remaining'Old - 1
                    and then Cursor > Cursor'Old
                    and then Cursor <= Payload'Last + 1));

   --  DataRow ('D').
   type Data_Row_Info is record
      Column_Count   : Natural      := 0;
      Columns_Offset : Cursor_Index := 1;
   end record;

   procedure Decode_Data_Row
     (Payload : Octet_Array;
      Info    : out Data_Row_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 2
          and then Info.Columns_Offset = Payload'First + 2);

   procedure Next_Data_Column
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Value     : out Nullable_Span;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) then
               (Value.Is_Null or else Span_In_Bounds (Value.Span, Payload))
               and then
                 (if Has_More then
                    Remaining = Remaining'Old - 1
                    and then Cursor > Cursor'Old
                    and then Cursor <= Payload'Last + 1));

   --  ParameterDescription ('t').
   type Parameter_Description_Info is record
      Param_Count   : Natural      := 0;
      Params_Offset : Cursor_Index := 1;
   end record;

   procedure Decode_Parameter_Description
     (Payload : Octet_Array;
      Info    : out Parameter_Description_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 2
          and then Info.Params_Offset = Payload'First + 2);

   procedure Next_Param_OID
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Param_OID : out OID;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) and then Has_More then
               Remaining = Remaining'Old - 1
               and then Cursor = Cursor'Old + 4
               and then Cursor <= Payload'Last + 1);

   --  CopyInResponse ('G'), CopyOutResponse ('H'), CopyBothResponse ('W').
   type Copy_Response_Info is record
      Overall_Format : Format_Code  := Format_Text;
      Column_Count   : Natural      := 0;
      Formats_Offset : Cursor_Index := 1;
   end record;

   procedure Decode_Copy_Response
     (Payload : Octet_Array;
      Info    : out Copy_Response_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 3
          and then Info.Formats_Offset = Payload'First + 3);

   procedure Next_Copy_Column_Format
     (Payload   : Octet_Array;
      Cursor    : in out Cursor_Index;
      Remaining : in out Natural;
      Code      : out Format_Code;
      Has_More  : out Boolean;
      Status    : out Wire_Status)
     with Pre  => Payload'Length = 0
                  or else
                    (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1),
          Post =>
            (if Is_OK (Status) and then Has_More then
               Remaining = Remaining'Old - 1
               and then Cursor = Cursor'Old + 2
               and then Cursor <= Payload'Last + 1);

   --  CopyData ('d').
   procedure Decode_Copy_Data
     (Payload : Octet_Array;
      Data    : out Byte_Span;
      Status  : out Wire_Status)
     with Post =>
       Is_OK (Status)
       and then Span_In_Bounds (Data, Payload)
       and then Data.Length = Payload'Length;

   --  NotificationResponse ('A').
   type Notification_Info is record
      Sender_PID : Int32     := 0;
      Channel    : Byte_Span := Empty_Span;
      Payload    : Byte_Span := Empty_Span;
   end record;

   procedure Decode_Notification_Response
     (Payload : Octet_Array;
      Info    : out Notification_Info;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 6
          and then Span_In_Bounds (Info.Channel, Payload)
          and then Span_In_Bounds (Info.Payload, Payload));

   --  FunctionCallResponse ('V').
   procedure Decode_Function_Call_Response
     (Payload : Octet_Array;
      Value   : out Nullable_Span;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 4
          and then
            (Value.Is_Null or else Span_In_Bounds (Value.Span, Payload)));

end PG_Wire.Backend;
