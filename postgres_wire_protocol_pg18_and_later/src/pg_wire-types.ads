--  Core PostgreSQL Wire Protocol v3.2 (PG 18+) scalar types, buffer spans,
--  protocol versions, message tags, OIDs, format codes, and status types.

with Interfaces;
with Crypto.Types;

package PG_Wire.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_16;

   --  Network-byte-order integer primitives.
   subtype Octet is Crypto.Types.Octet;
   subtype UInt16 is Crypto.Types.UInt16;
   subtype UInt32 is Crypto.Types.UInt32;
   subtype UInt64 is Crypto.Types.UInt64;

   subtype Int8 is Interfaces.Integer_8;
   subtype Int16 is Interfaces.Integer_16;
   subtype Int32 is Interfaces.Integer_32;
   subtype Int64 is Interfaces.Integer_64;

   --  Bounded index space covering wire messages up to 16 MiB while ensuring
   --  overflow-free index arithmetic in SPARK proofs.
   Max_Buffer_Length : constant := Crypto.Types.Max_Buffer_Length;

   subtype Byte_Count is Crypto.Types.Byte_Count;
   subtype Byte_Index is Crypto.Types.Byte_Index;
   subtype Cursor_Index is Crypto.Types.Cursor_Index;

   subtype Octet_Array is Crypto.Types.Octet_Array;

   function "=" (Left, Right : Octet_Array) return Boolean
     renames Crypto.Types."=";

   function "&" (Left, Right : Octet_Array) return Octet_Array
     renames Crypto.Types."&";

   function "&" (Left : Octet_Array; Right : Octet) return Octet_Array
     renames Crypto.Types."&";

   function "&" (Left : Octet; Right : Octet_Array) return Octet_Array
     renames Crypto.Types."&";

   function "&" (Left, Right : Octet) return Octet_Array
     renames Crypto.Types."&";

   --  Zero-copy byte span referencing a slice inside a message buffer.
   type Byte_Span is record
      First  : Byte_Index := 1;
      Length : Byte_Count := 0;
   end record;

   function Span_In_Bounds
     (Span : Byte_Span;
      Data : Octet_Array) return Boolean
   is (Span.Length = 0
       or else
         (Span.First >= Data'First
          and then Span.First <= Data'Last
          and then Span.Length - 1 <= Data'Last - Span.First));

   --  Nullable wire value (Length = -1 on the wire means Is_Null = True).
   type Nullable_Span is record
      Is_Null : Boolean   := True;
      Span    : Byte_Span := (First => 1, Length => 0);
   end record;

   type Nullable_Span_Array is array (Positive range <>) of Nullable_Span;

   function Span_Equals
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Target : Octet_Array) return Boolean
     with Pre => Span_In_Bounds (Span, Buf);

   function Span_Starts_With
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Prefix : Octet_Array) return Boolean
     with Pre => Span_In_Bounds (Span, Buf);

   function From_String (S : String) return Octet_Array
     with Pre  => S'Length <= Max_Buffer_Length,
          Post => From_String'Result'First = 1
                  and then From_String'Result'Length = S'Length;

   --  Protocol version numbers (major in upper 16 bits, minor in lower 16).
   type Protocol_Version is record
      Major : UInt16 := 3;
      Minor : UInt16 := 2;
   end record;

   Protocol_Version_3_0         : constant Protocol_Version :=
     (Major => 3, Minor => 0);
   Protocol_Version_3_2         : constant Protocol_Version :=
     (Major => 3, Minor => 2);
   Protocol_Version_Reserved_3_1 : constant Protocol_Version :=
     (Major => 3, Minor => 1);
   Protocol_Version_Grease      : constant Protocol_Version :=
     (Major => 3, Minor => 9999);

   function Encode_Version (V : Protocol_Version) return UInt32 is
     (Interfaces.Shift_Left (UInt32 (V.Major), 16) or UInt32 (V.Minor));

   function Decode_Version (Raw : UInt32) return Protocol_Version is
     ((Major => UInt16 (Interfaces.Shift_Right (Raw, 16)),
       Minor => UInt16 (Raw and 16#FFFF#)));

   function Is_Supported_Version (V : Protocol_Version) return Boolean is
     (V.Major = 3 and then (V.Minor = 0 or else V.Minor = 2));

   --  Compare a client-requested protocol version against server capabilities
   --  without special-casing protocol greasing (e.g., 3.9999).
   procedure Negotiate_Version
     (Requested      : Protocol_Version;
      Accepted       : out Protocol_Version;
      Need_Negotiate : out Boolean;
      Supported      : out Boolean)
     with Post =>
       (if Supported then Is_Supported_Version (Accepted))
       and then
         (if Requested.Major /= 3 then
            not Supported and then not Need_Negotiate
          elsif Requested.Minor = 0 or else Requested.Minor = 2 then
            Supported and then not Need_Negotiate
            and then Accepted = Requested
          else
            Supported and then Need_Negotiate);

   --  Pre-startup special request codes (8-byte packets without type byte).
   Cancel_Request_Code : constant UInt32 := 80_877_102;  --  1234 << 16 | 5678
   SSL_Request_Code    : constant UInt32 := 80_877_103;  --  1234 << 16 | 5679
   GSSENC_Request_Code : constant UInt32 := 80_877_104;  --  1234 << 16 | 5680

   --  RFC 7301 ALPN protocol ID for direct TLS connections to PostgreSQL.
   ALPN_PostgreSQL : constant Octet_Array (1 .. 10) :=
     [16#70#, 16#6F#, 16#73#, 16#74#, 16#67#,
      16#72#, 16#65#, 16#73#, 16#71#, 16#6C#];

   SSL_Accept_Byte : constant Octet := Character'Pos ('S');
   SSL_Reject_Byte : constant Octet := Character'Pos ('N');
   GSS_Accept_Byte : constant Octet := Character'Pos ('G');
   GSS_Reject_Byte : constant Octet := Character'Pos ('N');

   --  Reserved prefix for protocol extension parameters in StartupMessage.
   Extension_Prefix : constant Octet_Array (1 .. 5) :=
     [16#5F#, 16#70#, 16#71#, 16#5F#, 16#2E#];  --  "_pq_."

   function Is_Extension_Parameter
     (Buf  : Octet_Array;
      Name : Byte_Span) return Boolean
     with Pre => Span_In_Bounds (Name, Buf);

   --  Protocol v3.2 variable-length query cancellation secret key (4..256B).
   Min_Cancel_Key_Length : constant := 4;
   Max_Cancel_Key_Length : constant := 256;

   subtype Cancel_Key_Length is
     Positive range Min_Cancel_Key_Length .. Max_Cancel_Key_Length;
   subtype Cancel_Key_Index is Positive range 1 .. Max_Cancel_Key_Length;
   type Cancel_Key_Bytes is array (Cancel_Key_Index) of Octet;

   type Cancel_Key is record
      Backend_PID : Int32             := 0;
      Key_Length  : Cancel_Key_Length := Min_Cancel_Key_Length;
      Key_Bytes   : Cancel_Key_Bytes  := [others => 0];
   end record;

   function Valid_Cancel_Key_Length
     (Len     : Natural;
      Version : Protocol_Version) return Boolean
   is (if Version = Protocol_Version_3_0 then
         Len = Min_Cancel_Key_Length
       elsif Version = Protocol_Version_3_2 then
         Len >= Min_Cancel_Key_Length and then Len <= Max_Cancel_Key_Length
       else
         False);

   function Is_Valid_Cancel_Key
     (Key     : Cancel_Key;
      Version : Protocol_Version) return Boolean
   is (Valid_Cancel_Key_Length (Key.Key_Length, Version));

   --  Frontend (Client -> Server) 1-byte message tags.
   Frontend_Tag_Bind          : constant Octet := Character'Pos ('B');
   Frontend_Tag_Close         : constant Octet := Character'Pos ('C');
   Frontend_Tag_Copy_Data     : constant Octet := Character'Pos ('d');
   Frontend_Tag_Copy_Done     : constant Octet := Character'Pos ('c');
   Frontend_Tag_Copy_Fail     : constant Octet := Character'Pos ('f');
   Frontend_Tag_Describe      : constant Octet := Character'Pos ('D');
   Frontend_Tag_Execute       : constant Octet := Character'Pos ('E');
   Frontend_Tag_Flush         : constant Octet := Character'Pos ('H');
   Frontend_Tag_Function_Call : constant Octet := Character'Pos ('F');
   Frontend_Tag_Parse         : constant Octet := Character'Pos ('P');
   Frontend_Tag_Password_SASL : constant Octet := Character'Pos ('p');
   Frontend_Tag_Query         : constant Octet := Character'Pos ('Q');
   Frontend_Tag_Sync          : constant Octet := Character'Pos ('S');
   Frontend_Tag_Terminate     : constant Octet := Character'Pos ('X');

   --  Backend (Server -> Client) 1-byte message tags.
   Backend_Tag_Authentication      : constant Octet := Character'Pos ('R');
   Backend_Tag_Backend_Key_Data    : constant Octet := Character'Pos ('K');
   Backend_Tag_Bind_Complete       : constant Octet := Character'Pos ('2');
   Backend_Tag_Close_Complete      : constant Octet := Character'Pos ('3');
   Backend_Tag_Command_Complete    : constant Octet := Character'Pos ('C');
   Backend_Tag_Copy_Data           : constant Octet := Character'Pos ('d');
   Backend_Tag_Copy_Done           : constant Octet := Character'Pos ('c');
   Backend_Tag_Copy_In_Response    : constant Octet := Character'Pos ('G');
   Backend_Tag_Copy_Out_Response   : constant Octet := Character'Pos ('H');
   Backend_Tag_Copy_Both_Response  : constant Octet := Character'Pos ('W');
   Backend_Tag_Data_Row            : constant Octet := Character'Pos ('D');
   Backend_Tag_Empty_Query         : constant Octet := Character'Pos ('I');
   Backend_Tag_Error_Response      : constant Octet := Character'Pos ('E');
   Backend_Tag_Function_Response   : constant Octet := Character'Pos ('V');
   Backend_Tag_Negotiate_Version   : constant Octet := Character'Pos ('v');
   Backend_Tag_No_Data             : constant Octet := Character'Pos ('n');
   Backend_Tag_Notice_Response     : constant Octet := Character'Pos ('N');
   Backend_Tag_Notification        : constant Octet := Character'Pos ('A');
   Backend_Tag_Param_Description   : constant Octet := Character'Pos ('t');
   Backend_Tag_Parameter_Status    : constant Octet := Character'Pos ('S');
   Backend_Tag_Parse_Complete      : constant Octet := Character'Pos ('1');
   Backend_Tag_Portal_Suspended    : constant Octet := Character'Pos ('s');
   Backend_Tag_Ready_For_Query     : constant Octet := Character'Pos ('Z');
   Backend_Tag_Row_Description     : constant Octet := Character'Pos ('T');

   --  PostgreSQL Object Identifiers (pg_type OIDs).
   subtype OID is UInt32;
   type OID_Array is array (Positive range <>) of OID;

   OID_Unspecified : constant OID := 0;
   OID_Bool        : constant OID := 16;
   OID_Bytea       : constant OID := 17;
   OID_Int8        : constant OID := 20;
   OID_Int2        : constant OID := 21;
   OID_Int4        : constant OID := 23;
   OID_Text        : constant OID := 25;
   OID_OID         : constant OID := 26;
   OID_JSON        : constant OID := 114;
   OID_Float4      : constant OID := 700;
   OID_Float8      : constant OID := 701;
   OID_Varchar     : constant OID := 1043;
   OID_Date        : constant OID := 1082;
   OID_Time        : constant OID := 1083;
   OID_Timestamp   : constant OID := 1114;
   OID_Timestamptz : constant OID := 1184;
   OID_Numeric     : constant OID := 1700;
   OID_Void        : constant OID := 2278;
   OID_UUID        : constant OID := 2950;
   OID_JSONB       : constant OID := 3802;

   --  Parameter and result column wire format codes.
   type Format_Code is (Format_Text, Format_Binary);
   type Format_Code_Array is array (Positive range <>) of Format_Code;

   function To_Wire (F : Format_Code) return Int16 is
     (case F is
        when Format_Text   => 0,
        when Format_Binary => 1);

   procedure From_Wire
     (Raw   : Int16;
      Code  : out Format_Code;
      Valid : out Boolean)
     with Post => Valid = (Raw = 0 or else Raw = 1);

   --  Describe / Close target object kind.
   type Target_Kind is (Target_Statement, Target_Portal);

   function To_Wire (T : Target_Kind) return Octet is
     (case T is
        when Target_Statement => Character'Pos ('S'),
        when Target_Portal    => Character'Pos ('P'));

   --  ReadyForQuery backend transaction status indicator.
   type Transaction_Status is
     (Tx_Idle, Tx_In_Transaction, Tx_Failed_Transaction);

   function To_Wire (T : Transaction_Status) return Octet is
     (case T is
        when Tx_Idle               => Character'Pos ('I'),
        when Tx_In_Transaction     => Character'Pos ('T'),
        when Tx_Failed_Transaction => Character'Pos ('E'));

   procedure From_Wire
     (Raw    : Octet;
      Status : out Transaction_Status;
      Valid  : out Boolean)
     with Post => Valid =
       (Raw = Character'Pos ('I')
        or else Raw = Character'Pos ('T')
        or else Raw = Character'Pos ('E'));

   --  Authentication request subtypes (tag 'R').
   type Auth_Kind is
     (Auth_Ok,
      Auth_Kerberos_V5,
      Auth_Cleartext_Password,
      Auth_MD5_Password,
      Auth_GSS,
      Auth_GSS_Continue,
      Auth_SSPI,
      Auth_SASL,
      Auth_SASL_Continue,
      Auth_SASL_Final);

   function To_Wire (A : Auth_Kind) return Int32 is
     (case A is
        when Auth_Ok                 => 0,
        when Auth_Kerberos_V5        => 2,
        when Auth_Cleartext_Password => 3,
        when Auth_MD5_Password       => 5,
        when Auth_GSS                => 7,
        when Auth_GSS_Continue       => 8,
        when Auth_SSPI               => 9,
        when Auth_SASL               => 10,
        when Auth_SASL_Continue      => 11,
        when Auth_SASL_Final         => 12);

   procedure From_Wire
     (Raw   : Int32;
      Kind  : out Auth_Kind;
      Valid : out Boolean)
     with Post => Valid =
       (Raw in 0 | 2 | 3 | 5 | 7 | 8 | 9 | 10 | 11 | 12);

   --  ErrorResponse / NoticeResponse field identification bytes.
   Err_Field_Severity          : constant Octet := Character'Pos ('S');
   Err_Field_Severity_Unloc    : constant Octet := Character'Pos ('V');
   Err_Field_Code              : constant Octet := Character'Pos ('C');
   Err_Field_Message           : constant Octet := Character'Pos ('M');
   Err_Field_Detail            : constant Octet := Character'Pos ('D');
   Err_Field_Hint              : constant Octet := Character'Pos ('H');
   Err_Field_Position          : constant Octet := Character'Pos ('P');
   Err_Field_Internal_Position : constant Octet := Character'Pos ('p');
   Err_Field_Internal_Query    : constant Octet := Character'Pos ('q');
   Err_Field_Where             : constant Octet := Character'Pos ('W');
   Err_Field_Schema_Name       : constant Octet := Character'Pos ('s');
   Err_Field_Table_Name        : constant Octet := Character'Pos ('t');
   Err_Field_Column_Name       : constant Octet := Character'Pos ('c');
   Err_Field_Data_Type_Name    : constant Octet := Character'Pos ('d');
   Err_Field_Constraint_Name   : constant Octet := Character'Pos ('n');
   Err_Field_File              : constant Octet := Character'Pos ('F');
   Err_Field_Line              : constant Octet := Character'Pos ('L');
   Err_Field_Routine           : constant Octet := Character'Pos ('R');

   --  Flat non-discriminated status for clean SPARK out-parameter proofs.
   type Error_Kind is
     (No_Error,
      Buffer_Too_Small,
      Need_More_Data,
      Message_Too_Large,
      Invalid_Frame_Length,
      Invalid_Tag,
      Invalid_Version,
      Unsupported_Version,
      Embedded_Null_Byte,
      Missing_Required_Parameter,
      Invalid_Parameter_Name,
      Invalid_Format_Code,
      Invalid_Format_Count,
      Invalid_Target_Kind,
      Invalid_Transaction_Status,
      Invalid_Auth_Code,
      Invalid_Cancel_Key_Length,
      Invalid_Copy_Format,
      Truncated_Message,
      Trailing_Bytes,
      Missing_Null_Terminator,
      Malformed_Payload,
      Buffer_Stuffing_Detected,
      Untrusted_Pre_Auth_Error,
      Invalid_Base64,
      Unsupported_SASL_Mechanism,
      SCRAM_Invalid_Nonce,
      SCRAM_Invalid_Iterations,
      SCRAM_Invalid_Salt,
      SCRAM_Auth_Failed,
      Invalid_Token,
      Protocol_State_Violation,
      Sync_Counter_Overflow);

   type Wire_Status is record
      Error  : Error_Kind := No_Error;
      Offset : Byte_Count := 0;
   end record;

   function Status_OK return Wire_Status is
     ((Error => No_Error, Offset => 0));

   function Make_Error
     (Err    : Error_Kind;
      Offset : Byte_Count := 0) return Wire_Status
   is ((Error => Err, Offset => Offset))
     with Pre => Err /= No_Error;

   function Is_OK (Status : Wire_Status) return Boolean is
     (Status.Error = No_Error);

end PG_Wire.Types;
