--  Pure Sans-I/O static file path validation (strict traversal, null-byte,
--  encoding, and allowlist enforcement) and bounded chunked-streaming
--  metadata/descriptors for zero-whole-file-buffering outer runtimes.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types; use HTTP2_Router.Types;

package HTTP2_Router.Static_Files
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;

   Max_Extension_Length   : constant := 16;
   Max_Allowed_Extensions : constant := 16;

   subtype Ext_Length_Type is Natural range 0 .. Max_Extension_Length;
   subtype Ext_Index_Type is Positive range 1 .. Max_Extension_Length;
   subtype Ext_Buffer is HTTP2.Types.Octet_Array (Ext_Index_Type);

   type Bounded_Extension is record
      Data   : Ext_Buffer      := [others => 0];
      Length : Ext_Length_Type := 0;
   end record;

   Empty_Extension : constant Bounded_Extension :=
     (Data => [others => 0], Length => 0);

   function Make_Extension (S : String) return Bounded_Extension
     with Pre  => S'Length <= Max_Extension_Length,
          Post => Make_Extension'Result.Length = S'Length;

   subtype Ext_Count_Type is Natural range 0 .. Max_Allowed_Extensions;
   subtype Ext_Slot_Index is Positive range 1 .. Max_Allowed_Extensions;
   type Extension_List is array (Ext_Slot_Index) of Bounded_Extension;

   type Static_Mount_Config is record
      URL_Prefix         : Bounded_Path        :=
        (Data => [others => 0], Length => 0);
      Root_Name          : Bounded_Path        :=
        (Data => [others => 0], Length => 0);
      Default_Index      : Bounded_Path        :=
        (Data => [others => 0], Length => 0);
      Require_Allowlist  : Boolean             := True;
      Allowed_Extensions : Extension_List      :=
        [others => (Data => [others => 0], Length => 0)];
      Allowed_Ext_Count  : Ext_Count_Type      := 0;
      Max_File_Size      : Interfaces.Unsigned_64 := 64 * 1024 * 1024;
      Chunk_Size         : Stream_Chunk_Size   := Default_Stream_Chunk_Size;
      Default_Cache_Ctrl : Bounded_Header_Text :=
        (Data => [others => 0], Length => 0);
   end record;

   procedure Add_Allowed_Extension
     (Config : in out Static_Mount_Config;
      Ext    : String;
      OK     : out Boolean)
     with Pre  => Ext'Length <= Max_Extension_Length,
          Post => (if Config.Allowed_Ext_Count'Old < Max_Allowed_Extensions
                   then OK
                        and then Config.Allowed_Ext_Count =
                          Config.Allowed_Ext_Count'Old + 1
                   else not OK);

   --  Builds a default "/static" mount with common web asset allowlist.
   function Default_Web_Assets_Config return Static_Mount_Config;

   --  Formal path safety predicates exposed for callers and SPARK proofs.
   function Is_Safe_Byte (B : HTTP2.Types.Octet) return Boolean is
     (B in 16#20# .. 16#7E#
      and then B /= Character'Pos ('\')
      and then B /= Character'Pos (':')
      and then B /= Character'Pos ('%'));

   function Is_ASCII_Lower (B : HTTP2.Types.Octet) return HTTP2.Types.Octet is
     (if B in Character'Pos ('A') .. Character'Pos ('Z')
      then B + 32
      else B);

   function Is_Segment_Start
     (P   : Bounded_Path;
      Pos : Path_Index_Type) return Boolean
   is (Pos = 1
       or else (Pos <= P.Length
                and then P.Data (Pos - 1) = Character'Pos ('/')));

   function Is_Dot_At
     (P   : Bounded_Path;
      Pos : Path_Index_Type) return Boolean
   is (Pos <= P.Length
       and then P.Data (Pos) = Character'Pos ('.')
       and then (Pos = P.Length
                 or else P.Data (Pos + 1) = Character'Pos ('/')));

   function Is_Dot_Dot_At
     (P   : Bounded_Path;
      Pos : Path_Index_Type) return Boolean
   is (Pos < P.Length
       and then P.Data (Pos) = Character'Pos ('.')
       and then P.Data (Pos + 1) = Character'Pos ('.')
       and then (Pos + 1 = P.Length
                 or else P.Data (Pos + 2) = Character'Pos ('/')));

   function Has_Dot_Segment (P : Bounded_Path) return Boolean is
     (for some I in 1 .. P.Length =>
        Is_Segment_Start (P, I)
        and then (Is_Dot_At (P, I) or else Is_Dot_Dot_At (P, I)));

   function Has_Double_Slash (P : Bounded_Path) return Boolean is
     (P.Length >= 2
      and then (for some I in 1 .. P.Length - 1 =>
                  P.Data (I) = Character'Pos ('/')
                  and then P.Data (I + 1) = Character'Pos ('/')));

   function All_Bytes_Safe (P : Bounded_Path) return Boolean is
     (for all I in 1 .. P.Length => Is_Safe_Byte (P.Data (I)));

   function Is_Safe_Relative_Path (P : Bounded_Path) return Boolean is
     (P.Length >= 1
      and then P.Data (1) /= Character'Pos ('/')
      and then P.Data (P.Length) /= Character'Pos ('/')
      and then All_Bytes_Safe (P)
      and then not Has_Double_Slash (P)
      and then not Has_Dot_Segment (P));

   --  ASCII case-insensitive match of Ext against the suffix of Rel after the
   --  last '.' inside the final path segment.
   function Extension_Matches
     (Rel : Bounded_Path;
      Ext : Bounded_Extension) return Boolean;

   function Extension_Allowed
     (Config : Static_Mount_Config;
      Rel    : Bounded_Path) return Boolean
   is (for some I in 1 .. Config.Allowed_Ext_Count =>
         Extension_Matches (Rel, Config.Allowed_Extensions (I)));

   type Path_Validation_Status is
     (Path_Valid,
      Path_Outside_Prefix,
      Path_Traversal_Rejected,
      Path_Null_Byte_Rejected,
      Path_Invalid_Encoding,
      Path_Invalid_Character,
      Path_Extension_Forbidden,
      Path_Too_Long,
      Path_Empty);

   function Map_Path_Error_To_HTTP
     (Status : Path_Validation_Status) return HTTP_Status_Code
   is (case Status is
         when Path_Valid =>
            Status_200_OK,
         when Path_Traversal_Rejected | Path_Extension_Forbidden =>
            Status_403_Forbidden,
         when Path_Null_Byte_Rejected
            | Path_Invalid_Encoding
            | Path_Invalid_Character =>
            Status_400_Bad_Request,
         when Path_Too_Long =>
            Status_414_URI_Too_Long,
         when Path_Outside_Prefix | Path_Empty =>
            Status_404_Not_Found);

   --  Validates a raw HTTP request path against Config.URL_Prefix, rejects all
   --  traversal (raw or percent-encoded), null bytes, double-encoding, control
   --  characters, colons, backslashes, and forbidden extensions.
   procedure Resolve_Static_Path
     (Config        : Static_Mount_Config;
      Request_Path  : Bounded_Path;
      Path_Too_Long : Boolean;
      Relative_Path : out Bounded_Path;
      Status        : out Path_Validation_Status)
     with Post =>
       (if Status = Path_Valid then
          Is_Safe_Relative_Path (Relative_Path)
          and then (if Config.Require_Allowlist then
                      Extension_Allowed (Config, Relative_Path))
        else
          Relative_Path.Length = 0);

   function MIME_Type_For_Path (Rel : Bounded_Path) return String
     with Post => MIME_Type_For_Path'Result'First = 1
                  and then MIME_Type_For_Path'Result'Length in 1 .. 64;

   --  Metadata supplied by the outer runtime after stat()'ing Relative_Path
   --  under Root_Name. Zero filesystem I/O happens in this crate.
   type Static_File_Metadata is record
      Exists            : Boolean                := False;
      File_Size         : Interfaces.Unsigned_64 := 0;
      Has_ETag          : Boolean                := False;
      ETag              : Bounded_Header_Text    :=
        (Data => [others => 0], Length => 0);
      Has_Cache_Control : Boolean                := False;
      Cache_Control     : Bounded_Header_Text    :=
        (Data => [others => 0], Length => 0);
   end record;

   --  Bounded chunked-streaming descriptor emitted to the outer runtime.
   type Stream_Descriptor is record
      Valid          : Boolean                := False;
      Head_Only      : Boolean                := False;
      Root_Name      : Bounded_Path           :=
        (Data => [others => 0], Length => 0);
      Relative_Path  : Bounded_Path           :=
        (Data => [others => 0], Length => 0);
      Content_Type   : Bounded_Header_Text    :=
        (Data => [others => 0], Length => 0);
      Content_Length : Interfaces.Unsigned_64 := 0;
      Chunk_Size     : Stream_Chunk_Size      := Default_Stream_Chunk_Size;
      Bytes_Sent     : Interfaces.Unsigned_64 := 0;
      Has_ETag       : Boolean                := False;
      ETag           : Bounded_Header_Text    :=
        (Data => [others => 0], Length => 0);
      Has_Cache_Ctrl : Boolean                := False;
      Cache_Control  : Bounded_Header_Text    :=
        (Data => [others => 0], Length => 0);
   end record;

   function Descriptor_Valid (D : Stream_Descriptor) return Boolean is
     (if D.Valid then
        Is_Safe_Relative_Path (D.Relative_Path)
        and then D.Bytes_Sent <= D.Content_Length);

   type Descriptor_Status is
     (Desc_OK,
      Desc_Method_Not_Allowed,
      Desc_Not_Found,
      Desc_File_Too_Large);

   procedure Build_Stream_Descriptor
     (Config        : Static_Mount_Config;
      Method        : HTTP_Method;
      Relative_Path : Bounded_Path;
      Meta          : Static_File_Metadata;
      Descriptor    : out Stream_Descriptor;
      Headers       : out HTTP2.HPACK.Field_List;
      HTTP_Status   : out HTTP_Status_Code;
      Status        : out Descriptor_Status)
     with Pre  => Is_Safe_Relative_Path (Relative_Path),
          Post => Descriptor_Valid (Descriptor)
                  and then (if Status = Desc_OK then
                              Descriptor.Valid
                              and then HTTP_Status = Status_200_OK
                              and then Descriptor.Content_Length =
                                         Meta.File_Size
                              and then Descriptor.Bytes_Sent = 0
                              and then Descriptor.Chunk_Size =
                                         Config.Chunk_Size
                              and then Descriptor.Head_Only =
                                         (Method = Method_HEAD)
                            else
                              not Descriptor.Valid);

   --  Stateless fixed-chunk read plan respecting both Config.Chunk_Size and
   --  the HTTP/2 stream/connection send window.
   type Chunk_Plan is record
      Done     : Boolean                := True;
      Offset   : Interfaces.Unsigned_64 := 0;
      Length   : Natural                := 0;
      Is_Final : Boolean                := True;
   end record;

   procedure Next_Chunk_Plan
     (D                : Stream_Descriptor;
      Window_Available : Natural;
      Plan             : out Chunk_Plan)
     with Pre  => Descriptor_Valid (D),
          Post => Plan.Length <= D.Chunk_Size
                  and then Plan.Length <= Window_Available
                  and then Plan.Offset = D.Bytes_Sent
                  and then (if not Plan.Done then
                              Plan.Length > 0
                              and then Interfaces.Unsigned_64 (Plan.Length)
                                       <= D.Content_Length - Plan.Offset);

   procedure Advance_Stream
     (D          : in out Stream_Descriptor;
      Sent_Bytes : Natural)
     with Pre  => Descriptor_Valid (D)
                  and then D.Valid
                  and then not D.Head_Only
                  and then Interfaces.Unsigned_64 (Sent_Bytes)
                           <= D.Content_Length - D.Bytes_Sent,
          Post => Descriptor_Valid (D)
                  and then D.Valid
                  and then D.Bytes_Sent =
                    D.Bytes_Sent'Old + Interfaces.Unsigned_64 (Sent_Bytes)
                  and then D.Content_Length = D.Content_Length'Old
                  and then D.Relative_Path = D.Relative_Path'Old;

end HTTP2_Router.Static_Files;
