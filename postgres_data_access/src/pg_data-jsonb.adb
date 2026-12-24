--  Implementation of PostgreSQL JSONB wire codec and typed record bridge.

with JSON_Parser.Reader;
with JSON_Binder.Codec;

package body PG_Data.JSONB
  with SPARK_Mode => On
is

   procedure Validate_JSON_Payload
     (JSON_Bytes : Octet_Array;
      Valid      : out Boolean;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
      Len : constant Natural := JSON_Bytes'Length;
   begin
      if Len = 0 then
         Valid := False;
         return;
      end if;

      declare
         Buf    : JSON_Parser.Types.Octet_Array (1 .. Len) := [others => 0];
         Status : JSON_Parser.Types.Parse_Status;
      begin
         for K in 0 .. Len - 1 loop
            Buf (1 + K) := JSON_Bytes (JSON_Bytes'First + K);
         end loop;
         JSON_Parser.Reader.Validate_JSON (Buf, Status, Options);
         Valid := JSON_Parser.Types.Is_OK (Status);
      end;
   end Validate_JSON_Payload;

   procedure Encode_JSONB_Binary
     (JSON_Bytes : Octet_Array;
      Output     : in out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
      Valid : Boolean;
   begin
      Written := 0;

      if JSON_Bytes'Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if JSON_Bytes'Length = Max_Buffer_Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      if Output'Length < JSON_Bytes'Length + 1 then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Validate_JSON_Payload (JSON_Bytes, Valid, Options);
      if not Valid then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      Output (Output'First) := JSONB_Binary_Version;
      for K in 0 .. JSON_Bytes'Length - 1 loop
         pragma Loop_Invariant (Output (Output'First) = JSONB_Binary_Version);
         Output (Output'First + 1 + K) := JSON_Bytes (JSON_Bytes'First + K);
      end loop;

      Written := JSON_Bytes'Length + 1;
      Status  := Data_OK;
   end Encode_JSONB_Binary;

   procedure Decode_JSONB_Binary
     (Wire_Bytes : Octet_Array;
      Dest       : out Octet_Array;
      Written    : out Byte_Count;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
      Payload_Len : Byte_Count;
      Valid       : Boolean;
   begin
      Dest    := [others => 0];
      Written := 0;

      if Wire_Bytes'Length < 2 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if Wire_Bytes (Wire_Bytes'First) /= JSONB_Binary_Version then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      Payload_Len := Wire_Bytes'Length - 1;

      Validate_JSON_Payload
        (Wire_Bytes (Wire_Bytes'First + 1 .. Wire_Bytes'Last),
         Valid,
         Options);
      if not Valid then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if Dest'Length < Payload_Len then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      for K in 0 .. Payload_Len - 1 loop
         Dest (Dest'First + K) := Wire_Bytes (Wire_Bytes'First + 1 + K);
      end loop;

      Written := Payload_Len;
      Status  := Data_OK;
   end Decode_JSONB_Binary;

   procedure Bind_JSONB
     (Params     : in out Param_List;
      JSON_Bytes : Octet_Array;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
      Idx       : Param_Index;
      Start_Pos : Byte_Index;
      Valid     : Boolean;
   begin
      if Params.Count = Max_Params then
         Status := Data_Param_Limit_Exceeded;
         return;
      end if;

      if JSON_Bytes'Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if JSON_Bytes'Length > Max_Param_Buffer - 1
        or else JSON_Bytes'Length + 1 > Max_Param_Buffer - Params.Buf_Used
      then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      Validate_JSON_Payload (JSON_Bytes, Valid, Options);
      if not Valid then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      Idx                  := Params.Count + 1;
      Start_Pos            := Params.Buf_Used + 1;
      Params.OIDs (Idx)    := OID_JSONB;
      Params.Formats (Idx) := Format_Binary;
      Params.Buf (Start_Pos) := JSONB_Binary_Version;

      for K in 0 .. JSON_Bytes'Length - 1 loop
         pragma Loop_Invariant
           (for all P in 1 .. Params.Count =>
              Params.Values (P).Is_Null
              or else Params.Values (P).Span.Length = 0
              or else
                (Params.Values (P).Span.First <= Params.Buf_Used
                 and then Params.Values (P).Span.Length - 1 <=
                            Params.Buf_Used
                            - Params.Values (P).Span.First));
         Params.Buf (Start_Pos + 1 + K) := JSON_Bytes (JSON_Bytes'First + K);
      end loop;

      Params.Buf_Used := Params.Buf_Used + JSON_Bytes'Length + 1;
      Params.Values (Idx) :=
        (Is_Null => False,
         Span    => (First => Start_Pos, Length => JSON_Bytes'Length + 1));
      Params.Count := Idx;
      Status       := Data_OK;
   end Bind_JSONB;

   procedure Bind_JSONB_String
     (Params    : in out Param_List;
      JSON_Text : String;
      Status    : out Data_Status;
      Options   : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
   begin
      if JSON_Text'Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if JSON_Text'Length > Max_Param_Buffer - 1 then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      declare
         Buf : Octet_Array (1 .. JSON_Text'Length) := [others => 0];
      begin
         for K in 0 .. JSON_Text'Length - 1 loop
            Buf (1 + K) :=
              Octet (Character'Pos (JSON_Text (JSON_Text'First + K)));
         end loop;
         Bind_JSONB (Params, Buf, Status, Options);
      end;
   end Bind_JSONB_String;

   procedure Read_JSONB
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out Octet_Array;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status;
      Options    : JSON_Parser.Types.Parse_Options :=
        JSON_Parser.Types.Default_Options)
   is
      Span   : Byte_Span;
      Format : Format_Code := Format_Binary;
      Valid  : Boolean;
      W      : Byte_Count;
   begin
      Dest    := [others => 0];
      Len     := 0;
      Is_Null := False;

      if Col > Row.Column_Count then
         Status := Data_Column_Out_Of_Range;
         return;
      end if;

      if Row.Values (Col).Is_Null then
         Is_Null := True;
         if Allow_Null then
            Status := Data_OK;
         else
            Status := Data_Unexpected_Null;
         end if;
         return;
      end if;

      if Row.Has_Meta then
         if Row.Meta (Col).Type_OID /= OID_JSONB
           and then Row.Meta (Col).Type_OID /= OID_JSON
           and then Row.Meta (Col).Type_OID /= OID_Unspecified
         then
            Status := Data_Type_Mismatch;
            return;
         end if;
         Format := Row.Meta (Col).Format;
      end if;

      Span := Row.Values (Col).Span;
      if Span.Length = 0 then
         Status := Data_Type_Decode_Error;
         return;
      end if;

      if Format = Format_Binary then
         Decode_JSONB_Binary
           (Wire_Bytes => Data (Span.First .. Span.First + Span.Length - 1),
            Dest       => Dest,
            Written    => W,
            Status     => Status,
            Options    => Options);
         if Status = Data_OK then
            Len := W;
         end if;
      else
         Validate_JSON_Payload
           (Data (Span.First .. Span.First + Span.Length - 1),
            Valid,
            Options);
         if not Valid then
            Status := Data_Type_Decode_Error;
            return;
         end if;

         if Dest'Length < Span.Length then
            Status := Data_Buffer_Overflow;
            return;
         end if;

         for K in 0 .. Span.Length - 1 loop
            Dest (Dest'First + K) := Data (Span.First + K);
         end loop;
         Len    := Span.Length;
         Status := Data_OK;
      end if;
   end Read_JSONB;

   package body Typed_JSONB is

      package Inner_Codec is new JSON_Binder.Codec
        (Value_Type    => Value_Type,
         Default_Value => Default_Value,
         Decode_Value  => Decode_Value,
         Encode_Value  => Encode_Value);

      procedure Bind_Param
        (Params    : in out Param_List;
         Value     : Value_Type;
         Status    : out Data_Status;
         Max_Depth : JSON_Parser.Types.Depth_Limit := 32)
      is
         J_Buf    : JSON_Parser.Types.Octet_Array (1 .. Max_JSON_Bytes) :=
           [others => 0];
         Written  : JSON_Parser.Types.Byte_Count;
         B_Status : JSON_Binder.Types.Bind_Status;
      begin
         Inner_Codec.Encode
           (Value     => Value,
            Output    => J_Buf,
            Written   => Written,
            Status    => B_Status,
            Max_Depth => Max_Depth);

         if not JSON_Binder.Types.Is_OK (B_Status) then
            if JSON_Binder.Types."="
                 (B_Status.Error, JSON_Binder.Types.Error_Buffer_Exhausted)
            then
               Status := Data_Buffer_Overflow;
            else
               Status := Data_Type_Decode_Error;
            end if;
            return;
         end if;

         if Written = 0 then
            Status := Data_Type_Decode_Error;
            return;
         end if;

         declare
            PG_Buf : Octet_Array (1 .. Max_JSON_Bytes) := [others => 0];
         begin
            for K in 1 .. Written loop
               PG_Buf (K) := J_Buf (K);
            end loop;
            Bind_JSONB (Params, PG_Buf (1 .. Written), Status);
         end;
      end Bind_Param;

      procedure Read_Column
        (Row        : Row_View;
         Data       : Octet_Array;
         Col        : Column_Index;
         Allow_Null : Boolean;
         Value      : out Value_Type;
         Is_Null    : out Boolean;
         Status     : out Data_Status;
         Options    : JSON_Binder.Types.Bind_Options :=
           JSON_Binder.Types.Default_Bind_Options)
      is
         Raw_Buf  : Octet_Array (1 .. Max_JSON_Bytes);
         Raw_Len  : Natural;
         B_Status : JSON_Binder.Types.Bind_Status;
      begin
         Value := Default_Value;

         Read_JSONB
           (Row        => Row,
            Data       => Data,
            Col        => Col,
            Allow_Null => Allow_Null,
            Dest       => Raw_Buf,
            Len        => Raw_Len,
            Is_Null    => Is_Null,
            Status     => Status,
            Options    => JSON_Binder.Types.To_Parse_Options (Options));

         if Status /= Data_OK or else Is_Null then
            return;
         end if;

         if Raw_Len = 0 then
            Status := Data_Type_Decode_Error;
            return;
         end if;

         declare
            J_Buf : JSON_Parser.Types.Octet_Array (1 .. Max_JSON_Bytes) :=
              [others => 0];
         begin
            for K in 1 .. Raw_Len loop
               J_Buf (K) := Raw_Buf (K);
            end loop;

            Inner_Codec.Decode
              (Input   => J_Buf (1 .. Raw_Len),
               Value   => Value,
               Status  => B_Status,
               Options => Options);

            if not JSON_Binder.Types.Is_OK (B_Status) then
               Value  := Default_Value;
               Status := Data_Type_Decode_Error;
            else
               Status := Data_OK;
            end if;
         end;
      end Read_Column;

   end Typed_JSONB;

end PG_Data.JSONB;
