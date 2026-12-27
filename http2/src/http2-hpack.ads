--  RFC 7541 & RFC 9113 Section 4.3: HPACK header compression/decompression,
--  static table (61 entries), bounded dynamic table, and Section 4.3.1
--  Dynamic Table Size Update enforcement.

with Interfaces;
with HTTP2.Types; use HTTP2.Types;

package HTTP2.HPACK
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   Max_Field_Name_Len    : constant := 256;
   Max_Field_Value_Len   : constant := 4_096;
   Max_Header_Fields     : constant := 64;
   Max_Field_Arena_Bytes : constant := 16_384;

   subtype Field_Name_Length is Natural range 0 .. Max_Field_Name_Len;
   subtype Field_Value_Length is Natural range 0 .. Max_Field_Value_Len;
   subtype Field_Name_Buffer is Octet_Array (1 .. Max_Field_Name_Len);
   subtype Field_Value_Buffer is Octet_Array (1 .. Max_Field_Value_Len);
   subtype Arena_Length_Type is Natural range 0 .. Max_Field_Arena_Bytes;
   subtype Arena_Index_Type is Positive range 1 .. Max_Field_Arena_Bytes;
   subtype Arena_Buffer is Octet_Array (Arena_Index_Type);

   type Field_Line is record
      Name      : Field_Name_Buffer  := [others => 0];
      Name_Len  : Field_Name_Length  := 0;
      Value     : Field_Value_Buffer := [others => 0];
      Value_Len : Field_Value_Length := 0;
   end record;

   Empty_Field : constant Field_Line :=
     (Name      => [others => 0],
      Name_Len  => 0,
      Value     => [others => 0],
      Value_Len => 0);

   subtype Field_Index is Positive range 1 .. Max_Header_Fields;
   subtype Field_Count is Natural range 0 .. Max_Header_Fields;

   type Field_Span is record
      Name_Offset  : Arena_Length_Type  := 0;
      Name_Len     : Field_Name_Length  := 0;
      Value_Offset : Arena_Length_Type  := 0;
      Value_Len    : Field_Value_Length := 0;
   end record;

   Empty_Field_Span : constant Field_Span :=
     (Name_Offset  => 0,
      Name_Len     => 0,
      Value_Offset => 0,
      Value_Len    => 0);

   type Field_Span_Array is array (Field_Index) of Field_Span;

   --  Compact single-buffer header arena (~17 KB vs ~278 KB per-field array).
   type Field_List is record
      Spans     : Field_Span_Array  := [others => Empty_Field_Span];
      Count     : Field_Count       := 0;
      Arena     : Arena_Buffer      := [others => 0];
      Arena_Len : Arena_Length_Type := 0;
   end record;

   Empty_Field_List : constant Field_List :=
     (Spans     =>
        [others =>
           (Name_Offset  => 0,
            Name_Len     => 0,
            Value_Offset => 0,
            Value_Len    => 0)],
      Count     => 0,
      Arena     => [others => 0],
      Arena_Len => 0);

   function Span_Valid
     (S         : Field_Span;
      Arena_Len : Arena_Length_Type) return Boolean
   is (S.Name_Offset <= Arena_Len
       and then S.Name_Len <= Arena_Len - S.Name_Offset
       and then S.Value_Offset <= Arena_Len
       and then S.Value_Len <= Arena_Len - S.Value_Offset);

   function Field_List_Valid (Fields : Field_List) return Boolean
   is (for all I in 1 .. Fields.Count =>
         Span_Valid (Fields.Spans (I), Fields.Arena_Len));

   function Can_Append
     (Fields    : Field_List;
      Name_Len  : Natural;
      Value_Len : Natural) return Boolean
   is (Fields.Count < Max_Header_Fields
       and then Name_Len <= Max_Field_Name_Len
       and then Value_Len <= Max_Field_Value_Len
       and then Name_Len + Value_Len <=
                  Max_Field_Arena_Bytes - Fields.Arena_Len);

   function Field_Name_Len
     (Fields : Field_List;
      Index  : Field_Index) return Field_Name_Length
   is (if Index <= Fields.Count
       and then Span_Valid (Fields.Spans (Index), Fields.Arena_Len)
       then Fields.Spans (Index).Name_Len
       else 0);

   function Field_Value_Len
     (Fields : Field_List;
      Index  : Field_Index) return Field_Value_Length
   is (if Index <= Fields.Count
       and then Span_Valid (Fields.Spans (Index), Fields.Arena_Len)
       then Fields.Spans (Index).Value_Len
       else 0);

   function Field_Name
     (Fields : Field_List;
      Index  : Field_Index) return Octet_Array
   is (if Index <= Fields.Count
       and then Span_Valid (Fields.Spans (Index), Fields.Arena_Len)
       then Fields.Arena
              (Fields.Spans (Index).Name_Offset + 1 ..
               Fields.Spans (Index).Name_Offset +
                 Fields.Spans (Index).Name_Len)
       else Octet_Array'(1 .. 0 => 0))
     with Post =>
       Field_Name'Result'Length = Field_Name_Len (Fields, Index);

   function Field_Value
     (Fields : Field_List;
      Index  : Field_Index) return Octet_Array
   is (if Index <= Fields.Count
       and then Span_Valid (Fields.Spans (Index), Fields.Arena_Len)
       then Fields.Arena
              (Fields.Spans (Index).Value_Offset + 1 ..
               Fields.Spans (Index).Value_Offset +
                 Fields.Spans (Index).Value_Len)
       else Octet_Array'(1 .. 0 => 0))
     with Post =>
       Field_Value'Result'Length = Field_Value_Len (Fields, Index);

   function Get_Field_Line
     (Fields : Field_List;
      Index  : Field_Index) return Field_Line
     with Post =>
       Get_Field_Line'Result.Name_Len = Field_Name_Len (Fields, Index)
       and then
         Get_Field_Line'Result.Value_Len = Field_Value_Len (Fields, Index);

   procedure Append_Field
     (Fields : in out Field_List;
      Name   : Octet_Array;
      Value  : Octet_Array)
     with Pre  => Can_Append (Fields, Name'Length, Value'Length),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len + Name'Length + Value'Length
                  and then Span_Valid
                             (Fields.Spans (Fields.Count), Fields.Arena_Len)
                  and then (if Field_List_Valid (Fields'Old) then
                              Field_List_Valid (Fields));

   procedure Try_Append_Field
     (Fields : in out Field_List;
      Name   : Octet_Array;
      Value  : Octet_Array;
      OK     : out Boolean)
     with Post =>
       (if Can_Append (Fields'Old, Name'Length, Value'Length) then
          OK
          and then Fields.Count = Fields'Old.Count + 1
          and then Fields.Arena_Len =
                     Fields'Old.Arena_Len + Name'Length + Value'Length
          and then Span_Valid (Fields.Spans (Fields.Count), Fields.Arena_Len)
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields))
        else
          not OK
          and then Fields.Count = Fields'Old.Count
          and then Fields.Arena_Len = Fields'Old.Arena_Len
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields)));

   procedure Append_Field_String
     (Fields : in out Field_List;
      Name   : String;
      Value  : String)
     with Pre  => Can_Append (Fields, Name'Length, Value'Length),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len + Name'Length + Value'Length
                  and then Span_Valid
                             (Fields.Spans (Fields.Count), Fields.Arena_Len)
                  and then (if Field_List_Valid (Fields'Old) then
                              Field_List_Valid (Fields));

   procedure Try_Append_Field_String
     (Fields : in out Field_List;
      Name   : String;
      Value  : String;
      OK     : out Boolean)
     with Post =>
       (if Can_Append (Fields'Old, Name'Length, Value'Length) then
          OK
          and then Fields.Count = Fields'Old.Count + 1
          and then Fields.Arena_Len =
                     Fields'Old.Arena_Len + Name'Length + Value'Length
          and then Span_Valid (Fields.Spans (Fields.Count), Fields.Arena_Len)
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields))
        else
          not OK
          and then Fields.Count = Fields'Old.Count
          and then Fields.Arena_Len = Fields'Old.Arena_Len
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields)));

   procedure Append_Field_Line
     (Fields : in out Field_List;
      Item   : Field_Line)
     with Pre  => Can_Append (Fields, Item.Name_Len, Item.Value_Len),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len
                             + Item.Name_Len + Item.Value_Len
                  and then Span_Valid
                             (Fields.Spans (Fields.Count), Fields.Arena_Len)
                  and then (if Field_List_Valid (Fields'Old) then
                              Field_List_Valid (Fields));

   procedure Try_Append_Field_Line
     (Fields : in out Field_List;
      Item   : Field_Line;
      OK     : out Boolean)
     with Post =>
       (if Can_Append (Fields'Old, Item.Name_Len, Item.Value_Len) then
          OK
          and then Fields.Count = Fields'Old.Count + 1
          and then Fields.Arena_Len =
                     Fields'Old.Arena_Len + Item.Name_Len + Item.Value_Len
          and then Span_Valid (Fields.Spans (Fields.Count), Fields.Arena_Len)
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields))
        else
          not OK
          and then Fields.Count = Fields'Old.Count
          and then Fields.Arena_Len = Fields'Old.Arena_Len
          and then (if Field_List_Valid (Fields'Old) then
                      Field_List_Valid (Fields)));

   function Make_Field_Line
     (Name  : Octet_Array;
      Value : Octet_Array) return Field_Line
     with Pre => Name'Length <= Max_Field_Name_Len
                 and then Value'Length <= Max_Field_Value_Len,
          Post => Make_Field_Line'Result.Name_Len = Name'Length
                  and then Make_Field_Line'Result.Value_Len = Value'Length;

   function Make_Field_From_String
     (Name  : String;
      Value : String) return Field_Line
     with Pre => Name'Length <= Max_Field_Name_Len
                 and then Value'Length <= Max_Field_Value_Len,
          Post => Make_Field_From_String'Result.Name_Len = Name'Length
                  and then
                    Make_Field_From_String'Result.Value_Len = Value'Length;

   --  RFC 7541 Section 5.1: Prefix integer representation.
   subtype Prefix_Bits is Positive range 1 .. 8;

   procedure Encode_Integer
     (Value           : UInt32;
      Prefix          : Prefix_Bits;
      First_Byte_Mask : Octet;
      Output          : in out Octet_Array;
      Pos             : in out Natural;
      OK              : out Boolean)
     with Pre  => Pos <= Output'Length,
          Post => (if OK then Pos <= Output'Length else Pos = Pos'Old);

   procedure Decode_Integer
     (Input  : Octet_Array;
      Pos    : in out Natural;
      Prefix : Prefix_Bits;
      Value  : out UInt32;
      Status : out Protocol_Status)
     with Pre  => Pos <= Input'Length,
          Post => (if Is_OK (Status) then
                     Pos > Pos'Old and then Pos <= Input'Length
                   else
                     Status = Make_Connection_Error
                                (Err_Compression_Error));

   --  RFC 7541 Appendix A: Static Table (61 entries).
   Static_Table_Size : constant := 61;
   subtype Static_Index is Positive range 1 .. Static_Table_Size;

   procedure Get_Static_Entry
     (Index      : Static_Index;
      Entry_Item : out Field_Line);

   --  RFC 7541 Section 4: Compact Bounded Dynamic Table (~10.3 KB vs ~558 KB).
   Entry_Overhead          : constant := 32;
   Max_Dynamic_Entries     : constant := 128;
   Max_Dynamic_Arena_Bytes : constant := 8_192;

   subtype Dynamic_Slot_Index is Positive range 1 .. Max_Dynamic_Entries;
   subtype Dynamic_Count_Type is Natural range 0 .. Max_Dynamic_Entries;
   subtype Ring_Head_Type is Natural range 0 .. Max_Dynamic_Entries - 1;
   subtype Dynamic_Arena_Offset is
     Natural range 0 .. Max_Dynamic_Arena_Bytes - 1;
   subtype Dynamic_Arena_Length is Natural range 0 .. Max_Dynamic_Arena_Bytes;
   subtype Dynamic_Arena_Buffer is Octet_Array (Dynamic_Arena_Offset);

   type Dynamic_Span is record
      Name_Offset  : Dynamic_Arena_Offset := 0;
      Name_Len     : Field_Name_Length    := 0;
      Value_Offset : Dynamic_Arena_Offset := 0;
      Value_Len    : Field_Value_Length   := 0;
   end record;

   Empty_Dynamic_Span : constant Dynamic_Span :=
     (Name_Offset  => 0,
      Name_Len     => 0,
      Value_Offset => 0,
      Value_Len    => 0);

   type Dynamic_Entry_Array is array (Dynamic_Slot_Index) of Dynamic_Span;

   type HPACK_Context is record
      Entries                    : Dynamic_Entry_Array  :=
        [others => Empty_Dynamic_Span];
      Arena                      : Dynamic_Arena_Buffer := [others => 0];
      Arena_Head                 : Dynamic_Arena_Offset := 0;
      Arena_Used                 : Dynamic_Arena_Length := 0;
      Head_0                     : Ring_Head_Type       := 0;
      Count                      : Dynamic_Count_Type   := 0;
      Current_Size               : UInt32               := 0;
      Max_Size                   : UInt32               :=
        Default_Header_Table_Size;
      Protocol_Max_Size          : UInt32               :=
        Default_Header_Table_Size;
      Pending_Size_Update_Req    : Boolean              := False;
      Pending_Min_Max_Size       : UInt32               :=
        Default_Header_Table_Size;
   end record;

   function Context_Valid (Ctx : HPACK_Context) return Boolean is
     (Ctx.Current_Size <= Ctx.Max_Size)
     with Ghost;

   function Init_Context return HPACK_Context
     with Post => Context_Valid (Init_Context'Result);

   function Entry_Size (Item : Field_Line) return UInt32 is
     (UInt32 (Item.Name_Len) + UInt32 (Item.Value_Len) + Entry_Overhead);

   procedure Resize_Dynamic_Table
     (Ctx      : in out HPACK_Context;
      New_Size : UInt32)
     with Pre  => Context_Valid (Ctx),
          Post => Context_Valid (Ctx)
                  and then Ctx.Max_Size = New_Size
                  and then
                    Ctx.Protocol_Max_Size = Ctx.Protocol_Max_Size'Old;

   procedure Insert_Dynamic
     (Ctx  : in out HPACK_Context;
      Item : Field_Line)
     with Pre  => Context_Valid (Ctx),
          Post => Context_Valid (Ctx);

   procedure Lookup_Indexed
     (Ctx    : HPACK_Context;
      Index  : UInt32;
      Item   : out Field_Line;
      Status : out Protocol_Status)
     with Pre  => Context_Valid (Ctx),
          Post => (if not Is_OK (Status) then
                     Status = Make_Connection_Error (Err_Compression_Error));

   --  RFC 9113 Section 4.3.1: Notify encoder/decoder when a peer
   --  SETTINGS_HEADER_TABLE_SIZE reduction is acknowledged.
   procedure Notify_Settings_Table_Size_Change
     (Ctx              : in out HPACK_Context;
      New_Protocol_Max : UInt32;
      Min_Seen         : UInt32;
      For_Encoder      : Boolean)
     with Pre  => Context_Valid (Ctx),
          Post => Context_Valid (Ctx)
                  and then Ctx.Protocol_Max_Size = New_Protocol_Max;

   procedure Decode_Field_Block
     (Ctx    : in out HPACK_Context;
      Input  : Octet_Array;
      Fields : out Field_List;
      Status : out Protocol_Status)
     with Pre  => Context_Valid (Ctx)
                  and then Input'Length <= Natural (Max_Max_Frame_Size),
          Post => Context_Valid (Ctx)
                  and then Field_List_Valid (Fields)
                  and then (if not Is_OK (Status) then
                              Status = Make_Connection_Error
                                         (Err_Compression_Error));

   procedure Encode_Field_Block
     (Ctx         : in out HPACK_Context;
      Fields      : Field_List;
      Use_Huffman : Boolean;
      Output      : out Octet_Array;
      Out_Len     : out Natural;
      OK          : out Boolean)
     with Pre  => Context_Valid (Ctx)
                  and then Output'Length <= Natural (Max_Max_Frame_Size),
          Post => Context_Valid (Ctx)
                  and then (if OK then Out_Len <= Output'Length);

end HTTP2.HPACK;
