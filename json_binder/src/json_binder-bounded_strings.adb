--  Implementation of JSON_Binder.Bounded_Strings generic helpers.

package body JSON_Binder.Bounded_Strings
  with SPARK_Mode => On
is

   procedure From_Bytes
     (Bytes  : Octet_Array;
      Result : out Bounded_String;
      Status : out Bind_Status)
   is
   begin
      Result := Empty_String;
      if Bytes'Length > Max_Length then
         Status := Make_Error (Error_String_Overflow);
         return;
      end if;

      if Bytes'Length > 0 then
         for I in 0 .. Bytes'Length - 1 loop
            Result.Data (1 + I) := Bytes (Bytes'First + I);
         end loop;
         Result.Length := Bytes'Length;
      end if;
      Status := Status_OK;
   end From_Bytes;

   procedure From_String
     (S      : String;
      Result : out Bounded_String;
      Status : out Bind_Status)
   is
   begin
      Result := Empty_String;
      if S'Length > Max_Length then
         Status := Make_Error (Error_String_Overflow);
         return;
      end if;

      if S'Length > 0 then
         for I in 0 .. S'Length - 1 loop
            Result.Data (1 + I) := Octet (Character'Pos (S (S'First + I)));
         end loop;
         Result.Length := S'Length;
      end if;
      Status := Status_OK;
   end From_String;

   function To_String (Value : Bounded_String) return String is
   begin
      if Value.Length = 0 then
         return "";
      end if;
      return JSON_Parser.Types.To_String (Value.Data (1 .. Value.Length));
   end To_String;

   function Slice (Value : Bounded_String) return Octet_Array is
   begin
      if Value.Length = 0 then
         declare
            Empty : constant Octet_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      end if;
      return Value.Data (1 .. Value.Length);
   end Slice;

   function Equals
     (Left  : Bounded_String;
      Right : Bounded_String) return Boolean
   is
   begin
      if Left.Length /= Right.Length then
         return False;
      end if;
      if Left.Length = 0 then
         return True;
      end if;
      return Left.Data (1 .. Left.Length) = Right.Data (1 .. Right.Length);
   end Equals;

   function Equals_String
     (Left  : Bounded_String;
      Right : String) return Boolean
   is
   begin
      if Left.Length /= Right'Length then
         return False;
      end if;
      if Left.Length = 0 then
         return True;
      end if;
      for I in 0 .. Left.Length - 1 loop
         if Left.Data (1 + I) /=
           Octet (Character'Pos (Right (Right'First + I)))
         then
            return False;
         end if;
      end loop;
      return True;
   end Equals_String;

   procedure Decode
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Bounded_String;
      Status : out Bind_Status)
   is
      Len : Byte_Count;
   begin
      Decode_String_Bytes (Input, State, Value.Data, Len, Status);
      if Is_OK (Status) then
         Value.Length := Len;
      else
         Value := Empty_String;
      end if;
   end Decode;

   procedure Encode
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Bounded_String;
      Status : out Bind_Status)
   is
   begin
      Write_String_Bytes (State, Output, Slice (Value), Status);
   end Encode;

   procedure Encode_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Bounded_String;
      Status : out Bind_Status)
   is
   begin
      Write_String_Bytes_Field (State, Output, Key, Slice (Value), Status);
   end Encode_Field;

end JSON_Binder.Bounded_Strings;
