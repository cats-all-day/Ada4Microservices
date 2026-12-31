with Interfaces; use Interfaces;

package body HTTP2_Webserver.DNS_Local
  with SPARK_Mode => On
is

   procedure Parse_IPv4_Literal
     (Text : String;
      Addr : out IPv4_Address;
      OK   : out Boolean)
   is
      Idx     : Positive := 1;
      Val     : Natural := 0;
      Dig_Cnt : Natural := 0;
      C       : Character;
   begin
      Addr := Zero_IPv4;
      OK   := False;

      if Text'Length < 7 or else Text'Length > 15 then
         return;
      end if;

      for I in Text'Range loop
         pragma Loop_Invariant (Idx in 1 .. 4);
         pragma Loop_Invariant (Val <= 255);
         pragma Loop_Invariant (Dig_Cnt <= 3);

         C := Text (I);
         if C = '.' then
            if Dig_Cnt = 0 or else Idx = 4 then
               Addr := Zero_IPv4;
               return;
            end if;
            Addr (Idx) := Octet (Val);
            Idx        := Idx + 1;
            Val        := 0;
            Dig_Cnt    := 0;
         elsif C in '0' .. '9' then
            if Dig_Cnt = 3 then
               Addr := Zero_IPv4;
               return;
            end if;
            --  Reject leading zeros like "01" (except single "0")
            if Dig_Cnt = 1 and then Val = 0 then
               Addr := Zero_IPv4;
               return;
            end if;
            Val := Val * 10 + (Character'Pos (C) - Character'Pos ('0'));
            if Val > 255 then
               Addr := Zero_IPv4;
               return;
            end if;
            Dig_Cnt := Dig_Cnt + 1;
         else
            Addr := Zero_IPv4;
            return;
         end if;
      end loop;

      if Idx /= 4 or else Dig_Cnt = 0 then
         Addr := Zero_IPv4;
         return;
      end if;

      Addr (4) := Octet (Val);
      OK       := True;
   end Parse_IPv4_Literal;

   function Hex_Digit_Value (C : Character) return Integer is
     (if C in '0' .. '9' then Character'Pos (C) - Character'Pos ('0')
      elsif C in 'a' .. 'f' then 10 + (Character'Pos (C) - Character'Pos ('a'))
      elsif C in 'A' .. 'F' then 10 + (Character'Pos (C) - Character'Pos ('A'))
      else -1);

   procedure Parse_IPv6_Literal
     (Text : String;
      Addr : out IPv6_Address;
      OK   : out Boolean)
   is
      type Group_Array is array (1 .. 8) of Unsigned_16;

      Left        : Group_Array := [others => 0];
      Right       : Group_Array := [others => 0];
      Left_Count  : Natural := 0;
      Right_Count : Natural := 0;
      Seen_Double : Boolean := False;
      Pos         : Natural := 0;
      Len         : constant Natural := Text'Length;
      Val         : Unsigned_16;
      Dig_Cnt     : Natural;
      D           : Integer;
      C           : Character;
      Full        : Group_Array := [others => 0];
      Zeros       : Natural;
   begin
      Addr := Zero_IPv6;
      OK   := False;

      if Len < 2 or else Len > 39 then
         return;
      end if;

      --  Check leading "::"
      if Text (Text'First) = ':' then
         if Text (Text'First + 1) /= ':' then
            return;
         end if;
         Seen_Double := True;
         Pos         := 2;
         if Pos = Len then
            --  "::" is all zeros
            OK := True;
            return;
         end if;
      end if;

      while Pos < Len loop
         pragma Loop_Invariant (Pos <= Len);
         pragma Loop_Invariant (Left_Count <= 8);
         pragma Loop_Invariant (Right_Count <= 8);
         pragma Loop_Invariant (if not Seen_Double then Right_Count = 0);
         pragma Loop_Invariant (Left_Count + Right_Count <= 8);
         pragma Loop_Variant (Increases => Pos);

         Val     := 0;
         Dig_Cnt := 0;
         while Pos < Len and then Text (Text'First + Pos) /= ':' loop
            pragma Loop_Invariant (Pos < Len);
            pragma Loop_Invariant (Dig_Cnt <= 4);
            pragma Loop_Invariant (Pos = Pos'Loop_Entry + Dig_Cnt);
            pragma Loop_Variant (Increases => Pos);

            C := Text (Text'First + Pos);
            D := Hex_Digit_Value (C);
            if D < 0 or else Dig_Cnt = 4 then
               return;
            end if;
            Val     := Shift_Left (Val, 4) or Unsigned_16 (D);
            Dig_Cnt := Dig_Cnt + 1;
            Pos     := Pos + 1;
         end loop;

         if Dig_Cnt = 0 then
            return;
         end if;

         if not Seen_Double then
            if Left_Count = 8 then
               return;
            end if;
            Left_Count        := Left_Count + 1;
            Left (Left_Count) := Val;
         else
            if Left_Count + Right_Count >= 8 then
               return;
            end if;
            Right_Count         := Right_Count + 1;
            Right (Right_Count) := Val;
         end if;

         if Pos < Len then
            --  Current character is ':'
            Pos := Pos + 1;
            if Pos = Len then
               --  Trailing single ':' is invalid
               return;
            end if;

            if Text (Text'First + Pos) = ':' then
               if Seen_Double then
                  --  Second "::" is invalid
                  return;
               end if;
               Seen_Double := True;
               Pos         := Pos + 1;
               if Pos = Len then
                  exit;
               end if;
            end if;
         end if;
      end loop;

      if Seen_Double then
         if Left_Count + Right_Count >= 8 then
            return;
         end if;
         Zeros := 8 - Left_Count - Right_Count;
         for I in 1 .. Left_Count loop
            Full (I) := Left (I);
         end loop;
         for I in 1 .. Right_Count loop
            Full (Left_Count + Zeros + I) := Right (I);
         end loop;
      else
         if Left_Count /= 8 then
            return;
         end if;
         Full := Left;
      end if;

      for G in 1 .. 8 loop
         Addr (2 * G - 1) := Octet (Shift_Right (Full (G), 8));
         Addr (2 * G)     := Octet (Full (G) and 16#00FF#);
      end loop;
      OK := True;
   end Parse_IPv6_Literal;

   procedure Next_Token
     (Line  : String;
      Start : Natural;
      Tok_F : out Natural;
      Tok_L : out Natural;
      Found : out Boolean)
     with Pre  => Line'Length <= 1_024 and then Start <= Line'Length,
          Post => (if Found then
                     Tok_F < Line'Length
                     and then Tok_L < Line'Length
                     and then Tok_F <= Tok_L
                     and then Tok_F >= Start
                   else
                     Tok_F = 0 and then Tok_L = 0);

   procedure Next_Token
     (Line  : String;
      Start : Natural;
      Tok_F : out Natural;
      Tok_L : out Natural;
      Found : out Boolean)
   is
      P   : Natural := Start;
      Len : constant Natural := Line'Length;
      C   : Character;
   begin
      Tok_F := 0;
      Tok_L := 0;
      Found := False;

      while P < Len and then Is_Space_Or_Tab (Line (Line'First + P)) loop
         pragma Loop_Invariant (P >= Start and then P < Len);
         pragma Loop_Variant (Increases => P);
         P := P + 1;
      end loop;

      if P >= Len then
         return;
      end if;

      C := Line (Line'First + P);
      if C = '#' or else C = ';' or else C = ASCII.CR or else C = ASCII.LF then
         return;
      end if;

      Tok_F := P;
      while P < Len
        and then not Is_Space_Or_Tab (Line (Line'First + P))
        and then Line (Line'First + P) /= '#'
        and then Line (Line'First + P) /= ';'
        and then Line (Line'First + P) /= ASCII.CR
        and then Line (Line'First + P) /= ASCII.LF
      loop
         pragma Loop_Invariant (P >= Tok_F and then P < Len);
         pragma Loop_Variant (Increases => P);
         P := P + 1;
      end loop;

      Tok_L := P - 1;
      Found := True;
   end Next_Token;

   procedure Parse_Resolv_Conf_Line
     (Line  : String;
      Addr  : out IPv4_Address;
      Found : out Boolean)
   is
      T1_F, T1_L : Natural;
      T2_F, T2_L : Natural;
      Has_T1     : Boolean;
      Has_T2     : Boolean;
      Parse_OK   : Boolean;
   begin
      Addr  := Zero_IPv4;
      Found := False;

      Next_Token (Line, 0, T1_F, T1_L, Has_T1);
      if not Has_T1 then
         return;
      end if;

      if not Equal_Case_Insensitive
               (Line (Line'First + T1_F .. Line'First + T1_L), "nameserver")
      then
         return;
      end if;

      Next_Token (Line, T1_L + 1, T2_F, T2_L, Has_T2);
      if not Has_T2 then
         return;
      end if;

      if (T2_L - T2_F + 1) > 256 then
         return;
      end if;

      Parse_IPv4_Literal
        (Line (Line'First + T2_F .. Line'First + T2_L), Addr, Parse_OK);
      if Parse_OK then
         Found := True;
      else
         Addr := Zero_IPv4;
      end if;
   end Parse_Resolv_Conf_Line;

   procedure Match_Hosts_Line
     (Line        : String;
      Target_Host : String;
      Is_IPv6     : out Boolean;
      IPv4        : out IPv4_Address;
      IPv6        : out IPv6_Address;
      Found       : out Boolean)
   is
      IP_F, IP_L : Natural;
      Has_IP     : Boolean;
      V4_OK      : Boolean;
      V6_OK      : Boolean;
      Cand_V4    : IPv4_Address;
      Cand_V6    : IPv6_Address := Zero_IPv6;
      Pos        : Natural;
      A_F, A_L   : Natural;
      Has_Alias  : Boolean;
   begin
      Is_IPv6 := False;
      IPv4    := Zero_IPv4;
      IPv6    := Zero_IPv6;
      Found   := False;

      if Target_Host'Length = 0 then
         return;
      end if;

      Next_Token (Line, 0, IP_F, IP_L, Has_IP);
      if not Has_IP or else (IP_L - IP_F + 1) > 256 then
         return;
      end if;

      Parse_IPv4_Literal
        (Line (Line'First + IP_F .. Line'First + IP_L), Cand_V4, V4_OK);
      if not V4_OK then
         Parse_IPv6_Literal
           (Line (Line'First + IP_F .. Line'First + IP_L), Cand_V6, V6_OK);
         if not V6_OK then
            return;
         end if;
      end if;

      Pos := IP_L + 1;
      while Pos < Line'Length loop
         pragma Loop_Invariant (Pos <= Line'Length);
         pragma Loop_Variant (Increases => Pos);

         Next_Token (Line, Pos, A_F, A_L, Has_Alias);
         exit when not Has_Alias;

         if Equal_Case_Insensitive
              (Line (Line'First + A_F .. Line'First + A_L), Target_Host)
         then
            if V4_OK then
               Is_IPv6 := False;
               IPv4    := Cand_V4;
               IPv6    := Zero_IPv6;
            else
               Is_IPv6 := True;
               IPv4    := Zero_IPv4;
               IPv6    := Cand_V6;
            end if;
            Found := True;
            return;
         end if;

         Pos := A_L + 1;
      end loop;
   end Match_Hosts_Line;

end HTTP2_Webserver.DNS_Local;
