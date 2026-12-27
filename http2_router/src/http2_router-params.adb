--  Implementation of HTTP2_Router.Params.

package body HTTP2_Router.Params
  with SPARK_Mode => On
is
   use HTTP2.Types;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;

   Slash_Byte : constant Octet := Character'Pos ('/');
   Colon_Byte : constant Octet := Character'Pos (':');
   Amp_Byte   : constant Octet := Character'Pos ('&');
   Eq_Byte    : constant Octet := Character'Pos ('=');
   Pct_Byte   : constant Octet := Character'Pos ('%');

   function Param_Value_To_String (V : Bounded_Param_Value) return String is
      Res : String (1 .. V.Length) := [others => ' '];
   begin
      for I in 1 .. V.Length loop
         Res (I) := Character'Val (V.Data (I));
      end loop;
      return Res;
   end Param_Value_To_String;

   function Is_Hex_Digit (B : Octet) return Boolean is
     (B in Character'Pos ('0') .. Character'Pos ('9')
      or else B in Character'Pos ('a') .. Character'Pos ('f')
      or else B in Character'Pos ('A') .. Character'Pos ('F'));

   function Hex_Digit_Value (B : Octet) return Octet
     with Pre  => Is_Hex_Digit (B),
          Post => Hex_Digit_Value'Result <= 15;

   function Hex_Digit_Value (B : Octet) return Octet is
   begin
      if B in Character'Pos ('0') .. Character'Pos ('9') then
         return B - Character'Pos ('0');
      elsif B in Character'Pos ('a') .. Character'Pos ('f') then
         return 10 + (B - Character'Pos ('a'));
      else
         return 10 + (B - Character'Pos ('A'));
      end if;
   end Hex_Digit_Value;

   procedure Percent_Decode_To_Name
     (Src       : Octet_Array;
      Dst       : out Bounded_Param_Name;
      Truncated : in out Boolean);

   procedure Percent_Decode_To_Name
     (Src       : Octet_Array;
      Dst       : out Bounded_Param_Name;
      Truncated : in out Boolean)
   is
      Pos   : Natural := Src'First;
      Hi    : Octet;
      Lo    : Octet;
      Out_B : Octet;
   begin
      Dst := Empty_Param_Name;
      if Src'Length = 0 then
         return;
      end if;

      while Pos <= Src'Last loop
         pragma Loop_Invariant (Pos in Src'First .. Src'Last);
         pragma Loop_Variant (Decreases => Src'Last - Pos);

         if Src (Pos) = Pct_Byte
           and then Src'Last - Pos >= 2
           and then Is_Hex_Digit (Src (Pos + 1))
           and then Is_Hex_Digit (Src (Pos + 2))
         then
            Hi    := Hex_Digit_Value (Src (Pos + 1));
            Lo    := Hex_Digit_Value (Src (Pos + 2));
            Out_B := Hi * 16 + Lo;
            if Dst.Length < Max_Param_Name_Length then
               Dst.Length := Dst.Length + 1;
               Dst.Data (Dst.Length) := Out_B;
            else
               Truncated := True;
            end if;
            exit when Src'Last - Pos = 2;
            Pos := Pos + 3;
         else
            if Dst.Length < Max_Param_Name_Length then
               Dst.Length := Dst.Length + 1;
               Dst.Data (Dst.Length) := Src (Pos);
            else
               Truncated := True;
            end if;
            exit when Pos = Src'Last;
            Pos := Pos + 1;
         end if;
      end loop;
   end Percent_Decode_To_Name;

   procedure Percent_Decode_To_Value
     (Src       : Octet_Array;
      Dst       : out Bounded_Param_Value;
      Truncated : in out Boolean);

   procedure Percent_Decode_To_Value
     (Src       : Octet_Array;
      Dst       : out Bounded_Param_Value;
      Truncated : in out Boolean)
   is
      Pos   : Natural := Src'First;
      Hi    : Octet;
      Lo    : Octet;
      Out_B : Octet;
   begin
      Dst := Empty_Param_Value;
      if Src'Length = 0 then
         return;
      end if;

      while Pos <= Src'Last loop
         pragma Loop_Invariant (Pos in Src'First .. Src'Last);
         pragma Loop_Variant (Decreases => Src'Last - Pos);

         if Src (Pos) = Pct_Byte
           and then Src'Last - Pos >= 2
           and then Is_Hex_Digit (Src (Pos + 1))
           and then Is_Hex_Digit (Src (Pos + 2))
         then
            Hi    := Hex_Digit_Value (Src (Pos + 1));
            Lo    := Hex_Digit_Value (Src (Pos + 2));
            Out_B := Hi * 16 + Lo;
            if Dst.Length < Max_Param_Value_Length then
               Dst.Length := Dst.Length + 1;
               Dst.Data (Dst.Length) := Out_B;
            else
               Truncated := True;
            end if;
            exit when Src'Last - Pos = 2;
            Pos := Pos + 3;
         else
            if Dst.Length < Max_Param_Value_Length then
               Dst.Length := Dst.Length + 1;
               Dst.Data (Dst.Length) := Src (Pos);
            else
               Truncated := True;
            end if;
            exit when Pos = Src'Last;
            Pos := Pos + 1;
         end if;
      end loop;
   end Percent_Decode_To_Value;

   procedure Parse_Signed_Int64
     (Buf   : Octet_Array;
      Value : out Interfaces.Integer_64;
      Valid : out Boolean);

   procedure Parse_Signed_Int64
     (Buf   : Octet_Array;
      Value : out Interfaces.Integer_64;
      Valid : out Boolean)
   is
      Neg     : Boolean := False;
      Start   : Natural := Buf'First;
      Acc     : Interfaces.Unsigned_64 := 0;
      Max_Mag : Interfaces.Unsigned_64;
      Digit   : Interfaces.Unsigned_64;
      B       : Octet;
   begin
      Value := 0;
      Valid := False;
      if Buf'Length = 0 then
         return;
      end if;

      if Buf (Start) = Character'Pos ('-') then
         Neg := True;
         if Buf'Length = 1 then
            return;
         end if;
         Start := Start + 1;
      end if;

      Max_Mag :=
        (if Neg then 9_223_372_036_854_775_808
         else 9_223_372_036_854_775_807);

      for I in Start .. Buf'Last loop
         pragma Loop_Invariant (Acc <= Max_Mag);
         B := Buf (I);
         if B not in Character'Pos ('0') .. Character'Pos ('9') then
            return;
         end if;
         Digit := Interfaces.Unsigned_64 (B - Character'Pos ('0'));
         if Acc > (Max_Mag - Digit) / 10 then
            return;
         end if;
         Acc := Acc * 10 + Digit;
      end loop;

      if Neg then
         if Acc = 9_223_372_036_854_775_808 then
            Value := Interfaces.Integer_64'First;
         else
            Value := -Interfaces.Integer_64 (Acc);
         end if;
      else
         Value := Interfaces.Integer_64 (Acc);
      end if;
      Valid := True;
   end Parse_Signed_Int64;

   procedure Find_Next_Slash
     (Buf      : Path_Buffer;
      Buf_Len  : Path_Length_Type;
      From_Pos : Positive;
      Seg_End  : out Natural)
     with Pre  => From_Pos <= Buf_Len + 1,
          Post => Seg_End >= From_Pos - 1 and then Seg_End <= Buf_Len;

   procedure Find_Next_Slash
     (Buf      : Path_Buffer;
      Buf_Len  : Path_Length_Type;
      From_Pos : Positive;
      Seg_End  : out Natural)
   is
   begin
      if From_Pos > Buf_Len then
         Seg_End := Buf_Len;
         return;
      end if;

      for I in From_Pos .. Buf_Len loop
         if Buf (I) = Slash_Byte then
            Seg_End := I - 1;
            return;
         end if;
      end loop;
      Seg_End := Buf_Len;
   end Find_Next_Slash;

   procedure Match_And_Extract
     (Pattern : Bounded_Path;
      Path    : Bounded_Path;
      Params  : out Path_Params;
      Matched : out Boolean)
     with Post => (if not Matched then Params.Count = 0);

   procedure Match_And_Extract
     (Pattern : Bounded_Path;
      Path    : Bounded_Path;
      Params  : out Path_Params;
      Matched : out Boolean)
   is
      Pat_Pos       : Positive;
      Req_Pos       : Positive;
      Pat_End : Natural;
      Req_End : Natural;
      Pat_Len : Natural;
      Req_Len : Natural;
      Pat_Has_Slash : Boolean;
      Req_Has_Slash : Boolean;
   begin
      Params  := Empty_Path_Params;
      Matched := False;

      if Pattern.Length = 0 or else Path.Length = 0 then
         return;
      end if;

      if Pattern.Data (1) /= Slash_Byte or else Path.Data (1) /= Slash_Byte
      then
         return;
      end if;

      --  Advance past the leading '/'.
      Pat_Pos := 2;
      Req_Pos := 2;

      loop
         pragma Loop_Invariant (Pat_Pos <= Pattern.Length + 1);
         pragma Loop_Invariant (Req_Pos <= Path.Length + 1);
         pragma Loop_Variant
           (Decreases => Pattern.Length + 1 - Pat_Pos);

         Find_Next_Slash (Pattern.Data, Pattern.Length, Pat_Pos, Pat_End);
         Find_Next_Slash (Path.Data, Path.Length, Req_Pos, Req_End);

         Pat_Len :=
           (if Pat_End >= Pat_Pos then Pat_End - Pat_Pos + 1 else 0);
         Req_Len :=
           (if Req_End >= Req_Pos then Req_End - Req_Pos + 1 else 0);

         if Pat_Len >= 2 and then Pattern.Data (Pat_Pos) = Colon_Byte then
            --  Parameter segment ":name" matches any non-empty path segment.
            declare
               Name_Len : constant Natural := Pat_Len - 1;
            begin
               if Req_Len = 0
                 or else Name_Len > Max_Param_Name_Length
                 or else Req_Len > Max_Param_Value_Length
                 or else Params.Count = Max_Path_Params
               then
                  Params := Empty_Path_Params;
                  return;
               end if;

               Params.Count := Params.Count + 1;
               Params.Items (Params.Count) := Empty_Path_Param;
               Params.Items (Params.Count).Name.Length := Name_Len;
               for I in 1 .. Name_Len loop
                  Params.Items (Params.Count).Name.Data (I) :=
                    Pattern.Data (Pat_Pos + I);
               end loop;
               Params.Items (Params.Count).Value.Length := Req_Len;
               for I in 1 .. Req_Len loop
                  Params.Items (Params.Count).Value.Data (I) :=
                    Path.Data (Req_Pos + I - 1);
               end loop;
            end;
         else
            --  Literal segment must match byte-for-byte.
            if Pat_Len /= Req_Len then
               Params := Empty_Path_Params;
               return;
            end if;
            for I in 0 .. Pat_Len - 1 loop
               if Pattern.Data (Pat_Pos + I) /= Path.Data (Req_Pos + I) then
                  Params := Empty_Path_Params;
                  return;
               end if;
            end loop;
         end if;

         Pat_Has_Slash :=
           Pat_End < Pattern.Length
           and then Pattern.Data (Pat_End + 1) = Slash_Byte;
         Req_Has_Slash :=
           Req_End < Path.Length
           and then Path.Data (Req_End + 1) = Slash_Byte;

         if Pat_Has_Slash /= Req_Has_Slash then
            Params := Empty_Path_Params;
            return;
         end if;

         exit when not Pat_Has_Slash;

         Pat_Pos := Pat_End + 2;
         Req_Pos := Req_End + 2;
      end loop;

      Matched := True;
   end Match_And_Extract;

   function Path_Matches_Template
     (Pattern : Bounded_Path;
      Path    : Bounded_Path) return Boolean
   is
      Ignored : Path_Params;
      Matched : Boolean;
   begin
      Match_And_Extract (Pattern, Path, Ignored, Matched);
      return Matched;
   end Path_Matches_Template;

   procedure Extract_Path_Params
     (Pattern : Bounded_Path;
      Path    : Bounded_Path;
      Params  : out Path_Params;
      Matched : out Boolean)
   is
   begin
      Match_And_Extract (Pattern, Path, Params, Matched);
   end Extract_Path_Params;

   procedure Find_Path_Param
     (Params : Path_Params;
      Name   : String;
      Value  : out Bounded_Param_Value;
      Found  : out Boolean)
   is
   begin
      Value := Empty_Param_Value;
      Found := False;
      for I in 1 .. Params.Count loop
         if Param_Name_Equals (Params.Items (I).Name, Name) then
            Value := Params.Items (I).Value;
            Found := True;
            return;
         end if;
      end loop;
   end Find_Path_Param;

   procedure Parse_Path_Param_Int64
     (Params : Path_Params;
      Name   : String;
      Value  : out Interfaces.Integer_64;
      Found  : out Boolean;
      Valid  : out Boolean)
   is
      Raw : Bounded_Param_Value;
   begin
      Value := 0;
      Valid := False;
      Find_Path_Param (Params, Name, Raw, Found);
      if not Found then
         return;
      end if;
      Parse_Signed_Int64 (Raw.Data (1 .. Raw.Length), Value, Valid);
   end Parse_Path_Param_Int64;

   procedure Parse_Query_Params
     (Query     : Bounded_Path;
      Params    : out Query_Params;
      Truncated : out Boolean)
   is
      Pos     : Positive := 1;
      Seg_End : Natural;
      Eq_Pos  : Natural;
      Key_Buf : Bounded_Param_Name;
      Val_Buf : Bounded_Param_Value;
   begin
      Params    := Empty_Query_Params;
      Truncated := False;
      if Query.Length = 0 then
         return;
      end if;

      while Pos <= Query.Length loop
         pragma Loop_Invariant (Pos in 1 .. Query.Length);
         pragma Loop_Variant (Decreases => Query.Length - Pos);

         Seg_End := Query.Length;
         for I in Pos .. Query.Length loop
            if Query.Data (I) = Amp_Byte then
               Seg_End := I - 1;
               exit;
            end if;
         end loop;

         if Seg_End >= Pos then
            Eq_Pos := 0;
            for I in Pos .. Seg_End loop
               if Query.Data (I) = Eq_Byte then
                  Eq_Pos := I;
                  exit;
               end if;
            end loop;

            if Eq_Pos > 0 then
               if Eq_Pos > Pos then
                  Percent_Decode_To_Name
                    (Query.Data (Pos .. Eq_Pos - 1), Key_Buf, Truncated);
               else
                  Key_Buf := Empty_Param_Name;
               end if;
               if Eq_Pos < Seg_End then
                  Percent_Decode_To_Value
                    (Query.Data (Eq_Pos + 1 .. Seg_End), Val_Buf, Truncated);
               else
                  Val_Buf := Empty_Param_Value;
               end if;
            else
               Percent_Decode_To_Name
                 (Query.Data (Pos .. Seg_End), Key_Buf, Truncated);
               Val_Buf := Empty_Param_Value;
            end if;

            if Key_Buf.Length > 0 then
               if Params.Count < Max_Query_Params then
                  Params.Count := Params.Count + 1;
                  Params.Items (Params.Count) :=
                    (Key => Key_Buf, Value => Val_Buf);
               else
                  Truncated := True;
               end if;
            end if;
         end if;

         exit when Seg_End >= Query.Length;
         Pos := Seg_End + 2;
      end loop;
   end Parse_Query_Params;

   procedure Parse_Request_Query
     (Head      : Request_Head;
      Params    : out Query_Params;
      Truncated : out Boolean)
   is
   begin
      if not Head.Has_Query then
         Params    := Empty_Query_Params;
         Truncated := False;
         return;
      end if;
      Parse_Query_Params (Head.Query, Params, Truncated);
      if Head.Query_Too_Long then
         Truncated := True;
      end if;
   end Parse_Request_Query;

   procedure Find_Query_Param
     (Params : Query_Params;
      Key    : String;
      Value  : out Bounded_Param_Value;
      Found  : out Boolean)
   is
   begin
      Value := Empty_Param_Value;
      Found := False;
      for I in 1 .. Params.Count loop
         if Param_Name_Equals (Params.Items (I).Key, Key) then
            Value := Params.Items (I).Value;
            Found := True;
            return;
         end if;
      end loop;
   end Find_Query_Param;

   procedure Find_Query_Int64
     (Params : Query_Params;
      Key    : String;
      Value  : out Interfaces.Integer_64;
      Found  : out Boolean;
      Valid  : out Boolean)
   is
      Raw : Bounded_Param_Value;
   begin
      Value := 0;
      Valid := False;
      Find_Query_Param (Params, Key, Raw, Found);
      if not Found then
         return;
      end if;
      Parse_Signed_Int64 (Raw.Data (1 .. Raw.Length), Value, Valid);
   end Find_Query_Int64;

   procedure Find_Query_Boolean
     (Params : Query_Params;
      Key    : String;
      Value  : out Boolean;
      Found  : out Boolean;
      Valid  : out Boolean)
   is
      Raw : Bounded_Param_Value;
   begin
      Value := False;
      Valid := False;
      Find_Query_Param (Params, Key, Raw, Found);
      if not Found then
         return;
      end if;
      if Param_Value_Equals (Raw, "true")
        or else Param_Value_Equals (Raw, "1")
      then
         Value := True;
         Valid := True;
      elsif Param_Value_Equals (Raw, "false")
        or else Param_Value_Equals (Raw, "0")
      then
         Value := False;
         Valid := True;
      end if;
   end Find_Query_Boolean;

end HTTP2_Router.Params;
