--  PostgreSQL Wire Protocol v3.2 (PG 18+) frontend (client -> server) message
--  encoders and startup/cancel packet inspection helpers.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;
with PG_Wire.Codec; use PG_Wire.Codec;

package PG_Wire.Frontend
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;

   subtype Row_Limit is Int32 range 0 .. Int32'Last;

   type Startup_Param is record
      Name  : Byte_Span := (First => 1, Length => 0);
      Value : Byte_Span := (First => 1, Length => 0);
   end record;

   type Startup_Param_Array is array (Positive range <>) of Startup_Param;

   type Startup_Packet_Kind is
     (Packet_Startup,
      Packet_SSL_Request,
      Packet_GSSENC_Request,
      Packet_Cancel_Request,
      Packet_Unknown);

   --  Pre-startup encryption and cancellation packets (no 1-byte tag).
   procedure Encode_SSL_Request
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 8
          and then Output'Length >= 8
          and then Decode_Int32 (Output, Output'First) = 8
          and then Decode_UInt32 (Output, Output'First + 4) =
                   SSL_Request_Code
        else
          Last = 0);

   procedure Encode_GSSENC_Request
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 8
          and then Output'Length >= 8
          and then Decode_Int32 (Output, Output'First) = 8
          and then Decode_UInt32 (Output, Output'First + 4) =
                   GSSENC_Request_Code
        else
          Last = 0);

   procedure Encode_Cancel_Request
     (Key     : Cancel_Key;
      Version : Protocol_Version;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Is_Valid_Cancel_Key (Key, Version)
          and then Last = 12 + Key.Key_Length
          and then Output'Length >= Last
          and then Decode_Int32 (Output, Output'First) = Int32 (Last)
          and then Decode_UInt32 (Output, Output'First + 4) =
                   Cancel_Request_Code
          and then Decode_Int32 (Output, Output'First + 8) =
                   Key.Backend_PID
        else
          Last = 0);

   --  StartupMessage with arbitrary parameters (including _pq_.* extensions).
   procedure Encode_Startup_Message
     (Version   : Protocol_Version;
      Params    : Startup_Param_Array;
      Param_Buf : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
     with Pre  => (for all I in Params'Range =>
                     Span_In_Bounds (Params (I).Name, Param_Buf)
                     and then Span_In_Bounds (Params (I).Value, Param_Buf)),
          Post =>
            (if Is_OK (Status) then
               Last >= 9
               and then Last <= Output'Length
               and then Decode_Int32 (Output, Output'First) = Int32 (Last)
               and then Decode_UInt32 (Output, Output'First + 4) =
                        Encode_Version (Version)
               and then Output (Output'First + Last - 1) = 0
             else
               Last = 0);

   --  Convenience startup packet builder defaulting to protocol v3.2.
   procedure Encode_Simple_Startup
     (User             : Octet_Array;
      Database         : Octet_Array;
      Application_Name : Octet_Array;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status;
      Version          : Protocol_Version := Protocol_Version_3_2)
     with Post =>
       (if Is_OK (Status) then
          User'Length > 0
          and then Last >= 9
          and then Last <= Output'Length
          and then Decode_Int32 (Output, Output'First) = Int32 (Last)
          and then Decode_UInt32 (Output, Output'First + 4) =
                   Encode_Version (Version)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   --  Graceful session termination ('X').
   procedure Encode_Terminate
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then Output (Output'First) = Frontend_Tag_Terminate
          and then Decode_Int32 (Output, Output'First + 1) = 4
        else
          Last = 0);

   --  Authentication responses (all share wire tag 'p').
   procedure Encode_Password_Message
     (Password : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 6
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Password_SASL
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   procedure Encode_SASL_Initial_Response
     (Mechanism        : Octet_Array;
      Initial_Data     : Octet_Array;
      Has_Initial_Data : Boolean;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Mechanism'Length > 0
          and then Last >= 11
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Password_SASL
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   procedure Encode_SASL_Response
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 5
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Password_SASL
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   procedure Encode_GSS_Response
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 5
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Password_SASL
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   --  Simple Query ('Q').
   procedure Encode_Query
     (SQL    : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 6
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Query
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   --  Extended Query: Parse ('P'), Bind ('B'), Describe ('D'), Execute ('E'),
   --  Close ('C'), Flush ('H'), Sync ('S').
   procedure Encode_Parse
     (Statement       : Octet_Array;
      Query           : Octet_Array;
      Param_Type_OIDs : OID_Array;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 9
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Parse
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   procedure Encode_Bind
     (Portal         : Octet_Array;
      Statement      : Octet_Array;
      Param_Formats  : Format_Code_Array;
      Param_Values   : Nullable_Span_Array;
      Param_Buf      : Octet_Array;
      Result_Formats : Format_Code_Array;
      Output         : in out Octet_Array;
      Last           : out Byte_Count;
      Status         : out Wire_Status)
     with Pre  => (for all I in Param_Values'Range =>
                     Param_Values (I).Is_Null
                     or else Span_In_Bounds (Param_Values (I).Span,
                                             Param_Buf)),
          Post =>
            (if Is_OK (Status) then
               Last >= 13
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Bind
               and then Decode_Int32 (Output, Output'First + 1) =
                        Int32 (Last - 1)
             else
               Last = 0);

   procedure Encode_Describe
     (Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 7
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Describe
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + 5) = To_Wire (Target)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   procedure Encode_Execute
     (Portal   : Octet_Array;
      Max_Rows : Row_Limit;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 10
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Execute
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Decode_Int32 (Output, Output'First + Last - 4) = Max_Rows
        else
          Last = 0);

   procedure Encode_Close
     (Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 7
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Close
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + 5) = To_Wire (Target)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   procedure Encode_Flush
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then Output (Output'First) = Frontend_Tag_Flush
          and then Decode_Int32 (Output, Output'First + 1) = 4
        else
          Last = 0);

   procedure Encode_Sync
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then Output (Output'First) = Frontend_Tag_Sync
          and then Decode_Int32 (Output, Output'First + 1) = 4
        else
          Last = 0);

   --  COPY sub-protocol: CopyData ('d'), CopyDone ('c'), CopyFail ('f').
   procedure Encode_Copy_Data
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 5
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Copy_Data
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   procedure Encode_Copy_Done
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then Output (Output'First) = Frontend_Tag_Copy_Done
          and then Decode_Int32 (Output, Output'First + 1) = 4
        else
          Last = 0);

   procedure Encode_Copy_Fail
     (Error_Msg : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 6
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Copy_Fail
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   --  Legacy FunctionCall ('F').
   procedure Encode_Function_Call
     (Function_OID  : OID;
      Arg_Formats   : Format_Code_Array;
      Arg_Values    : Nullable_Span_Array;
      Arg_Buf       : Octet_Array;
      Result_Format : Format_Code;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Wire_Status)
     with Pre  => (for all I in Arg_Values'Range =>
                     Arg_Values (I).Is_Null
                     or else Span_In_Bounds (Arg_Values (I).Span, Arg_Buf)),
          Post =>
            (if Is_OK (Status) then
               Last >= 15
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Function_Call
               and then Decode_Int32 (Output, Output'First + 1) =
                        Int32 (Last - 1)
             else
               Last = 0);

   --  Startup / SSL / GSS / Cancel packet inspection for round-trip checks
   --  and server/middleware routing.
   procedure Classify_Startup_Packet
     (Data    : Octet_Array;
      Kind    : out Startup_Packet_Kind;
      Version : out Protocol_Version;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length >= 8
          and then Kind /= Packet_Unknown);

   procedure Decode_Cancel_Request
     (Data   : Octet_Array;
      Key    : out Cancel_Key;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Data'Length >= 16
          and then Is_Valid_Cancel_Key (Key, Protocol_Version_3_2));

end PG_Wire.Frontend;
