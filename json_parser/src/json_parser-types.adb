--  Implementation of JSON_Parser.Types conversion and diagnostic utilities.

package body JSON_Parser.Types
  with SPARK_Mode => On
is

   function From_String (S : String) return Octet_Array is
      Result : Octet_Array (1 .. S'Length) := [others => 0];
   begin
      if S'Length = 0 then
         return Result;
      end if;

      for I in 0 .. S'Length - 1 loop
         pragma Loop_Invariant (for all J in 1 .. I => Result (J) =
           Octet (Character'Pos (S (S'First + J - 1))));
         Result (1 + I) := Octet (Character'Pos (S (S'First + I)));
      end loop;

      return Result;
   end From_String;

   function To_String (Data : Octet_Array) return String is
      Result : String (1 .. Data'Length) := [others => ' '];
   begin
      if Data'Length = 0 then
         return Result;
      end if;

      for I in 0 .. Data'Length - 1 loop
         Result (1 + I) := Character'Val (Natural (Data (Data'First + I)));
      end loop;

      return Result;
   end To_String;

   procedure Compute_Line_Column
     (Data   : Octet_Array;
      Offset : Byte_Count;
      Line   : out Positive;
      Column : out Positive)
   is
      B : Octet;
   begin
      Line   := 1;
      Column := 1;

      if Offset = 0 then
         return;
      end if;

      for I in 0 .. Offset - 1 loop
         pragma Loop_Invariant (Line <= I + 1);
         pragma Loop_Invariant (Column <= I + 1);
         B := Data (Data'First + I);
         if B = 16#0A# then
            Line   := Line + 1;
            Column := 1;
         else
            Column := Column + 1;
         end if;
      end loop;
   end Compute_Line_Column;

end JSON_Parser.Types;
