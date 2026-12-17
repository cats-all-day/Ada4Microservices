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

   Max_Field_Name_Len  : constant := 256;
   Max_Field_Value_Len : constant := 4_096;
   Max_Header_Fields   : constant := 64;

   subtype Field_Name_Length is Natural range 0 .. Max_Field_Name_Len;
   subtype Field_Value_Length is Natural range 0 .. Max_Field_Value_Len;
   subtype Field_Name_Buffer is Octet_Array (1 .. Max_Field_Name_Len);
   subtype Field_Value_Buffer is Octet_Array (1 .. Max_Field_Value_Len);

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
   type Field_Array is array (Field_Index) of Field_Line;

   type Field_List is record
      Items : Field_Array := [others => Empty_Field];
      Count : Field_Count := 0;
   end record;

   Empty_Field_List : constant Field_List :=
     (Items =>
        [others =>
           (Name      => [others => 0],
            Name_Len  => 0,
            Value     => [others => 0],
            Value_Len => 0)],
      Count => 0);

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

   --  RFC 7541 Section 4: Bounded Dynamic Table.
   Entry_Overhead      : constant := 32;
   Max_Dynamic_Entries : constant := 128;
   subtype Dynamic_Slot_Index is Positive range 1 .. Max_Dynamic_Entries;
   subtype Dynamic_Count_Type is Natural range 0 .. Max_Dynamic_Entries;
   subtype Ring_Head_Type is Natural range 0 .. Max_Dynamic_Entries - 1;
   type Dynamic_Entry_Array is array (Dynamic_Slot_Index) of Field_Line;

   type HPACK_Context is record
      Entries                    : Dynamic_Entry_Array :=
        [others => Empty_Field];
      Head_0                     : Ring_Head_Type      := 0;
      Count                      : Dynamic_Count_Type  := 0;
      Current_Size               : UInt32              := 0;
      Max_Size                   : UInt32              :=
        Default_Header_Table_Size;
      Protocol_Max_Size          : UInt32              :=
        Default_Header_Table_Size;
      Pending_Size_Update_Req    : Boolean             := False;
      Pending_Min_Max_Size       : UInt32              :=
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
