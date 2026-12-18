--  Implementation of JSON_Binder.Routing helpers.

with Interfaces;

package body JSON_Binder.Routing
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   subtype Err_Buf_Index is Positive range 1 .. 128;
   subtype Err_Buf_Len is Natural range 0 .. 128;
   subtype Err_Buffer is Octet_Array (Err_Buf_Index);

   function Is_OWS (B : Octet) return Boolean is
     (B = 16#20# or else B = 16#09#);

   function To_Lower (B : Octet) return Octet is
     (if B in Character'Pos ('A') .. Character'Pos ('Z')
      then B + 32
      else B);

   procedure Append_Literal
     (Buf : in out Err_Buffer;
      Len : in out Err_Buf_Len;
      Lit : String)
     with Pre  => Lit'Length <= 128 - Len,
          Post => Len = Len'Old + Lit'Length;

   procedure Append_Natural
     (Buf : in out Err_Buffer;
      Len : in out Err_Buf_Len;
      Val : Natural)
     with Pre  => Len <= 128 - 10,
          Post => Len in Len'Old + 1 .. Len'Old + 10;

   procedure Append_Literal
     (Buf : in out Err_Buffer;
      Len : in out Err_Buf_Len;
      Lit : String)
   is
   begin
      if Lit'Length > 0 then
         for I in 0 .. Lit'Length - 1 loop
            Buf (Len + 1 + I) := Octet (Character'Pos (Lit (Lit'First + I)));
         end loop;
         Len := Len + Lit'Length;
      end if;
   end Append_Literal;

   procedure Append_Natural
     (Buf : in out Err_Buffer;
      Len : in out Err_Buf_Len;
      Val : Natural)
   is
      Tmp : Octet_Array (1 .. 10) := [others => 0];
      V   : Natural := Val;
      Cnt : Natural range 0 .. 10 := 0;
   begin
      if V = 0 then
         Buf (Len + 1) := Character'Pos ('0');
         Len := Len + 1;
         return;
      end if;

      for Step in 1 .. 10 loop
         pragma Loop_Invariant (Cnt = Step - 1);
         pragma Loop_Invariant (if Step = 1 then V > 0 else Cnt >= 1);
         exit when V = 0;
         Cnt := Cnt + 1;
         Tmp (Cnt) := Character'Pos ('0') + Octet (V mod 10);
         V := V / 10;
      end loop;

      pragma Assert (Cnt in 1 .. 10);
      for I in 1 .. Cnt loop
         Buf (Len + I) := Tmp (Cnt - I + 1);
      end loop;
      Len := Len + Cnt;
   end Append_Natural;

   function Is_JSON_Content_Type (Header_Value : Octet_Array) return Boolean is
      Media_Type : constant String := Content_Type_JSON;
      Pos        : Byte_Index;
      Remaining  : Byte_Count;
      After_Pos  : Cursor_Index;
   begin
      if Header_Value'Length < Media_Type'Length then
         return False;
      end if;

      Pos := Header_Value'First;
      while Pos <= Header_Value'Last and then Is_OWS (Header_Value (Pos)) loop
         pragma Loop_Invariant (Pos in Header_Value'Range);
         pragma Loop_Variant (Increases => Pos);
         if Pos = Header_Value'Last then
            return False;
         end if;
         Pos := Pos + 1;
      end loop;

      Remaining := (Header_Value'Last - Pos) + 1;
      if Remaining < Media_Type'Length then
         return False;
      end if;

      for I in 0 .. Media_Type'Length - 1 loop
         if To_Lower (Header_Value (Pos + I)) /=
           Octet (Character'Pos (Media_Type (Media_Type'First + I)))
         then
            return False;
         end if;
      end loop;

      After_Pos := Pos + Media_Type'Length;
      if After_Pos > Header_Value'Last then
         return True;
      end if;

      while After_Pos <= Header_Value'Last
        and then Is_OWS (Header_Value (After_Pos))
      loop
         pragma Loop_Invariant (After_Pos in Header_Value'Range);
         pragma Loop_Variant (Increases => After_Pos);
         if After_Pos = Header_Value'Last then
            return True;
         end if;
         After_Pos := After_Pos + 1;
      end loop;

      return Header_Value (After_Pos) = Character'Pos (';');
   end Is_JSON_Content_Type;

   procedure Encode_Error_Body
     (Err_Status    : Bind_Status;
      Output        : in out Octet_Array;
      Written       : out Byte_Count;
      Encode_Status : out Bind_Status)
   is
      Tmp  : Err_Buffer := [others => 0];
      Len  : Err_Buf_Len := 0;
      Code : constant String := Error_Code_Name (Err_Status.Error);
   begin
      Written := 0;

      Append_Literal (Tmp, Len, "{""error"":""");
      Append_Literal (Tmp, Len, Code);
      Append_Literal (Tmp, Len, """,""offset"":");
      Append_Natural (Tmp, Len, Err_Status.Offset);
      Append_Literal (Tmp, Len, ",""field_index"":");
      Append_Natural (Tmp, Len, Err_Status.Field_Index);
      Append_Literal (Tmp, Len, "}");

      if Len > Output'Length then
         Encode_Status :=
           Make_Error (Error_Buffer_Exhausted, Offset => Output'Length);
         return;
      end if;

      for I in 0 .. Len - 1 loop
         Output (Output'First + I) := Tmp (1 + I);
      end loop;
      Written       := Len;
      Encode_Status := Status_OK;
   end Encode_Error_Body;

end JSON_Binder.Routing;
