--  Core protocol-agnostic outbound HTTP client types, validators, and URL
--  parser (RFC 9110 / RFC 9112 / RFC 9113).

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Fields;

package HTTP_Client.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   subtype Octet is HTTP2.Types.Octet;
   subtype Octet_Array is HTTP2.Types.Octet_Array;
   subtype UInt32 is HTTP2.Types.UInt32;
   subtype Port_Number is Positive range 1 .. 65_535;
   subtype HTTP_Status_Code is HTTP2.Fields.HTTP_Status_Code;

   type Protocol_Version is (Proto_HTTP_1_1, Proto_HTTP_2);

   type HTTP_Method is
     (Method_GET,
      Method_HEAD,
      Method_POST,
      Method_PUT,
      Method_DELETE,
      Method_PATCH,
      Method_OPTIONS);

   type Scheme_Kind is (Scheme_HTTP, Scheme_HTTPS);

   type Client_Status is
     (Status_OK,
      Status_Need_More_Data,
      Status_Buffer_Too_Small,
      Status_Invalid_Request,
      Status_Invalid_Header,
      Status_Invalid_URL,
      Status_Invalid_Response,
      Status_Body_Too_Large,
      Status_Too_Many_Headers,
      Status_Header_Too_Large,
      Status_Protocol_Error,
      Status_Stream_Reset,
      Status_GoAway,
      Status_Too_Many_Interim);

   Max_Host_Length   : constant Positive := 253;
   Max_Target_Length : constant Positive := 2_048;

   subtype Host_Length is Natural range 0 .. Max_Host_Length;
   subtype Target_Length is Natural range 0 .. Max_Target_Length;

   type Bounded_Host is record
      Data   : String (1 .. Max_Host_Length) := [others => ' '];
      Length : Host_Length                   := 0;
   end record;

   Empty_Host : constant Bounded_Host :=
     (Data => [others => ' '], Length => 0);

   type Bounded_Target is record
      Data   : String (1 .. Max_Target_Length) := [others => ' '];
      Length : Target_Length                   := 0;
   end record;

   Empty_Target : constant Bounded_Target :=
     (Data => [others => ' '], Length => 0);

   function Default_Port (S : Scheme_Kind) return Port_Number is
     (if S = Scheme_HTTPS then 443 else 80);

   function Method_String (M : HTTP_Method) return String is
     (case M is
        when Method_GET     => "GET",
        when Method_HEAD    => "HEAD",
        when Method_POST    => "POST",
        when Method_PUT     => "PUT",
        when Method_DELETE  => "DELETE",
        when Method_PATCH   => "PATCH",
        when Method_OPTIONS => "OPTIONS");

   function Scheme_String (S : Scheme_Kind) return String is
     (if S = Scheme_HTTPS then "https" else "http");

   --  RFC 9110 Section 5.6.2 token character (tchar).
   function Is_TChar (B : Octet) return Boolean;

   --  Strict header name validation: non-empty sequence of RFC 9110 tchars.
   --  Rejects CR, LF, NUL, SP, ':', and all CTLs.
   function Is_Valid_Header_Name (Name : Octet_Array) return Boolean
     with Post =>
       (if Is_Valid_Header_Name'Result then
          Name'Length in 1 .. HTTP2.HPACK.Max_Field_Name_Len);

   --  Strict header value validation: rejects CR, LF, NUL, and all CTLs
   --  other than HTAB (0x09).
   function Is_Valid_Header_Value (Value : Octet_Array) return Boolean
     with Post =>
       (if Is_Valid_Header_Value'Result then
          Value'Length <= HTTP2.HPACK.Max_Field_Value_Len);

   function Is_Valid_Host (H : Bounded_Host) return Boolean
     with Post =>
       (if Is_Valid_Host'Result then H.Length in 1 .. Max_Host_Length);

   --  Returns the bare hostname/address for DNS/socket resolution, stripping
   --  enclosing '[' and ']' on RFC 3986 IPv6 literals (e.g. "[::1]" -> "::1").
   function Unbracket_Host (H : Bounded_Host) return String
     with Pre  => Is_Valid_Host (H),
          Post => Unbracket_Host'Result'Length in 1 .. H.Length;

   function Is_Valid_Target (T : Bounded_Target) return Boolean
     with Post =>
       (if Is_Valid_Target'Result then T.Length in 1 .. Max_Target_Length);

   procedure Make_Host
     (S      : String;
      Host   : out Bounded_Host;
      Status : out Client_Status)
     with Post => (if Status = Status_OK then Is_Valid_Host (Host));

   procedure Make_Target
     (S      : String;
      Target : out Bounded_Target;
      Status : out Client_Status)
     with Post => (if Status = Status_OK then Is_Valid_Target (Target));

   type Request_Spec is record
      Method   : HTTP_Method            := Method_GET;
      Scheme   : Scheme_Kind            := Scheme_HTTP;
      Host     : Bounded_Host           := Empty_Host;
      Port     : Port_Number            := 80;
      Target   : Bounded_Target         := Empty_Target;
      Headers  : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Body_Len : Natural                := 0;
   end record;

   function Empty_Request return Request_Spec;

   function Is_Valid_Request (Req : Request_Spec) return Boolean
     with Post =>
       (if Is_Valid_Request'Result then
          Is_Valid_Host (Req.Host) and then Is_Valid_Target (Req.Target));

   procedure Add_Header
     (Req    : in out Request_Spec;
      Name   : String;
      Value  : String;
      Status : out Client_Status);

   type Response_Head is record
      Status_Code        : HTTP_Status_Code       := 200;
      Headers            : HTTP2.HPACK.Field_List :=
        HTTP2.HPACK.Empty_Field_List;
      Has_Content_Length : Boolean                := False;
      Content_Length     : UInt32                 := 0;
      Is_Chunked         : Boolean                := False;
      Connection_Close   : Boolean                := False;
   end record;

   function Empty_Response_Head return Response_Head is
     ((Status_Code        => 200,
       Headers            => HTTP2.HPACK.Empty_Field_List,
       Has_Content_Length => False,
       Content_Length     => 0,
       Is_Chunked         => False,
       Connection_Close   => False));

   function Has_Header
     (Headers : HTTP2.HPACK.Field_List;
      Name    : String) return Boolean;

   --  Case-insensitive ASCII header lookup.
   procedure Find_Header
     (Headers : HTTP2.HPACK.Field_List;
      Name    : String;
      Found   : out Boolean;
      Index   : out HTTP2.HPACK.Field_Index)
     with Post => (if Found then Index <= Headers.Count);

   --  Pure SPARK URL parser supporting http://host[:port][/path[?query]] and
   --  https://host[:port][/path[?query]]. Rejects CR/LF/NUL/userinfo/bad port.
   procedure Parse_URL
     (URL    : String;
      Scheme : out Scheme_Kind;
      Host   : out Bounded_Host;
      Port   : out Port_Number;
      Target : out Bounded_Target;
      Status : out Client_Status)
     with Post => (if Status = Status_OK then
                     Is_Valid_Host (Host) and then Is_Valid_Target (Target));

   --  Helper: case-insensitive comparison between an Octet_Array and String.
   function Equal_Ignore_Case
     (Buf : Octet_Array;
      Str : String) return Boolean;

end HTTP_Client.Types;
