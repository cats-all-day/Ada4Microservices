--  Pure SPARK Gold W3C Trace Context Level 1 (`traceparent`) parser,
--  validator, child-span generator, and formatter.
--
--  Supports version `00`:
--    "00-" <32 lowercase hex trace-id> "-" <16 lowercase hex parent-id>
--    "-" <2 lowercase hex trace-flags>  (55 bytes total)
--  Rejects version `ff`, unsupported versions, all-zero trace-id or
--  parent-id, uppercase hex, wrong delimiters, or malformed length/syntax.

with Interfaces;
with HTTP2.Types;
with HTTP_Client.Types;

package HTTP2_Webserver.Traceparent
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type HTTP2.Types.Octet_Array;

   Traceparent_Length    : constant Positive := 55;
   Trace_ID_Bytes_Len    : constant Positive := 16;
   Span_ID_Bytes_Len     : constant Positive := 8;
   Trace_ID_Hex_Len      : constant Positive := 32;
   Span_ID_Hex_Len       : constant Positive := 16;
   Max_Tracestate_Length : constant Positive := 512;

   Version_00   : constant HTTP2.Types.Octet := 16#00#;
   Version_FF   : constant HTTP2.Types.Octet := 16#FF#;
   Flag_Sampled : constant HTTP2.Types.Octet := 16#01#;

   subtype Trace_ID_Bytes is
     HTTP2.Types.Octet_Array (1 .. Trace_ID_Bytes_Len);
   subtype Span_ID_Bytes is
     HTTP2.Types.Octet_Array (1 .. Span_ID_Bytes_Len);
   subtype Trace_ID_Hex is String (1 .. Trace_ID_Hex_Len);
   subtype Span_ID_Hex is String (1 .. Span_ID_Hex_Len);
   subtype Traceparent_String is String (1 .. Traceparent_Length);
   subtype Tracestate_Length is Natural range 0 .. Max_Tracestate_Length;

   type Bounded_Tracestate is record
      Data   : String (1 .. Max_Tracestate_Length) := [others => ' '];
      Length : Tracestate_Length                   := 0;
   end record;

   Empty_Tracestate : constant Bounded_Tracestate :=
     (Data => [others => ' '], Length => 0);

   function Is_Valid_Tracestate_Byte (B : HTTP2.Types.Octet) return Boolean is
     ((B >= 16#20# and then B <= 16#7E#) or else B = 16#09#);

   function Is_Valid_Tracestate (TS : Bounded_Tracestate) return Boolean is
     (TS.Length > 0
      and then
        (for all I in 1 .. TS.Length =>
           Is_Valid_Tracestate_Byte
             (HTTP2.Types.Octet (Character'Pos (TS.Data (I))))));

   function Tracestate_To_String (TS : Bounded_Tracestate) return String is
     (TS.Data (1 .. TS.Length));

   type Trace_Context is record
      Valid     : Boolean           := False;
      Version   : HTTP2.Types.Octet := Version_00;
      Trace_ID  : Trace_ID_Bytes    := [others => 0];
      Parent_ID : Span_ID_Bytes     := [others => 0];
      Flags     : HTTP2.Types.Octet := 0;
   end record;

   Empty_Trace_Context : constant Trace_Context :=
     (Valid     => False,
      Version   => Version_00,
      Trace_ID  => [others => 0],
      Parent_ID => [others => 0],
      Flags     => 0);

   function Is_All_Zero (Buf : HTTP2.Types.Octet_Array) return Boolean is
     (for all I in Buf'Range => Buf (I) = 0);

   function Is_Lower_Hex_Byte (B : HTTP2.Types.Octet) return Boolean is
     ((B >= Character'Pos ('0') and then B <= Character'Pos ('9'))
      or else (B >= Character'Pos ('a') and then B <= Character'Pos ('f')));

   function Is_Lower_Hex_Char (C : Character) return Boolean is
     ((C in '0' .. '9') or else (C in 'a' .. 'f'));

   function Is_Valid_Context (Ctx : Trace_Context) return Boolean is
     (Ctx.Valid
      and then Ctx.Version = Version_00
      and then not Is_All_Zero (Ctx.Trace_ID)
      and then not Is_All_Zero (Ctx.Parent_ID));

   --  Parses a raw W3C traceparent header value (octets).
   procedure Parse
     (Raw : HTTP2.Types.Octet_Array;
      Ctx : out Trace_Context;
      OK  : out Boolean)
     with Post =>
       (if OK then Is_Valid_Context (Ctx)
        else not Ctx.Valid);

   --  Parses a raw W3C traceparent header value (Ada String).
   procedure Parse_String
     (Raw : String;
      Ctx : out Trace_Context;
      OK  : out Boolean)
     with Post =>
       (if OK then Is_Valid_Context (Ctx)
        else not Ctx.Valid);

   --  Mints a valid root trace context from caller-supplied entropy bytes
   --  (typically read from /dev/urandom at the I/O edge). If an all-zero
   --  entropy buffer is passed, the least-significant byte is set to 1 so
   --  the resulting IDs are guaranteed non-zero.
   procedure Make_Root
     (Trace_Entropy : Trace_ID_Bytes;
      Span_Entropy  : Span_ID_Bytes;
      Flags         : HTTP2.Types.Octet := Flag_Sampled;
      Ctx           : out Trace_Context)
     with Post =>
       Is_Valid_Context (Ctx)
       and then Ctx.Flags = Flags;

   --  Derives a child span context for an outbound request, preserving
   --  Trace_ID and Flags while replacing Parent_ID with fresh entropy.
   procedure Make_Child
     (Parent       : Trace_Context;
      Span_Entropy : Span_ID_Bytes;
      Child        : out Trace_Context)
     with Pre  => Is_Valid_Context (Parent),
          Post =>
            Is_Valid_Context (Child)
            and then Child.Trace_ID = Parent.Trace_ID
            and then Child.Flags = Parent.Flags;

   --  Formats a valid Trace_Context into canonical 55-char lowercase W3C
   --  traceparent syntax ("00-<32hex>-<16hex>-<2hex>").
   procedure Format
     (Ctx    : Trace_Context;
      Output : out Traceparent_String)
     with Pre  => Is_Valid_Context (Ctx),
          Post =>
            Output (1) = '0'
            and then Output (2) = '0'
            and then Output (3) = '-'
            and then Output (36) = '-'
            and then Output (53) = '-'
            and then (for all I in 4 .. 35 => Is_Lower_Hex_Char (Output (I)))
            and then (for all I in 37 .. 52 => Is_Lower_Hex_Char (Output (I)))
            and then Is_Lower_Hex_Char (Output (54))
            and then Is_Lower_Hex_Char (Output (55));

   procedure Format_Trace_ID
     (Ctx    : Trace_Context;
      Output : out Trace_ID_Hex)
     with Pre  => Is_Valid_Context (Ctx),
          Post => (for all I in Output'Range =>
                     Is_Lower_Hex_Char (Output (I)));

   procedure Format_Span_ID
     (Ctx    : Trace_Context;
      Output : out Span_ID_Hex)
     with Pre  => Is_Valid_Context (Ctx),
          Post => (for all I in Output'Range =>
                     Is_Lower_Hex_Char (Output (I)));

   --  Injects a `traceparent` header into an outbound HTTP_Client Request_Spec
   --  if one is not already explicitly present.
   procedure Inject_Header
     (Req : in out HTTP_Client.Types.Request_Spec;
      Ctx : Trace_Context;
      OK  : out Boolean)
     with Pre => Is_Valid_Context (Ctx);

   --  Parses and validates a bounded W3C `tracestate` header value (octets),
   --  trimming leading/trailing OWS (SP/HTAB) and rejecting empty, overlong,
   --  or non-printable/CTL bytes.
   procedure Parse_Tracestate
     (Raw : HTTP2.Types.Octet_Array;
      TS  : out Bounded_Tracestate;
      OK  : out Boolean)
     with Post =>
       (if OK then Is_Valid_Tracestate (TS) else TS.Length = 0);

   --  Parses and validates a bounded W3C `tracestate` header value (String).
   procedure Parse_Tracestate_String
     (Raw : String;
      TS  : out Bounded_Tracestate;
      OK  : out Boolean)
     with Post =>
       (if OK then Is_Valid_Tracestate (TS) else TS.Length = 0);

   --  Injects a `tracestate` header unchanged into an outbound HTTP_Client
   --  Request_Spec if one is not already explicitly present.
   procedure Inject_Tracestate_Header
     (Req : in out HTTP_Client.Types.Request_Spec;
      TS  : Bounded_Tracestate;
      OK  : out Boolean)
     with Pre => Is_Valid_Tracestate (TS);

end HTTP2_Webserver.Traceparent;
