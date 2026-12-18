--  Implementation of statically bounded typed parameter binding and
--  binary/text row column decoding.

with PG_Wire.Codec; use PG_Wire.Codec;

package body PG_Data.Values
  with SPARK_Mode => On
is

   procedure Append_Param_Bytes
     (Params   : in out Param_List;
      Type_OID : OID;
      Format   : Format_Code;
      Payload  : Octet_Array;
      Status   : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Append_Param_Bytes
     (Params   : in out Param_List;
      Type_OID : OID;
      Format   : Format_Code;
      Payload  : Octet_Array;
      Status   : out Data_Status)
   is
      Idx       : Param_Index;
      Start_Pos : Byte_Index;
   begin
      if Params.Count = Max_Params then
         Status := Data_Param_Limit_Exceeded;
         return;
      end if;

      if Payload'Length > Max_Param_Buffer - Params.Buf_Used then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Idx := Params.Count + 1;
      Params.OIDs (Idx)    := Type_OID;
      Params.Formats (Idx) := Format;

      if Payload'Length = 0 then
         Params.Values (Idx) :=
           (Is_Null => False, Span => (First => 1, Length => 0));
      else
         Start_Pos := Params.Buf_Used + 1;
         for K in 0 .. Payload'Length - 1 loop
            pragma Loop_Invariant
              (for all P in 1 .. Params.Count =>
                 Params.Values (P).Is_Null
                 or else Params.Values (P).Span.Length = 0
                 or else
                   (Params.Values (P).Span.First <= Params.Buf_Used
                    and then Params.Values (P).Span.Length - 1 <=
                               Params.Buf_Used
                               - Params.Values (P).Span.First));
            Params.Buf (Start_Pos + K) := Payload (Payload'First + K);
         end loop;
         Params.Buf_Used := Params.Buf_Used + Payload'Length;
         Params.Values (Idx) :=
           (Is_Null => False,
            Span    => (First => Start_Pos, Length => Payload'Length));
      end if;

      Params.Count := Idx;
      Status       := Data_OK;
   end Append_Param_Bytes;

   procedure Clear (Params : out Param_List) is
   begin
      Params.Count    := 0;
      Params.OIDs     := [others => OID_Unspecified];
      Params.Formats  := [others => Format_Binary];
      Params.Values   :=
        [others => (Is_Null => True, Span => (First => 1, Length => 0))];
      Params.Buf_Used := 0;
      Params.Buf      := [others => 0];
   end Clear;

   procedure Bind_Null
     (Params   : in out Param_List;
      Type_OID : OID;
      Status   : out Data_Status)
   is
      Idx : Param_Index;
   begin
      if Params.Count = Max_Params then
         Status := Data_Param_Limit_Exceeded;
         return;
      end if;

      Idx := Params.Count + 1;
      Params.OIDs (Idx)    := Type_OID;
      Params.Formats (Idx) := Format_Binary;
      Params.Values (Idx)  :=
        (Is_Null => True, Span => (First => 1, Length => 0));
      Params.Count         := Idx;
      Status               := Data_OK;
   end Bind_Null;

   procedure Bind_Bool
     (Params : in out Param_List;
      Value  : Boolean;
      Status : out Data_Status)
   is
      Raw : constant Octet_Array (1 .. 1) :=
        [1 => (if Value then 1 else 0)];
   begin
      Append_Param_Bytes (Params, OID_Bool, Format_Binary, Raw, Status);
   end Bind_Bool;

   procedure Bind_Int16
     (Params : in out Param_List;
      Value  : Int16;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 2) := [others => 0];
   begin
      Encode_Int16 (Raw, 1, Value);
      Append_Param_Bytes (Params, OID_Int2, Format_Binary, Raw, Status);
   end Bind_Int16;

   procedure Bind_Int32
     (Params : in out Param_List;
      Value  : Int32;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 4) := [others => 0];
   begin
      Encode_Int32 (Raw, 1, Value);
      Append_Param_Bytes (Params, OID_Int4, Format_Binary, Raw, Status);
   end Bind_Int32;

   procedure Bind_Int64
     (Params : in out Param_List;
      Value  : Int64;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 8) := [others => 0];
   begin
      Encode_Int64 (Raw, 1, Value);
      Append_Param_Bytes (Params, OID_Int8, Format_Binary, Raw, Status);
   end Bind_Int64;

   procedure Bind_OID
     (Params : in out Param_List;
      Value  : OID;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 4) := [others => 0];
   begin
      Encode_UInt32 (Raw, 1, Value);
      Append_Param_Bytes (Params, OID_OID, Format_Binary, Raw, Status);
   end Bind_OID;

   procedure Bind_Text
     (Params : in out Param_List;
      Value  : Octet_Array;
      Status : out Data_Status)
   is
   begin
      Append_Param_Bytes (Params, OID_Text, Format_Binary, Value, Status);
   end Bind_Text;

   procedure Bind_String
     (Params : in out Param_List;
      Value  : String;
      Status : out Data_Status)
   is
      Idx       : Param_Index;
      Start_Pos : Byte_Index;
   begin
      if Params.Count = Max_Params then
         Status := Data_Param_Limit_Exceeded;
         return;
      end if;

      if Value'Length > Max_Param_Buffer - Params.Buf_Used then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Idx := Params.Count + 1;
      Params.OIDs (Idx)    := OID_Text;
      Params.Formats (Idx) := Format_Binary;

      if Value'Length = 0 then
         Params.Values (Idx) :=
           (Is_Null => False, Span => (First => 1, Length => 0));
      else
         Start_Pos := Params.Buf_Used + 1;
         for K in 0 .. Value'Length - 1 loop
            pragma Loop_Invariant
              (for all P in 1 .. Params.Count =>
                 Params.Values (P).Is_Null
                 or else Params.Values (P).Span.Length = 0
                 or else
                   (Params.Values (P).Span.First <= Params.Buf_Used
                    and then Params.Values (P).Span.Length - 1 <=
                               Params.Buf_Used
                               - Params.Values (P).Span.First));
            Params.Buf (Start_Pos + K) :=
              Octet (Character'Pos (Value (Value'First + K)));
         end loop;
         Params.Buf_Used := Params.Buf_Used + Value'Length;
         Params.Values (Idx) :=
           (Is_Null => False,
            Span    => (First => Start_Pos, Length => Value'Length));
      end if;

      Params.Count := Idx;
      Status       := Data_OK;
   end Bind_String;

   procedure Bind_Ident
     (Params : in out Param_List;
      Value  : Bounded_Ident;
      Status : out Data_Status)
   is
   begin
      Append_Param_Bytes
        (Params, OID_Text, Format_Binary,
         Value.Data (1 .. Value.Length), Status);
   end Bind_Ident;

   procedure Bind_Bytea
     (Params : in out Param_List;
      Value  : Octet_Array;
      Status : out Data_Status)
   is
   begin
      Append_Param_Bytes (Params, OID_Bytea, Format_Binary, Value, Status);
   end Bind_Bytea;

   procedure Bind_UUID
     (Params : in out Param_List;
      Value  : UUID_Bytes;
      Status : out Data_Status)
   is
   begin
      Append_Param_Bytes (Params, OID_UUID, Format_Binary, Value, Status);
   end Bind_UUID;

   procedure Bind_Timestamp
     (Params : in out Param_List;
      Micros : Int64;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 8) := [others => 0];
   begin
      Encode_Int64 (Raw, 1, Micros);
      Append_Param_Bytes (Params, OID_Timestamp, Format_Binary, Raw, Status);
   end Bind_Timestamp;

   procedure Bind_Timestamptz
     (Params : in out Param_List;
      Micros : Int64;
      Status : out Data_Status)
   is
      Raw : Octet_Array (1 .. 8) := [others => 0];
   begin
      Encode_Int64 (Raw, 1, Micros);
      Append_Param_Bytes (Params, OID_Timestamptz, Format_Binary, Raw, Status);
   end Bind_Timestamptz;

   procedure Bind_Numeric_Text
     (Params     : in out Param_List;
      Text_Value : Octet_Array;
      Status     : out Data_Status)
   is
   begin
      Append_Param_Bytes
        (Params, OID_Numeric, Format_Text, Text_Value, Status);
   end Bind_Numeric_Text;

   --  Column lookup and text/binary decoding helpers.
   function Column_Format
     (Row : Row_View;
      Col : Column_Index) return Format_Code
   is (if Row.Has_Meta then Row.Meta (Col).Format else Format_Binary);

   procedure Check_Column_Access
     (Row        : Row_View;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Cell       : out Nullable_Span;
      Is_Null    : out Boolean;
      Proceed    : out Boolean;
      Status     : out Data_Status)
     with Post =>
       (if Proceed then
          Col <= Row.Column_Count
          and then not Cell.Is_Null
          and then not Is_Null
          and then Cell = Row.Values (Col)
          and then Status = Data_OK
        else
          (if Is_Null then Allow_Null and then Status = Data_OK
           else Status /= Data_OK));

   procedure Check_Column_Access
     (Row        : Row_View;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Cell       : out Nullable_Span;
      Is_Null    : out Boolean;
      Proceed    : out Boolean;
      Status     : out Data_Status)
   is
   begin
      Cell    := (Is_Null => True, Span => (First => 1, Length => 0));
      Is_Null := False;
      Proceed := False;

      if Col > Row.Column_Count then
         Status := Data_Column_Out_Of_Range;
         return;
      end if;

      Cell := Row.Values (Col);

      if Cell.Is_Null then
         if Allow_Null then
            Is_Null := True;
            Status  := Data_OK;
         else
            Status := Data_Unexpected_Null;
         end if;
         return;
      end if;

      Proceed := True;
      Status  := Data_OK;
   end Check_Column_Access;

   procedure Parse_Int64_Text
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Value  : out Int64;
      Status : out Data_Status)
     with Pre => Span_In_Bounds (Span, Buf);

   procedure Parse_Int64_Text
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Value  : out Int64;
      Status : out Data_Status)
   is
      Neg      : Boolean := False;
      Pos      : Byte_Count := 0;
      Acc      : Int64 := 0;
      Digit    : Int64;
      B        : Octet;
      Min_Div  : Int64;
   begin
      Value := 0;
      if Span.Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      B := Buf (Span.First);
      if B = Character'Pos ('-') then
         Neg := True;
         Pos := 1;
      elsif B = Character'Pos ('+') then
         Pos := 1;
      end if;

      if Pos >= Span.Length then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      --  Accumulate as negative Int64 so Int64'First parses cleanly without
      --  signed overflow.
      for K in Pos .. Span.Length - 1 loop
         pragma Loop_Invariant (Acc <= 0);
         B := Buf (Span.First + K);
         if B < Character'Pos ('0') or else B > Character'Pos ('9') then
            Status := Data_Type_Decode_Error;
            return;
         end if;

         Digit   := Int64 (B - Character'Pos ('0'));
         Min_Div := (Int64'First + Digit) / 10;
         if Acc < Min_Div then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Acc := Acc * 10 - Digit;
      end loop;

      if Neg then
         Value  := Acc;
         Status := Data_OK;
      else
         if Acc = Int64'First then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := -Acc;
         Status := Data_OK;
      end if;
   end Parse_Int64_Text;

   procedure Parse_UInt32_Text
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Value  : out UInt32;
      Status : out Data_Status)
     with Pre => Span_In_Bounds (Span, Buf);

   procedure Parse_UInt32_Text
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Value  : out UInt32;
      Status : out Data_Status)
   is
      Acc   : UInt32 := 0;
      Digit : UInt32;
      B     : Octet;
   begin
      Value := 0;
      if Span.Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      for K in 0 .. Span.Length - 1 loop
         B := Buf (Span.First + K);
         if B < Character'Pos ('0') or else B > Character'Pos ('9') then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Digit := UInt32 (B - Character'Pos ('0'));
         if Acc > (UInt32'Last - Digit) / 10 then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Acc := Acc * 10 + Digit;
      end loop;

      Value  := Acc;
      Status := Data_OK;
   end Parse_UInt32_Text;

   procedure Read_Bool
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Boolean;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
      B       : Octet;
   begin
      Value := False;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Bool
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Cell.Span.Length /= 1 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      B := Data (Cell.Span.First);
      if Format = Format_Binary then
         if B = 0 then
            Value  := False;
            Status := Data_OK;
         elsif B = 1 then
            Value  := True;
            Status := Data_OK;
         else
            Status := Data_Type_Decode_Error;
         end if;
      else
         if B = Character'Pos ('t') or else B = Character'Pos ('T') then
            Value  := True;
            Status := Data_OK;
         elsif B = Character'Pos ('f') or else B = Character'Pos ('F') then
            Value  := False;
            Status := Data_OK;
         else
            Status := Data_Type_Decode_Error;
         end if;
      end if;
   end Read_Bool;

   procedure Read_Int16
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int16;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
      Tmp     : Int64;
   begin
      Value := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Int2
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format = Format_Binary then
         if Cell.Span.Length /= 2 then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Decode_Int16 (Data, Cell.Span.First);
         Status := Data_OK;
      else
         Parse_Int64_Text (Data, Cell.Span, Tmp, Status);
         if Status /= Data_OK then
            return;
         end if;
         if Tmp < Int64 (Int16'First) or else Tmp > Int64 (Int16'Last) then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Int16 (Tmp);
         Status := Data_OK;
      end if;
   end Read_Int16;

   procedure Read_Int32
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int32;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
      Tmp     : Int64;
   begin
      Value := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Int4
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format = Format_Binary then
         if Cell.Span.Length /= 4 then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Decode_Int32 (Data, Cell.Span.First);
         Status := Data_OK;
      else
         Parse_Int64_Text (Data, Cell.Span, Tmp, Status);
         if Status /= Data_OK then
            return;
         end if;
         if Tmp < Int64 (Int32'First) or else Tmp > Int64 (Int32'Last) then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Int32 (Tmp);
         Status := Data_OK;
      end if;
   end Read_Int32;

   procedure Read_Int64
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int64;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
   begin
      Value := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Int8
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format = Format_Binary then
         if Cell.Span.Length /= 8 then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Decode_Int64 (Data, Cell.Span.First);
         Status := Data_OK;
      else
         Parse_Int64_Text (Data, Cell.Span, Value, Status);
      end if;
   end Read_Int64;

   procedure Read_OID
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out OID;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
   begin
      Value := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_OID
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format = Format_Binary then
         if Cell.Span.Length /= 4 then
            Status := Data_Type_Decode_Error;
            return;
         end if;
         Value  := Decode_UInt32 (Data, Cell.Span.First);
         Status := Data_OK;
      else
         Parse_UInt32_Text (Data, Cell.Span, Value, Status);
      end if;
   end Read_OID;

   procedure Read_Bytes
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out Octet_Array;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Proceed : Boolean;
   begin
      Dest := [others => 0];
      Len  := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;

      if Cell.Span.Length > Dest'Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Len := Cell.Span.Length;
      if Len > 0 then
         for K in 0 .. Len - 1 loop
            Dest (Dest'First + K) := Data (Cell.Span.First + K);
         end loop;
      end if;
      Status := Data_OK;
   end Read_Bytes;

   procedure Read_Text
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out String;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Proceed : Boolean;
   begin
      Dest := [others => ASCII.NUL];
      Len  := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Text
        and then Row.Meta (Col).Type_OID /= OID_Varchar
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Cell.Span.Length > Dest'Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Len := Cell.Span.Length;
      if Len > 0 then
         for K in 0 .. Len - 1 loop
            Dest (Dest'First + K) :=
              Character'Val (Data (Cell.Span.First + K));
         end loop;
      end if;
      Status := Data_OK;
   end Read_Text;

   procedure Read_Ident
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Bounded_Ident;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Proceed : Boolean;
   begin
      Value := Empty_Ident;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;

      if Cell.Span.Length > Max_Ident_Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Value.Length := Cell.Span.Length;
      if Cell.Span.Length > 0 then
         for K in 0 .. Cell.Span.Length - 1 loop
            Value.Data (1 + K) := Data (Cell.Span.First + K);
         end loop;
      end if;
      Status := Data_OK;
   end Read_Ident;

   procedure Read_UUID
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out UUID_Bytes;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
   begin
      Value := [others => 0];
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_UUID
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format /= Format_Binary or else Cell.Span.Length /= 16 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      for K in 0 .. 15 loop
         Value (1 + K) := Data (Cell.Span.First + K);
      end loop;
      Status := Data_OK;
   end Read_UUID;

   procedure Read_Timestamp
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Micros     : out Int64;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
   is
      Cell    : Nullable_Span;
      Format  : Format_Code;
      Proceed : Boolean;
   begin
      Micros := 0;
      Check_Column_Access
        (Row, Col, Allow_Null, Cell, Is_Null, Proceed, Status);
      if not Proceed then
         return;
      end if;
      Format := Column_Format (Row, Col);

      if Row.Has_Meta
        and then Row.Meta (Col).Type_OID /= OID_Unspecified
        and then Row.Meta (Col).Type_OID /= OID_Timestamp
        and then Row.Meta (Col).Type_OID /= OID_Timestamptz
      then
         Status := Data_Type_Mismatch;
         return;
      end if;

      if Format /= Format_Binary or else Cell.Span.Length /= 8 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      Micros := Decode_Int64 (Data, Cell.Span.First);
      Status := Data_OK;
   end Read_Timestamp;

end PG_Data.Values;
