--  Core statically bounded HTTP/2 routing types, method sets, request-head
--  extraction, octet-buffer bridges to json_parser, and response header
--  builders.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Fields;
with JSON_Parser.Types;

package HTTP2_Router.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   subtype HTTP_Status_Code is HTTP2.Fields.HTTP_Status_Code;

   --  Static bounds ensuring zero heap allocation and overflow-free proofs.
   Max_Path_Length           : constant := 256;
   Max_Header_Text_Length    : constant := 256;
   Max_Routes                : constant := 64;
   Max_Request_Body_Size     : constant := 16_384;
   Max_Response_Body_Size    : constant := 16_384;

   subtype Request_Body_Len_Type is Natural range 0 .. Max_Request_Body_Size;
   subtype Response_Body_Len_Type is Natural range 0 .. Max_Response_Body_Size;

   subtype Path_Length_Type is Natural range 0 .. Max_Path_Length;
   subtype Path_Index_Type is Positive range 1 .. Max_Path_Length;
   subtype Path_Buffer is HTTP2.Types.Octet_Array (Path_Index_Type);

   subtype Header_Text_Length_Type is
     Natural range 0 .. Max_Header_Text_Length;
   subtype Header_Text_Index_Type is
     Positive range 1 .. Max_Header_Text_Length;
   subtype Header_Text_Buffer is
     HTTP2.Types.Octet_Array (Header_Text_Index_Type);

   --  HTTP status code constants used across routing, JSON glue, health, and
   --  pipeline middleware stages.
   Status_200_OK                     : constant HTTP_Status_Code := 200;
   Status_201_Created                : constant HTTP_Status_Code := 201;
   Status_204_No_Content             : constant HTTP_Status_Code := 204;
   Status_400_Bad_Request            : constant HTTP_Status_Code := 400;
   Status_401_Unauthorized           : constant HTTP_Status_Code := 401;
   Status_403_Forbidden              : constant HTTP_Status_Code := 403;
   Status_404_Not_Found              : constant HTTP_Status_Code := 404;
   Status_405_Method_Not_Allowed     : constant HTTP_Status_Code := 405;
   Status_413_Payload_Too_Large      : constant HTTP_Status_Code := 413;
   Status_414_URI_Too_Long           : constant HTTP_Status_Code := 414;
   Status_415_Unsupported_Media_Type : constant HTTP_Status_Code := 415;
   Status_422_Unprocessable_Entity   : constant HTTP_Status_Code := 422;
   Status_500_Internal_Server_Error  : constant HTTP_Status_Code := 500;
   Status_503_Service_Unavailable    : constant HTTP_Status_Code := 503;

   Default_Server_Name : constant String := "spark-http2-router";
   Content_Type_JSON   : constant String := "application/json";
   Content_Type_Text   : constant String := "text/plain; charset=utf-8";

   --  HTTP methods supported by the static route table.
   type HTTP_Method is
     (Method_Unknown,
      Method_GET,
      Method_HEAD,
      Method_POST,
      Method_PUT,
      Method_PATCH,
      Method_DELETE,
      Method_OPTIONS);

   subtype Standard_Method is HTTP_Method range Method_GET .. Method_OPTIONS;

   type Method_Set is array (Standard_Method) of Boolean;

   No_Methods : constant Method_Set := [others => False];

   GET_And_HEAD : constant Method_Set :=
     [Method_GET => True, Method_HEAD => True, others => False];

   function Single_Method (M : Standard_Method) return Method_Set is
     ([for S in Standard_Method => S = M]);

   function Allows_Method
     (Set : Method_Set;
      M   : HTTP_Method) return Boolean
   is (M in Standard_Method and then Set (M));

   function Union_Methods
     (A : Method_Set;
      B : Method_Set) return Method_Set
   is ([for S in Standard_Method => A (S) or else B (S)]);

   function Parse_Method (Raw : HTTP2.Types.Octet_Array) return HTTP_Method;

   function Method_Name (M : Standard_Method) return String
     with Post => Method_Name'Result'First = 1
                  and then Method_Name'Result'Length in 3 .. 7;

   --  Formats RFC 9110 Allow header value, e.g. "GET, HEAD, POST".
   --  Maximum length across all 7 standard methods is 47 bytes.
   procedure Format_Allow_Header
     (Allowed : Method_Set;
      Output  : out HTTP2.Types.Octet_Array;
      Out_Len : out Natural)
     with Pre  => Output'Length >= 64,
          Post => Out_Len <= Output'Length;

   function Format_Status_Code (Code : HTTP_Status_Code) return String
     with Post => Format_Status_Code'Result'First = 1
                  and then Format_Status_Code'Result'Length = 3;

   procedure Format_UInt64_Decimal
     (Value   : Interfaces.Unsigned_64;
      Output  : out HTTP2.Types.Octet_Array;
      Out_Len : out Natural)
     with Pre  => Output'Length >= 20,
          Post => Out_Len in 1 .. 20 and then Out_Len <= Output'Length;

   --  Bounded byte path storing normalized or raw request paths.
   type Bounded_Path is record
      Data   : Path_Buffer      := [others => 0];
      Length : Path_Length_Type := 0;
   end record;

   Empty_Path : constant Bounded_Path :=
     (Data => [others => 0], Length => 0);

   function Make_Path (S : String) return Bounded_Path
     with Pre  => S'Length <= Max_Path_Length,
          Post => Make_Path'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Path'Result.Data (I) =
                         HTTP2.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   function Paths_Equal
     (Left  : Bounded_Path;
      Right : Bounded_Path) return Boolean
   is (Left.Length = Right.Length
       and then
         (for all I in 1 .. Left.Length =>
            Left.Data (I) = Right.Data (I)));

   function Path_Matches_Slice
     (P     : Bounded_Path;
      Slice : HTTP2.Types.Octet_Array) return Boolean
   is (P.Length = Slice'Length
       and then
         (for all I in 1 .. P.Length =>
            P.Data (I) = Slice (Slice'First + I - 1)));

   --  Bounded header value text (e.g., Content-Type, ETag, Cache-Control).
   type Bounded_Header_Text is record
      Data   : Header_Text_Buffer      := [others => 0];
      Length : Header_Text_Length_Type := 0;
   end record;

   Empty_Header_Text : constant Bounded_Header_Text :=
     (Data => [others => 0], Length => 0);

   function Make_Header_Text (S : String) return Bounded_Header_Text
     with Pre  => S'Length <= Max_Header_Text_Length,
          Post => Make_Header_Text'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Header_Text'Result.Data (I) =
                         HTTP2.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Compact extracted HTTP/2 request metadata (avoids storing Field_List).
   type Request_Head is record
      Method                : HTTP_Method         := Method_Unknown;
      Path                  : Bounded_Path        := Empty_Path;
      Has_Query             : Boolean             := False;
      Query                 : Bounded_Path        := Empty_Path;
      Query_Too_Long        : Boolean             := False;
      Path_Too_Long         : Boolean             := False;
      Has_Content_Type      : Boolean             := False;
      Content_Type          : Bounded_Header_Text := Empty_Header_Text;
      Content_Type_Too_Long : Boolean             := False;
      Has_Content_Length    : Boolean             := False;
      Content_Length        : HTTP2.Types.UInt32  := 0;
      Content_Length_Bad    : Boolean             := False;
   end record;

   Empty_Request_Head : constant Request_Head :=
     (Method                => Method_Unknown,
      Path                  => (Data => [others => 0], Length => 0),
      Has_Query             => False,
      Query                 => (Data => [others => 0], Length => 0),
      Query_Too_Long        => False,
      Path_Too_Long         => False,
      Has_Content_Type      => False,
      Content_Type          => (Data => [others => 0], Length => 0),
      Content_Type_Too_Long => False,
      Has_Content_Length    => False,
      Content_Length        => 0,
      Content_Length_Bad    => False);

   --  Extracts :method, :path (stripping any ?query suffix), content-type,
   --  and content-length from an HTTP/2 header field list.
   procedure Extract_Request_Head
     (Fields : HTTP2.HPACK.Field_List;
      Head   : out Request_Head);

   --  Zero-allocation octet-array bridges between http2 and json_parser.
   procedure Copy_HTTP2_To_JSON
     (Src : HTTP2.Types.Octet_Array;
      Dst : out JSON_Parser.Types.Octet_Array;
      Len : Natural)
     with Pre  => Len <= Src'Length and then Len <= Dst'Length,
          Post =>
            (for all I in 0 .. Len - 1 =>
               Dst (Dst'First + I) = Src (Src'First + I));

   procedure Copy_JSON_To_HTTP2
     (Src : JSON_Parser.Types.Octet_Array;
      Dst : out HTTP2.Types.Octet_Array;
      Len : Natural)
     with Pre  => Len <= Src'Length and then Len <= Dst'Length,
          Post =>
            (for all I in 0 .. Len - 1 =>
               Dst (Dst'First + I) = Src (Src'First + I));

   procedure Copy_String_To_HTTP2
     (Src : String;
      Dst : out HTTP2.Types.Octet_Array)
     with Pre => Src'Length <= Dst'Length;

   --  HTTP/2 response header construction helpers.
   procedure Append_Header
     (Fields : in out HTTP2.HPACK.Field_List;
      Name   : String;
      Value  : String)
     with Pre  => HTTP2.HPACK.Can_Append (Fields, Name'Length, Value'Length),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len + Name'Length + Value'Length;

   procedure Append_Header_Octets
     (Fields : in out HTTP2.HPACK.Field_List;
      Name   : String;
      Value  : HTTP2.Types.Octet_Array)
     with Pre  => HTTP2.HPACK.Can_Append (Fields, Name'Length, Value'Length),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len + Name'Length + Value'Length;

   procedure Build_Basic_Response_Headers
     (Status       : HTTP_Status_Code;
      Content_Type : String;
      Body_Len     : Interfaces.Unsigned_64;
      Fields       : out HTTP2.HPACK.Field_List)
     with Pre  => Content_Type'Length <= HTTP2.HPACK.Max_Field_Value_Len,
          Post => Fields.Count = 4
                  and then Fields.Arena_Len <= 80 + Content_Type'Length;

   procedure Build_Method_Not_Allowed_Headers
     (Allowed      : Method_Set;
      Content_Type : String;
      Body_Len     : Interfaces.Unsigned_64;
      Fields       : out HTTP2.HPACK.Field_List)
     with Pre  => Content_Type'Length <= HTTP2.HPACK.Max_Field_Value_Len,
          Post => Fields.Count = 5
                  and then Fields.Arena_Len <= 149 + Content_Type'Length;

end HTTP2_Router.Types;
