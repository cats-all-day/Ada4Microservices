with HTTP2.HPACK_Huffman; use HTTP2.HPACK_Huffman;

package body HTTP2.HPACK
  with SPARK_Mode => On
is
   function Same_Octets
     (A     : Octet_Array;
      A_Len : Natural;
      B     : Octet_Array;
      B_Len : Natural) return Boolean
     with Pre => A_Len <= A'Length and then B_Len <= B'Length;

   function Same_Octets
     (A     : Octet_Array;
      A_Len : Natural;
      B     : Octet_Array;
      B_Len : Natural) return Boolean
   is
   begin
      if A_Len /= B_Len then
         return False;
      end if;
      for I in 0 .. A_Len - 1 loop
         if A (A'First + I) /= B (B'First + I) then
            return False;
         end if;
      end loop;
      return True;
   end Same_Octets;

   function Get_Field_Line
     (Fields : Field_List;
      Index  : Field_Index) return Field_Line
   is
      Res : Field_Line := Empty_Field;
   begin
      if Index > Fields.Count
        or else not Span_Valid (Fields.Spans (Index), Fields.Arena_Len)
      then
         return Res;
      end if;

      declare
         S : Field_Span renames Fields.Spans (Index);
      begin
         Res.Name_Len  := S.Name_Len;
         Res.Value_Len := S.Value_Len;
         for I in 1 .. S.Name_Len loop
            Res.Name (I) := Fields.Arena (S.Name_Offset + I);
         end loop;
         for I in 1 .. S.Value_Len loop
            Res.Value (I) := Fields.Arena (S.Value_Offset + I);
         end loop;
      end;
      return Res;
   end Get_Field_Line;

   procedure Append_Field
     (Fields : in out Field_List;
      Name   : Octet_Array;
      Value  : Octet_Array)
   is
      N_Off : constant Arena_Length_Type := Fields.Arena_Len;
      V_Off : constant Arena_Length_Type := N_Off + Name'Length;
   begin
      for I in 0 .. Name'Length - 1 loop
         Fields.Arena (N_Off + 1 + I) := Name (Name'First + I);
      end loop;
      for I in 0 .. Value'Length - 1 loop
         Fields.Arena (V_Off + 1 + I) := Value (Value'First + I);
      end loop;
      Fields.Arena_Len := V_Off + Value'Length;
      Fields.Count     := Fields.Count + 1;
      Fields.Spans (Fields.Count) :=
        (Name_Offset  => N_Off,
         Name_Len     => Name'Length,
         Value_Offset => V_Off,
         Value_Len    => Value'Length);
   end Append_Field;

   procedure Try_Append_Field
     (Fields : in out Field_List;
      Name   : Octet_Array;
      Value  : Octet_Array;
      OK     : out Boolean)
   is
   begin
      if not Can_Append (Fields, Name'Length, Value'Length) then
         OK := False;
         return;
      end if;
      Append_Field (Fields, Name, Value);
      OK := True;
   end Try_Append_Field;

   procedure Append_Field_String
     (Fields : in out Field_List;
      Name   : String;
      Value  : String)
   is
      N_Off : constant Arena_Length_Type := Fields.Arena_Len;
      V_Off : constant Arena_Length_Type := N_Off + Name'Length;
   begin
      for I in 0 .. Name'Length - 1 loop
         Fields.Arena (N_Off + 1 + I) :=
           Octet (Character'Pos (Name (Name'First + I)));
      end loop;
      for I in 0 .. Value'Length - 1 loop
         Fields.Arena (V_Off + 1 + I) :=
           Octet (Character'Pos (Value (Value'First + I)));
      end loop;
      Fields.Arena_Len := V_Off + Value'Length;
      Fields.Count     := Fields.Count + 1;
      Fields.Spans (Fields.Count) :=
        (Name_Offset  => N_Off,
         Name_Len     => Name'Length,
         Value_Offset => V_Off,
         Value_Len    => Value'Length);
   end Append_Field_String;

   procedure Try_Append_Field_String
     (Fields : in out Field_List;
      Name   : String;
      Value  : String;
      OK     : out Boolean)
   is
   begin
      if not Can_Append (Fields, Name'Length, Value'Length) then
         OK := False;
         return;
      end if;
      Append_Field_String (Fields, Name, Value);
      OK := True;
   end Try_Append_Field_String;

   procedure Append_Field_Line
     (Fields : in out Field_List;
      Item   : Field_Line)
   is
   begin
      Append_Field
        (Fields,
         Item.Name (1 .. Item.Name_Len),
         Item.Value (1 .. Item.Value_Len));
   end Append_Field_Line;

   procedure Try_Append_Field_Line
     (Fields : in out Field_List;
      Item   : Field_Line;
      OK     : out Boolean)
   is
   begin
      Try_Append_Field
        (Fields,
         Item.Name (1 .. Item.Name_Len),
         Item.Value (1 .. Item.Value_Len),
         OK);
   end Try_Append_Field_Line;

   function Make_Field_Line
     (Name  : Octet_Array;
      Value : Octet_Array) return Field_Line
   is
      Res : Field_Line := Empty_Field;
   begin
      Res.Name_Len  := Name'Length;
      Res.Value_Len := Value'Length;
      for I in 0 .. Name'Length - 1 loop
         Res.Name (1 + I) := Name (Name'First + I);
      end loop;
      for I in 0 .. Value'Length - 1 loop
         Res.Value (1 + I) := Value (Value'First + I);
      end loop;
      return Res;
   end Make_Field_Line;

   function Make_Field_From_String
     (Name  : String;
      Value : String) return Field_Line
   is
      Res : Field_Line := Empty_Field;
   begin
      Res.Name_Len  := Name'Length;
      Res.Value_Len := Value'Length;
      for I in 0 .. Name'Length - 1 loop
         Res.Name (1 + I) := Octet (Character'Pos (Name (Name'First + I)));
      end loop;
      for I in 0 .. Value'Length - 1 loop
         Res.Value (1 + I) := Octet (Character'Pos (Value (Value'First + I)));
      end loop;
      return Res;
   end Make_Field_From_String;

   function Prefix_Mask (Prefix : Prefix_Bits) return Octet
   is (case Prefix is
         when 1 => 1,
         when 2 => 3,
         when 3 => 7,
         when 4 => 15,
         when 5 => 31,
         when 6 => 63,
         when 7 => 127,
         when 8 => 255);

   procedure Encode_Integer
     (Value           : UInt32;
      Prefix          : Prefix_Bits;
      First_Byte_Mask : Octet;
      Output          : in out Octet_Array;
      Pos             : in out Natural;
      OK              : out Boolean)
   is
      Max_Octet  : constant Octet := Prefix_Mask (Prefix);
      Max_Prefix : constant UInt32 := UInt32 (Max_Octet);
      Rem_Val    : UInt32;
      Cur_Pos    : Natural := Pos;
   begin
      if Cur_Pos >= Output'Length then
         OK := False;
         return;
      end if;

      if Value < Max_Prefix then
         Output (Output'First + Cur_Pos) := First_Byte_Mask or Octet (Value);
         Pos := Cur_Pos + 1;
         OK  := True;
         return;
      end if;

      Output (Output'First + Cur_Pos) := First_Byte_Mask or Max_Octet;
      Cur_Pos := Cur_Pos + 1;
      Rem_Val := Value - Max_Prefix;

      while Rem_Val >= 128 loop
         pragma Loop_Invariant (Cur_Pos <= Output'Length);
         pragma Loop_Variant (Decreases => Rem_Val);

         if Cur_Pos >= Output'Length then
            OK := False;
            return;
         end if;
         Output (Output'First + Cur_Pos) :=
           Octet ((Rem_Val mod 128) + 128);
         Cur_Pos := Cur_Pos + 1;
         Rem_Val := Rem_Val / 128;
      end loop;

      if Cur_Pos >= Output'Length then
         OK := False;
         return;
      end if;
      Output (Output'First + Cur_Pos) := Octet (Rem_Val);
      Pos := Cur_Pos + 1;
      OK  := True;
   end Encode_Integer;

   procedure Decode_Integer
     (Input  : Octet_Array;
      Pos    : in out Natural;
      Prefix : Prefix_Bits;
      Value  : out UInt32;
      Status : out Protocol_Status)
   is
      use type Interfaces.Unsigned_64;

      Mask       : constant Octet := Prefix_Mask (Prefix);
      Cur_Pos    : Natural := Pos;
      First_Val  : UInt32;
      Acc        : Interfaces.Unsigned_64;
      Shift_Bits : Natural := 0;
      Next_Byte  : Octet;
      Contrib    : Interfaces.Unsigned_64;
   begin
      Value := 0;
      if Cur_Pos >= Input'Length then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      First_Val := UInt32 (Input (Input'First + Cur_Pos) and Mask);
      Cur_Pos   := Cur_Pos + 1;

      if First_Val < UInt32 (Mask) then
         Value  := First_Val;
         Pos    := Cur_Pos;
         Status := Status_OK;
         return;
      end if;

      Acc := Interfaces.Unsigned_64 (First_Val);
      loop
         pragma Loop_Invariant (Cur_Pos > Pos);
         pragma Loop_Invariant (Cur_Pos <= Input'Length);
         pragma Loop_Invariant (Shift_Bits in 0 | 7 | 14 | 21 | 28);
         pragma Loop_Invariant
           (Acc <= Interfaces.Unsigned_64 (UInt32'Last));
         pragma Loop_Variant (Decreases => Input'Length - Cur_Pos);

         if Cur_Pos >= Input'Length then
            Status := Make_Connection_Error (Err_Compression_Error);
            return;
         end if;

         Next_Byte := Input (Input'First + Cur_Pos);
         Cur_Pos   := Cur_Pos + 1;

         Contrib :=
           Interfaces.Shift_Left
             (Interfaces.Unsigned_64 (Next_Byte and 16#7F#), Shift_Bits);
         if Contrib > Interfaces.Unsigned_64 (UInt32'Last) - Acc then
            Status := Make_Connection_Error (Err_Compression_Error);
            return;
         end if;
         Acc := Acc + Contrib;

         exit when (Next_Byte and 16#80#) = 0;

         if Shift_Bits >= 28 then
            Status := Make_Connection_Error (Err_Compression_Error);
            return;
         end if;
         Shift_Bits := Shift_Bits + 7;
      end loop;

      Value  := UInt32 (Acc);
      Pos    := Cur_Pos;
      Status := Status_OK;
   end Decode_Integer;

   procedure Get_Static_Entry
     (Index      : Static_Index;
      Entry_Item : out Field_Line)
   is
   begin
      case Index is
         when 1  => Entry_Item := Make_Field_From_String (":authority", "");
         when 2  => Entry_Item := Make_Field_From_String (":method", "GET");
         when 3  => Entry_Item := Make_Field_From_String (":method", "POST");
         when 4  => Entry_Item := Make_Field_From_String (":path", "/");
         when 5  =>
            Entry_Item := Make_Field_From_String (":path", "/index.html");
         when 6  => Entry_Item := Make_Field_From_String (":scheme", "http");
         when 7  => Entry_Item := Make_Field_From_String (":scheme", "https");
         when 8  => Entry_Item := Make_Field_From_String (":status", "200");
         when 9  => Entry_Item := Make_Field_From_String (":status", "204");
         when 10 => Entry_Item := Make_Field_From_String (":status", "206");
         when 11 => Entry_Item := Make_Field_From_String (":status", "304");
         when 12 => Entry_Item := Make_Field_From_String (":status", "400");
         when 13 => Entry_Item := Make_Field_From_String (":status", "404");
         when 14 => Entry_Item := Make_Field_From_String (":status", "500");
         when 15 =>
            Entry_Item := Make_Field_From_String ("accept-charset", "");
         when 16 =>
            Entry_Item :=
              Make_Field_From_String ("accept-encoding", "gzip, deflate");
         when 17 =>
            Entry_Item := Make_Field_From_String ("accept-language", "");
         when 18 =>
            Entry_Item := Make_Field_From_String ("accept-ranges", "");
         when 19 => Entry_Item := Make_Field_From_String ("accept", "");
         when 20 =>
            Entry_Item :=
              Make_Field_From_String ("access-control-allow-origin", "");
         when 21 => Entry_Item := Make_Field_From_String ("age", "");
         when 22 => Entry_Item := Make_Field_From_String ("allow", "");
         when 23 =>
            Entry_Item := Make_Field_From_String ("authorization", "");
         when 24 =>
            Entry_Item := Make_Field_From_String ("cache-control", "");
         when 25 =>
            Entry_Item :=
              Make_Field_From_String ("content-disposition", "");
         when 26 =>
            Entry_Item := Make_Field_From_String ("content-encoding", "");
         when 27 =>
            Entry_Item := Make_Field_From_String ("content-language", "");
         when 28 =>
            Entry_Item := Make_Field_From_String ("content-length", "");
         when 29 =>
            Entry_Item := Make_Field_From_String ("content-location", "");
         when 30 =>
            Entry_Item := Make_Field_From_String ("content-range", "");
         when 31 => Entry_Item := Make_Field_From_String ("content-type", "");
         when 32 => Entry_Item := Make_Field_From_String ("cookie", "");
         when 33 => Entry_Item := Make_Field_From_String ("date", "");
         when 34 => Entry_Item := Make_Field_From_String ("etag", "");
         when 35 => Entry_Item := Make_Field_From_String ("expect", "");
         when 36 => Entry_Item := Make_Field_From_String ("expires", "");
         when 37 => Entry_Item := Make_Field_From_String ("from", "");
         when 38 => Entry_Item := Make_Field_From_String ("host", "");
         when 39 => Entry_Item := Make_Field_From_String ("if-match", "");
         when 40 =>
            Entry_Item := Make_Field_From_String ("if-modified-since", "");
         when 41 =>
            Entry_Item := Make_Field_From_String ("if-none-match", "");
         when 42 => Entry_Item := Make_Field_From_String ("if-range", "");
         when 43 =>
            Entry_Item :=
              Make_Field_From_String ("if-unmodified-since", "");
         when 44 =>
            Entry_Item := Make_Field_From_String ("last-modified", "");
         when 45 => Entry_Item := Make_Field_From_String ("link", "");
         when 46 => Entry_Item := Make_Field_From_String ("location", "");
         when 47 => Entry_Item := Make_Field_From_String ("max-forwards", "");
         when 48 =>
            Entry_Item :=
              Make_Field_From_String ("proxy-authenticate", "");
         when 49 =>
            Entry_Item :=
              Make_Field_From_String ("proxy-authorization", "");
         when 50 => Entry_Item := Make_Field_From_String ("range", "");
         when 51 => Entry_Item := Make_Field_From_String ("referer", "");
         when 52 => Entry_Item := Make_Field_From_String ("refresh", "");
         when 53 => Entry_Item := Make_Field_From_String ("retry-after", "");
         when 54 => Entry_Item := Make_Field_From_String ("server", "");
         when 55 => Entry_Item := Make_Field_From_String ("set-cookie", "");
         when 56 =>
            Entry_Item :=
              Make_Field_From_String ("strict-transport-security", "");
         when 57 =>
            Entry_Item := Make_Field_From_String ("transfer-encoding", "");
         when 58 => Entry_Item := Make_Field_From_String ("user-agent", "");
         when 59 => Entry_Item := Make_Field_From_String ("vary", "");
         when 60 => Entry_Item := Make_Field_From_String ("via", "");
         when 61 =>
            Entry_Item := Make_Field_From_String ("www-authenticate", "");
      end case;
   end Get_Static_Entry;

   function Span_Entry_Size (S : Dynamic_Span) return UInt32 is
     (UInt32 (S.Name_Len) + UInt32 (S.Value_Len) + Entry_Overhead);

   function Read_Dynamic_Entry
     (Ctx  : HPACK_Context;
      Slot : Dynamic_Slot_Index) return Field_Line;

   function Read_Dynamic_Entry
     (Ctx  : HPACK_Context;
      Slot : Dynamic_Slot_Index) return Field_Line
   is
      S   : Dynamic_Span renames Ctx.Entries (Slot);
      Res : Field_Line := Empty_Field;
   begin
      Res.Name_Len  := S.Name_Len;
      Res.Value_Len := S.Value_Len;
      for I in 0 .. S.Name_Len - 1 loop
         Res.Name (1 + I) :=
           Ctx.Arena ((S.Name_Offset + I) mod Max_Dynamic_Arena_Bytes);
      end loop;
      for I in 0 .. S.Value_Len - 1 loop
         Res.Value (1 + I) :=
           Ctx.Arena ((S.Value_Offset + I) mod Max_Dynamic_Arena_Bytes);
      end loop;
      return Res;
   end Read_Dynamic_Entry;

   function Dynamic_Slot
     (Ctx : HPACK_Context;
      K   : Dynamic_Slot_Index) return Dynamic_Slot_Index
   is (Dynamic_Slot_Index
         (((Ctx.Head_0 + Max_Dynamic_Entries - (K - 1))
           mod Max_Dynamic_Entries) + 1));

   function Init_Context return HPACK_Context is
      Ctx : HPACK_Context;
   begin
      return Ctx;
   end Init_Context;

   procedure Evict_Oldest (Ctx : in out HPACK_Context)
     with Pre  => Ctx.Count > 0,
          Post => Ctx.Count = Ctx.Count'Old - 1
                  and then Ctx.Max_Size = Ctx.Max_Size'Old
                  and then
                    Ctx.Protocol_Max_Size = Ctx.Protocol_Max_Size'Old;

   procedure Evict_Oldest (Ctx : in out HPACK_Context) is
      Oldest_Idx : constant Dynamic_Slot_Index :=
        Dynamic_Slot (Ctx, Ctx.Count);
      S          : Dynamic_Span renames Ctx.Entries (Oldest_Idx);
      Raw_Sz     : constant Natural := S.Name_Len + S.Value_Len;
      Sz         : constant UInt32 := Span_Entry_Size (S);
   begin
      if Sz <= Ctx.Current_Size then
         Ctx.Current_Size := Ctx.Current_Size - Sz;
      else
         Ctx.Current_Size := 0;
      end if;
      if Raw_Sz <= Ctx.Arena_Used then
         Ctx.Arena_Used := Ctx.Arena_Used - Raw_Sz;
      else
         Ctx.Arena_Used := 0;
      end if;
      Ctx.Count := Ctx.Count - 1;
   end Evict_Oldest;

   procedure Resize_Dynamic_Table
     (Ctx      : in out HPACK_Context;
      New_Size : UInt32)
   is
      Prot_Max : constant UInt32 := Ctx.Protocol_Max_Size;
   begin
      Ctx.Max_Size := New_Size;
      while Ctx.Count > 0 and then Ctx.Current_Size > Ctx.Max_Size loop
         pragma Loop_Invariant (Ctx.Max_Size = New_Size);
         pragma Loop_Invariant (Ctx.Protocol_Max_Size = Prot_Max);
         pragma Loop_Variant (Decreases => Ctx.Count);
         Evict_Oldest (Ctx);
      end loop;
      if Ctx.Current_Size > Ctx.Max_Size then
         Ctx.Current_Size := 0;
         Ctx.Arena_Used   := 0;
         Ctx.Count        := 0;
      end if;
   end Resize_Dynamic_Table;

   procedure Insert_Dynamic
     (Ctx  : in out HPACK_Context;
      Item : Field_Line)
   is
      Raw_Sz   : constant Natural := Item.Name_Len + Item.Value_Len;
      Sz       : constant UInt32 := Entry_Size (Item);
      Max_Sz   : constant UInt32 := Ctx.Max_Size;
      Prot_Max : constant UInt32 := Ctx.Protocol_Max_Size;
      N_Off    : Dynamic_Arena_Offset;
      V_Off    : Dynamic_Arena_Offset;
   begin
      --  RFC 7541 Section 4.4: If entry exceeds Max_Size or arena capacity,
      --  empty the table.
      if Sz > Ctx.Max_Size or else Raw_Sz > Max_Dynamic_Arena_Bytes then
         Ctx.Count        := 0;
         Ctx.Current_Size := 0;
         Ctx.Arena_Used   := 0;
         return;
      end if;

      while Ctx.Count > 0
        and then (Ctx.Current_Size > Ctx.Max_Size - Sz
                  or else Ctx.Count = Max_Dynamic_Entries
                  or else Ctx.Arena_Used > Max_Dynamic_Arena_Bytes - Raw_Sz)
      loop
         pragma Loop_Invariant (Ctx.Max_Size = Max_Sz);
         pragma Loop_Invariant (Ctx.Protocol_Max_Size = Prot_Max);
         pragma Loop_Variant (Decreases => Ctx.Count);
         Evict_Oldest (Ctx);
      end loop;

      if Ctx.Current_Size > Ctx.Max_Size - Sz
        or else Ctx.Count = Max_Dynamic_Entries
        or else Ctx.Arena_Used > Max_Dynamic_Arena_Bytes - Raw_Sz
      then
         Ctx.Count        := 0;
         Ctx.Current_Size := 0;
         Ctx.Arena_Used   := 0;
         return;
      end if;

      N_Off := Ctx.Arena_Head;
      for I in 0 .. Item.Name_Len - 1 loop
         Ctx.Arena ((N_Off + I) mod Max_Dynamic_Arena_Bytes) :=
           Item.Name (1 + I);
      end loop;

      V_Off := (N_Off + Item.Name_Len) mod Max_Dynamic_Arena_Bytes;
      for I in 0 .. Item.Value_Len - 1 loop
         Ctx.Arena ((V_Off + I) mod Max_Dynamic_Arena_Bytes) :=
           Item.Value (1 + I);
      end loop;

      Ctx.Arena_Head := (V_Off + Item.Value_Len) mod Max_Dynamic_Arena_Bytes;
      Ctx.Arena_Used := Ctx.Arena_Used + Raw_Sz;
      Ctx.Head_0     := (Ctx.Head_0 + 1) mod Max_Dynamic_Entries;
      Ctx.Entries (Ctx.Head_0 + 1) :=
        (Name_Offset  => N_Off,
         Name_Len     => Item.Name_Len,
         Value_Offset => V_Off,
         Value_Len    => Item.Value_Len);
      Ctx.Count        := Ctx.Count + 1;
      Ctx.Current_Size := Ctx.Current_Size + Sz;
   end Insert_Dynamic;

   procedure Lookup_Indexed
     (Ctx    : HPACK_Context;
      Index  : UInt32;
      Item   : out Field_Line;
      Status : out Protocol_Status)
   is
      Dyn_Idx : UInt32;
      Slot    : Dynamic_Slot_Index;
   begin
      Item := Empty_Field;
      if Index = 0 then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      if Index <= UInt32 (Static_Table_Size) then
         Get_Static_Entry (Static_Index (Index), Item);
         Status := Status_OK;
         return;
      end if;

      Dyn_Idx := Index - UInt32 (Static_Table_Size);
      if Dyn_Idx > UInt32 (Ctx.Count) then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Slot   := Dynamic_Slot (Ctx, Dynamic_Slot_Index (Dyn_Idx));
      Item   := Read_Dynamic_Entry (Ctx, Slot);
      Status := Status_OK;
   end Lookup_Indexed;

   procedure Notify_Settings_Table_Size_Change
     (Ctx              : in out HPACK_Context;
      New_Protocol_Max : UInt32;
      Min_Seen         : UInt32;
      For_Encoder      : Boolean)
   is
      Was_Pending : constant Boolean := Ctx.Pending_Size_Update_Req;
      Eff_Min     : constant UInt32 :=
        (if Min_Seen < New_Protocol_Max then Min_Seen else New_Protocol_Max);
   begin
      Ctx.Protocol_Max_Size := New_Protocol_Max;
      if Eff_Min < Ctx.Max_Size then
         Ctx.Pending_Size_Update_Req := True;
         if Eff_Min < Ctx.Pending_Min_Max_Size or else not Was_Pending then
            Ctx.Pending_Min_Max_Size := Eff_Min;
         end if;
         if For_Encoder then
            Resize_Dynamic_Table (Ctx, Eff_Min);
         end if;
      end if;
   end Notify_Settings_Table_Size_Change;

   procedure Decode_String
     (Input   : Octet_Array;
      Pos     : in out Natural;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural;
      Status  : out Protocol_Status)
     with Pre  => Pos <= Input'Length
                  and then Input'Length <= Natural (Max_Max_Frame_Size)
                  and then Out_Buf'Length <= Max_Field_Value_Len,
          Post => (if Is_OK (Status) then
                     Out_Len <= Out_Buf'Length
                     and then Pos > Pos'Old
                     and then Pos <= Input'Length
                   else
                     Status = Make_Connection_Error (Err_Compression_Error));

   procedure Decode_String
     (Input   : Octet_Array;
      Pos     : in out Natural;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural;
      Status  : out Protocol_Status)
   is
      Is_Huff : Boolean;
      Str_Len : UInt32;
      Stat    : Protocol_Status;
      Cur_Pos : Natural := Pos;
   begin
      Out_Buf := [others => 0];
      Out_Len := 0;

      if Cur_Pos >= Input'Length then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Is_Huff := (Input (Input'First + Cur_Pos) and 16#80#) /= 0;
      Decode_Integer (Input, Cur_Pos, 7, Str_Len, Stat);
      if not Is_OK (Stat) then
         Status := Stat;
         return;
      end if;

      if Str_Len > UInt32 (Input'Length - Cur_Pos) then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      declare
         Len_Nat : constant Natural := Natural (Str_Len);
      begin
         if Is_Huff then
            if Len_Nat = 0 then
               Out_Len := 0;
            else
               Huffman_Decode
                 (Input
                    (Input'First + Cur_Pos ..
                       Input'First + Cur_Pos + Len_Nat - 1),
                  Out_Buf, Out_Len, Stat);
               if not Is_OK (Stat) then
                  Status := Stat;
                  return;
               end if;
            end if;
         else
            if Len_Nat > Out_Buf'Length then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;
            for I in 0 .. Len_Nat - 1 loop
               Out_Buf (Out_Buf'First + I) :=
                 Input (Input'First + Cur_Pos + I);
            end loop;
            Out_Len := Len_Nat;
         end if;

         Pos    := Cur_Pos + Len_Nat;
         Status := Status_OK;
      end;
   end Decode_String;

   procedure Decode_Field_Block
     (Ctx    : in out HPACK_Context;
      Input  : Octet_Array;
      Fields : out Field_List;
      Status : out Protocol_Status)
   is
      Pos               : Natural := 0;
      Seen_Header_Field : Boolean := False;
      First_Byte        : Octet;
      Index_Val         : UInt32;
      Stat              : Protocol_Status;
      Item              : Field_Line;
      Name_Item         : Field_Line;
      Name_Buf          : Field_Name_Buffer;
      Name_Len          : Natural;
      Val_Buf           : Field_Value_Buffer;
      Val_Len           : Natural;
      Prefix_Len        : Prefix_Bits;
      Do_Index          : Boolean;
      Appended          : Boolean;
   begin
      Fields := Empty_Field_List;

      while Pos < Input'Length loop
         pragma Loop_Invariant (Context_Valid (Ctx));
         pragma Loop_Invariant (Field_List_Valid (Fields));
         pragma Loop_Invariant (Pos < Input'Length);
         pragma Loop_Variant (Decreases => Input'Length - Pos);

         First_Byte := Input (Input'First + Pos);

         --  RFC 7541 Section 6.3: Dynamic Table Size Update (001xxxxx).
         if (First_Byte and 16#E0#) = 16#20# then
            if Seen_Header_Field then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;

            Decode_Integer (Input, Pos, 5, Index_Val, Stat);
            if not Is_OK (Stat) or else Index_Val > Ctx.Protocol_Max_Size then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;

            Resize_Dynamic_Table (Ctx, Index_Val);
            if Ctx.Pending_Size_Update_Req
              and then Index_Val <= Ctx.Pending_Min_Max_Size
            then
               Ctx.Pending_Size_Update_Req := False;
               Ctx.Pending_Min_Max_Size    := Ctx.Protocol_Max_Size;
            end if;

         else
            --  RFC 9113 Section 4.3.1: After acknowledging a reduction to
            --  SETTINGS_HEADER_TABLE_SIZE, the next field block MUST start
            --  with a conformant Dynamic Table Size Update.
            if Ctx.Pending_Size_Update_Req then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;

            Seen_Header_Field := True;

            if (First_Byte and 16#80#) /= 0 then
               --  Section 6.1: Indexed Header Field (1xxxxxxx).
               Decode_Integer (Input, Pos, 7, Index_Val, Stat);
               if not Is_OK (Stat) then
                  Status := Stat;
                  return;
               end if;
               Lookup_Indexed (Ctx, Index_Val, Item, Stat);
               if not Is_OK (Stat) then
                  Status := Stat;
                  return;
               end if;
            else
               --  Literal Header Field representations.
               if (First_Byte and 16#C0#) = 16#40# then
                  Prefix_Len := 6;
                  Do_Index   := True;
               elsif (First_Byte and 16#F0#) = 16#00# then
                  Prefix_Len := 4;
                  Do_Index   := False;
               elsif (First_Byte and 16#F0#) = 16#10# then
                  Prefix_Len := 4;
                  Do_Index   := False;
               else
                  Status := Make_Connection_Error (Err_Compression_Error);
                  return;
               end if;

               Decode_Integer (Input, Pos, Prefix_Len, Index_Val, Stat);
               if not Is_OK (Stat) then
                  Status := Stat;
                  return;
               end if;

               if Index_Val = 0 then
                  Decode_String (Input, Pos, Name_Buf, Name_Len, Stat);
                  if not Is_OK (Stat) then
                     Status := Stat;
                     return;
                  end if;
                  Item.Name     := Name_Buf;
                  Item.Name_Len := Name_Len;
               else
                  Lookup_Indexed (Ctx, Index_Val, Name_Item, Stat);
                  if not Is_OK (Stat) then
                     Status := Stat;
                     return;
                  end if;
                  Item.Name     := Name_Item.Name;
                  Item.Name_Len := Name_Item.Name_Len;
               end if;

               Decode_String (Input, Pos, Val_Buf, Val_Len, Stat);
               if not Is_OK (Stat) then
                  Status := Stat;
                  return;
               end if;
               Item.Value     := Val_Buf;
               Item.Value_Len := Val_Len;

               if Do_Index then
                  Insert_Dynamic (Ctx, Item);
               end if;
            end if;

            Try_Append_Field_Line (Fields, Item, Appended);
            if not Appended then
               Status := Make_Connection_Error (Err_Compression_Error);
               return;
            end if;
         end if;
      end loop;

      --  Also enforce pending size update even for an empty field block.
      if Ctx.Pending_Size_Update_Req then
         Status := Make_Connection_Error (Err_Compression_Error);
         return;
      end if;

      Status := Status_OK;
   end Decode_Field_Block;

   procedure Find_Best_Match
     (Ctx        : HPACK_Context;
      Item       : Field_Line;
      Exact      : out Boolean;
      Best_Index : out Natural)
     with Pre => Context_Valid (Ctx);

   procedure Find_Best_Match
     (Ctx        : HPACK_Context;
      Item       : Field_Line;
      Exact      : out Boolean;
      Best_Index : out Natural)
   is
      Cand      : Field_Line;
      Name_Hit  : Natural := 0;
   begin
      for I in Static_Index loop
         Get_Static_Entry (I, Cand);
         if Same_Octets (Cand.Name, Cand.Name_Len, Item.Name, Item.Name_Len)
         then
            if Same_Octets
                 (Cand.Value, Cand.Value_Len, Item.Value, Item.Value_Len)
            then
               Exact      := True;
               Best_Index := I;
               return;
            elsif Name_Hit = 0 then
               Name_Hit := I;
            end if;
         end if;
      end loop;

      for K in 1 .. Ctx.Count loop
         Cand := Read_Dynamic_Entry (Ctx, Dynamic_Slot (Ctx, K));
         if Same_Octets (Cand.Name, Cand.Name_Len, Item.Name, Item.Name_Len)
         then
            if Same_Octets
                 (Cand.Value, Cand.Value_Len, Item.Value, Item.Value_Len)
            then
               Exact      := True;
               Best_Index := Static_Table_Size + K;
               return;
            elsif Name_Hit = 0 then
               Name_Hit := Static_Table_Size + K;
            end if;
         end if;
      end loop;

      Exact      := False;
      Best_Index := Name_Hit;
   end Find_Best_Match;

   procedure Encode_String
     (Data        : Octet_Array;
      Len         : Natural;
      Use_Huffman : Boolean;
      Output      : in out Octet_Array;
      Pos         : in out Natural;
      OK          : out Boolean)
     with Pre  => Len <= Data'Length
                  and then Len <= Max_Field_Value_Len
                  and then Pos <= Output'Length
                  and then Output'Length <= Natural (Max_Max_Frame_Size),
          Post => (if OK then Pos <= Output'Length);

   procedure Encode_String
     (Data        : Octet_Array;
      Len         : Natural;
      Use_Huffman : Boolean;
      Output      : in out Octet_Array;
      Pos         : in out Natural;
      OK          : out Boolean)
   is
      Huff_Buf : Octet_Array (1 .. Max_Field_Value_Len * 4);
      Huff_Len : Natural;
      Huff_OK  : Boolean;
      Int_OK   : Boolean;
   begin
      if Use_Huffman and then Len > 0 then
         Huffman_Encode
           (Data (Data'First .. Data'First + Len - 1),
            Huff_Buf, Huff_Len, Huff_OK);
         if Huff_OK and then Huff_Len < Len then
            Encode_Integer
              (UInt32 (Huff_Len), 7, 16#80#, Output, Pos, Int_OK);
            if not Int_OK or else Huff_Len > Output'Length - Pos then
               OK := False;
               return;
            end if;
            for I in 0 .. Huff_Len - 1 loop
               Output (Output'First + Pos + I) := Huff_Buf (1 + I);
            end loop;
            Pos := Pos + Huff_Len;
            OK  := True;
            return;
         end if;
      end if;

      Encode_Integer (UInt32 (Len), 7, 16#00#, Output, Pos, Int_OK);
      if not Int_OK or else Len > Output'Length - Pos then
         OK := False;
         return;
      end if;
      for I in 0 .. Len - 1 loop
         Output (Output'First + Pos + I) := Data (Data'First + I);
      end loop;
      Pos := Pos + Len;
      OK  := True;
   end Encode_String;

   procedure Encode_Field_Block
     (Ctx         : in out HPACK_Context;
      Fields      : Field_List;
      Use_Huffman : Boolean;
      Output      : out Octet_Array;
      Out_Len     : out Natural;
      OK          : out Boolean)
   is
      Pos        : Natural := 0;
      Int_OK     : Boolean;
      Str_OK     : Boolean;
      Exact      : Boolean;
      Best_Index : Natural;
      Item       : Field_Line;
   begin
      Output  := [others => 0];
      Out_Len := 0;

      if Ctx.Pending_Size_Update_Req then
         Encode_Integer
           (Ctx.Max_Size, 5, 16#20#, Output, Pos, Int_OK);
         if not Int_OK then
            OK := False;
            return;
         end if;
         Ctx.Pending_Size_Update_Req := False;
         Ctx.Pending_Min_Max_Size    := Ctx.Protocol_Max_Size;
      end if;

      for I in 1 .. Fields.Count loop
         pragma Loop_Invariant (Context_Valid (Ctx));
         pragma Loop_Invariant (Pos <= Output'Length);

         Item := Get_Field_Line (Fields, I);
         Find_Best_Match (Ctx, Item, Exact, Best_Index);

         if Exact then
            Encode_Integer
              (UInt32 (Best_Index), 7, 16#80#, Output, Pos, Int_OK);
            if not Int_OK then
               OK := False;
               return;
            end if;
         else
            Encode_Integer
              (UInt32 (Best_Index), 6, 16#40#, Output, Pos, Int_OK);
            if not Int_OK then
               OK := False;
               return;
            end if;

            if Best_Index = 0 then
               Encode_String
                 (Item.Name, Item.Name_Len, Use_Huffman, Output, Pos, Str_OK);
               if not Str_OK then
                  OK := False;
                  return;
               end if;
            end if;

            Encode_String
              (Item.Value, Item.Value_Len, Use_Huffman, Output, Pos, Str_OK);
            if not Str_OK then
               OK := False;
               return;
            end if;

            Insert_Dynamic (Ctx, Item);
         end if;
      end loop;

      Out_Len := Pos;
      OK      := True;
   end Encode_Field_Block;

end HTTP2.HPACK;
