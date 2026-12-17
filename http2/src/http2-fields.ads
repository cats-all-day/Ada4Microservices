--  RFC 9113 Section 8: HTTP/2 header, pseudo-header, trailer, Cookie,
--  content-length, and CONNECT message validation.

with Interfaces;
with HTTP2.Types; use HTTP2.Types;
with HTTP2.HPACK; use HTTP2.HPACK;

package HTTP2.Fields
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   subtype HTTP_Status_Code is Natural range 100 .. 599;

   type Validated_Request_Info is record
      Is_Connect         : Boolean := False;
      Is_Head            : Boolean := False;
      Has_Content_Length : Boolean := False;
      Content_Length     : UInt32  := 0;
   end record;

   type Validated_Response_Info is record
      Status_Code        : HTTP_Status_Code := 200;
      Is_Informational   : Boolean          := False;
      No_Content_Status  : Boolean          := False;
      Has_Content_Length : Boolean          := False;
      Content_Length     : UInt32           := 0;
   end record;

   function Octets_Equal_String
     (Buf : Octet_Array;
      Str : String) return Boolean
     with Post =>
       Octets_Equal_String'Result =
         (Buf'Length = Str'Length
          and then
            (for all I in 0 .. Buf'Length - 1 =>
               Buf (Buf'First + I) =
                 Octet (Character'Pos (Str (Str'First + I)))));

   function Octets_Equal_Ignore_ASCII_Case
     (A : Octet_Array;
      B : Octet_Array) return Boolean;

   --  RFC 9113 Section 8.2.1: Minimal mandatory field validation.
   function Is_Valid_Field_Name
     (Name                : Octet_Array;
      Allow_Leading_Colon : Boolean) return Boolean
     with Post =>
       (if Is_Valid_Field_Name'Result then Name'Length >= 1);

   function Is_Valid_Field_Value (Value : Octet_Array) return Boolean;

   --  RFC 9113 Section 8.2.2: Prohibited connection-specific header fields.
   function Is_Forbidden_Connection_Header
     (Name  : Octet_Array;
      Value : Octet_Array) return Boolean;

   --  RFC 9113 Section 8.1.1: Content-Length parsing & length matching.
   procedure Parse_Content_Length
     (Value  : Octet_Array;
      Length : out UInt32;
      Valid  : out Boolean);

   function Validate_Content_Length_Match
     (Has_CL             : Boolean;
      Expected_CL        : UInt32;
      Actual_Data_Bytes  : UInt32;
      No_Content_Message : Boolean) return Boolean
   is (not Has_CL
       or else No_Content_Message
       or else Actual_Data_Bytes = Expected_CL);

   --  RFC 9113 Section 8.3.1, 8.4, 8.5: Validate request / PUSH_PROMISE
   --  header section; malformed messages produce stream PROTOCOL_ERROR.
   procedure Validate_Request_Headers
     (Fields          : Field_List;
      Is_Push_Promise : Boolean;
      Stream          : Non_Zero_Stream_ID;
      Info            : out Validated_Request_Info;
      Status          : out Protocol_Status)
     with Post =>
       (if not Is_OK (Status) then
          Status = Make_Stream_Error (Stream, Err_Protocol_Error));

   --  RFC 9113 Section 8.3.2, 8.1, 8.6: Validate response header section.
   procedure Validate_Response_Headers
     (Fields     : Field_List;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Info       : out Validated_Response_Info;
      Status     : out Protocol_Status)
     with Post =>
       (if not Is_OK (Status) then
          Status = Make_Stream_Error (Stream, Err_Protocol_Error));

   --  RFC 9113 Section 8.1: Validate trailer section (END_STREAM required,
   --  zero pseudo-headers permitted).
   procedure Validate_Trailers
     (Fields     : Field_List;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Status     : out Protocol_Status)
     with Post =>
       (if not Is_OK (Status) then
          Status = Make_Stream_Error (Stream, Err_Protocol_Error));

   --  RFC 9113 Section 8.2.3: Concatenate multiple cookie fields with "; ".
   procedure Combine_Cookie_Headers
     (Fields  : Field_List;
      Output  : out Octet_Array;
      Out_Len : out Natural;
      OK      : out Boolean)
     with Pre  => Output'Length <= Natural (Max_Max_Frame_Size),
          Post => (if OK then Out_Len <= Output'Length);

end HTTP2.Fields;
