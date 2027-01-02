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

   procedure Parse_Resolv_Conf_Nameserver
     (Line  : String;
      NS    : out Nameserver_Entry;
      Found : out Boolean)
   is
      T1_F, T1_L : Natural;
      T2_F, T2_L : Natural;
      Has_T1     : Boolean;
      Has_T2     : Boolean;
      V4         : IPv4_Address;
      V6         : IPv6_Address;
      OK_V4      : Boolean;
      OK_V6      : Boolean;
   begin
      NS    := Empty_Nameserver;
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
      if not Has_T2 or else (T2_L - T2_F + 1) > 256 then
         return;
      end if;

      Parse_IPv4_Literal
        (Line (Line'First + T2_F .. Line'First + T2_L), V4, OK_V4);
      if OK_V4 then
         NS    := (Is_IPv6 => False, IPv4 => V4, IPv6 => Zero_IPv6,
                   Port    => 53);
         Found := True;
         return;
      end if;

      Parse_IPv6_Literal
        (Line (Line'First + T2_F .. Line'First + T2_L), V6, OK_V6);
      if OK_V6 then
         NS    := (Is_IPv6 => True, IPv4 => Zero_IPv4, IPv6 => V6,
                   Port    => 53);
         Found := True;
      end if;
   end Parse_Resolv_Conf_Nameserver;

   procedure Append_Nameserver
     (List : in out Nameserver_List;
      NS   : Nameserver_Entry)
   is
   begin
      if List.Count = Max_Nameservers then
         return;
      end if;
      for I in 1 .. List.Count loop
         if List.Items (I).Is_IPv6 = NS.Is_IPv6
           and then List.Items (I).Port = NS.Port
           and then ((not NS.Is_IPv6 and then List.Items (I).IPv4 = NS.IPv4)
                     or else (NS.Is_IPv6
                              and then List.Items (I).IPv6 = NS.IPv6))
         then
            return;
         end if;
      end loop;
      List.Count              := List.Count + 1;
      List.Items (List.Count) := NS;
   end Append_Nameserver;

   procedure Parse_Resolv_Conf_Search_Line
     (Line    : String;
      Domains : in out Search_Domain_List;
      Matched : out Boolean)
   is
      T1_F, T1_L : Natural;
      Has_T1     : Boolean;
      Is_Search  : Boolean;
      Is_Domain  : Boolean;
      Pos        : Natural;
      Tok_F      : Natural;
      Tok_L      : Natural;
      Has_Tok    : Boolean;
      Tok_Len    : Natural;
      Buf        : Hostname_Buffer;
   begin
      Matched := False;
      Next_Token (Line, 0, T1_F, T1_L, Has_T1);
      if not Has_T1 then
         return;
      end if;

      Is_Search := Equal_Case_Insensitive
        (Line (Line'First + T1_F .. Line'First + T1_L), "search");
      Is_Domain := Equal_Case_Insensitive
        (Line (Line'First + T1_F .. Line'First + T1_L), "domain");
      if not Is_Search and then not Is_Domain then
         return;
      end if;

      Matched := True;
      Domains := Empty_Search_Domain_List;
      Pos     := T1_L + 1;

      declare
         Max_Items : constant Search_Domain_Count :=
           (if Is_Domain then 1 else Max_Search_Domains);
      begin
         while Pos < Line'Length and then Domains.Count < Max_Items loop
            pragma Loop_Invariant (Pos <= Line'Length);
            pragma Loop_Invariant (Search_Domains_Valid (Domains));
            pragma Loop_Variant (Increases => Pos);

            Next_Token (Line, Pos, Tok_F, Tok_L, Has_Tok);
            exit when not Has_Tok;

            Tok_Len := Tok_L - Tok_F + 1;
            if Tok_Len <= Max_Hostname_Length
              and then Is_Valid_Hostname
                (Line (Line'First + Tok_F .. Line'First + Tok_L))
            then
               Buf := Empty_Hostname;
               Buf.Length := Tok_Len;
               for K in 0 .. Tok_Len - 1 loop
                  pragma Loop_Invariant
                    (for all J in 0 .. K - 1 =>
                       Buf.Data (1 + J) = Line (Line'First + Tok_F + J));
                  Buf.Data (1 + K) := Line (Line'First + Tok_F + K);
               end loop;
               Domains.Count                 := Domains.Count + 1;
               Domains.Items (Domains.Count) := Buf;
               Lemma_Valid_Hostname_Equal
                 (Line (Line'First + Tok_F .. Line'First + Tok_L),
                  Domains.Items (Domains.Count).Data (1 .. Tok_Len));
            end if;

            Pos := Tok_L + 1;
         end loop;
      end;
   end Parse_Resolv_Conf_Search_Line;

   procedure Append_Candidate_String
     (Candidates : in out Candidate_Name_List;
      Name       : String)
     with Pre  => Name'Length <= Max_Hostname_Length
                  and then Candidates_Valid (Candidates),
          Post => Candidates_Valid (Candidates);

   procedure Append_Candidate_String
     (Candidates : in out Candidate_Name_List;
      Name       : String)
   is
      Buf       : Hostname_Buffer := Empty_Hostname;
      Old_Count : constant Candidate_Count := Candidates.Count;
   begin
      if Old_Count = Max_Candidate_Names
        or else Name'Length = 0
        or else not Is_Valid_Hostname (Name)
      then
         return;
      end if;

      Buf.Length := Name'Length;
      for K in 0 .. Name'Length - 1 loop
         pragma Loop_Invariant
           (for all J in 0 .. K - 1 =>
              Buf.Data (1 + J) = Name (Name'First + J));
         Buf.Data (1 + K) := Name (Name'First + K);
      end loop;
      Candidates.Count              := Old_Count + 1;
      Candidates.Items (Old_Count + 1) := Buf;
      Lemma_Valid_Hostname_Equal
        (Name, Candidates.Items (Old_Count + 1).Data (1 .. Name'Length));
      pragma Assert
        (for all I in 1 .. Old_Count =>
           Candidates.Items (I).Length > 0
           and then Is_Valid_Hostname
             (Candidates.Items (I).Data (1 .. Candidates.Items (I).Length)));
   end Append_Candidate_String;

   procedure Append_Search_Variants
     (Candidates : in out Candidate_Name_List;
      Host       : String;
      Domains    : Search_Domain_List)
     with Pre  => Host'Length in 1 .. Max_Hostname_Length
                  and then Candidates_Valid (Candidates),
          Post => Candidates_Valid (Candidates);

   procedure Append_Search_Variants
     (Candidates : in out Candidate_Name_List;
      Host       : String;
      Domains    : Search_Domain_List)
   is
      Combined : Hostname_String := [others => ' '];
      D_Len    : Hostname_Length;
      Tot_Len  : Natural;
   begin
      for I in 1 .. Domains.Count loop
         pragma Loop_Invariant (Candidates_Valid (Candidates));

         D_Len := Domains.Items (I).Length;
         if D_Len > 0 and then Host'Length + 1 + D_Len <= Max_Hostname_Length
         then
            Tot_Len := Host'Length + 1 + D_Len;
            for K in 0 .. Host'Length - 1 loop
               Combined (1 + K) := Host (Host'First + K);
            end loop;
            Combined (Host'Length + 1) := '.';
            for K in 1 .. D_Len loop
               Combined (Host'Length + 1 + K) := Domains.Items (I).Data (K);
            end loop;
            Append_Candidate_String (Candidates, Combined (1 .. Tot_Len));
         end if;
      end loop;
   end Append_Search_Variants;

   procedure Build_Search_Candidates
     (Host       : String;
      Domains    : Search_Domain_List;
      Candidates : out Candidate_Name_List)
   is
      Dots : Natural := 0;
   begin
      Candidates := Empty_Candidate_List;
      if Host'Length = 0 or else not Is_Valid_Hostname (Host) then
         return;
      end if;

      --  FQDN ending in '.' never gets search suffixes appended.
      if Host (Host'Last) = '.' then
         Append_Candidate_String (Candidates, Host);
         return;
      end if;

      for I in Host'Range loop
         pragma Loop_Invariant (Dots <= I - Host'First);
         if Host (I) = '.' then
            Dots := Dots + 1;
         end if;
      end loop;

      if Dots = 0 and then Domains.Count > 0 then
         Append_Search_Variants (Candidates, Host, Domains);
         Append_Candidate_String (Candidates, Host);
      else
         Append_Candidate_String (Candidates, Host);
         Append_Search_Variants (Candidates, Host, Domains);
      end if;
   end Build_Search_Candidates;

   procedure Append_Merged_Answer
     (Merged : in out Merged_Endpoint_List;
      Ans    : Answer_Record)
     with Pre  => (if Merged.Count > 0
                   then Merged.Has_Min_TTL
                   else not Merged.Has_Min_TTL),
          Post => (if Merged.Count > 0
                   then Merged.Has_Min_TTL
                   else not Merged.Has_Min_TTL);

   procedure Append_Merged_Answer
     (Merged : in out Merged_Endpoint_List;
      Ans    : Answer_Record)
   is
   begin
      if Merged.Count = Max_Merged_Endpoints then
         return;
      end if;

      for I in 1 .. Merged.Count loop
         if Merged.Items (I).Kind = Ans.Kind
           and then ((Ans.Kind = Addr_IPv4
                      and then Merged.Items (I).IPv4 = Ans.IPv4)
                     or else (Ans.Kind = Addr_IPv6
                              and then Merged.Items (I).IPv6 = Ans.IPv6))
         then
            return;
         end if;
      end loop;

      if not Merged.Has_Min_TTL or else Ans.TTL < Merged.Min_TTL then
         Merged.Min_TTL     := Ans.TTL;
         Merged.Has_Min_TTL := True;
      end if;
      Merged.Count                := Merged.Count + 1;
      Merged.Items (Merged.Count) := Ans;
   end Append_Merged_Answer;

   procedure Merge_Happy_Eyeballs
     (V6_Resp : Decoded_Response;
      Has_V6  : Boolean;
      V4_Resp : Decoded_Response;
      Has_V4  : Boolean;
      Merged  : out Merged_Endpoint_List)
   is
      Idx_V6 : Natural := 1;
      Idx_V4 : Natural := 1;
      Lim_V6 : constant Natural :=
        (if Has_V6 then V6_Resp.Answer_Count else 0);
      Lim_V4 : constant Natural :=
        (if Has_V4 then V4_Resp.Answer_Count else 0);
   begin
      Merged := Empty_Merged_List;

      for Step in 1 .. Max_Answers * 2 loop
         pragma Loop_Invariant (Idx_V6 in 1 .. Max_Answers + 1);
         pragma Loop_Invariant (Idx_V4 in 1 .. Max_Answers + 1);
         pragma Loop_Invariant
           (if Merged.Count > 0
            then Merged.Has_Min_TTL
            else not Merged.Has_Min_TTL);

         exit when Merged.Count = Max_Merged_Endpoints;
         exit when Idx_V6 > Lim_V6 and then Idx_V4 > Lim_V4;

         --  Advance to next IPv6 answer (preferred first per RFC 8305)
         while Idx_V6 <= Lim_V6
           and then V6_Resp.Answers (Idx_V6).Kind /= Addr_IPv6
         loop
            pragma Loop_Invariant (Idx_V6 in 1 .. Lim_V6);
            pragma Loop_Variant (Increases => Idx_V6);
            Idx_V6 := Idx_V6 + 1;
         end loop;
         if Idx_V6 <= Lim_V6 then
            Append_Merged_Answer (Merged, V6_Resp.Answers (Idx_V6));
            Idx_V6 := Idx_V6 + 1;
         end if;

         exit when Merged.Count = Max_Merged_Endpoints;

         --  Advance to next IPv4 answer
         while Idx_V4 <= Lim_V4
           and then V4_Resp.Answers (Idx_V4).Kind /= Addr_IPv4
         loop
            pragma Loop_Invariant (Idx_V4 in 1 .. Lim_V4);
            pragma Loop_Variant (Increases => Idx_V4);
            Idx_V4 := Idx_V4 + 1;
         end loop;
         if Idx_V4 <= Lim_V4 then
            Append_Merged_Answer (Merged, V4_Resp.Answers (Idx_V4));
            Idx_V4 := Idx_V4 + 1;
         end if;
      end loop;
   end Merge_Happy_Eyeballs;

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

   function Host_To_Net_16 (V : Positive) return Interfaces.Unsigned_16 is
      U : constant Interfaces.Unsigned_16 := Interfaces.Unsigned_16 (V);
   begin
      return Interfaces.Shift_Left (U and 16#00FF#, 8)
        or Interfaces.Shift_Right (U and 16#FF00#, 8);
   end Host_To_Net_16;

   function Pack_IPv4_Network_Order
     (B : IPv4_Address) return Interfaces.Unsigned_32
   is
   begin
      return Interfaces.Unsigned_32 (B (1))
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (B (2)), 8)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (B (3)), 16)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (B (4)), 24);
   end Pack_IPv4_Network_Order;

   procedure Format_IPv4_Network_Order
     (Net_Addr : Interfaces.Unsigned_32;
      Output   : out String;
      Out_Len  : out Natural)
   is
      Pos : Natural := 0;

      procedure Append_Octet (Byte_Val : Interfaces.Unsigned_32)
        with Pre  => Output'Length >= 15 and then Pos <= 12,
             Post => Pos in Pos'Old + 1 .. Pos'Old + 3;

      procedure Append_Octet (Byte_Val : Interfaces.Unsigned_32) is
         B : constant Natural := Natural (Byte_Val and 16#FF#);
      begin
         if B >= 100 then
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + B / 100);
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + (B / 10) mod 10);
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + B mod 10);
         elsif B >= 10 then
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + B / 10);
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + B mod 10);
         else
            Pos := Pos + 1;
            Output (Output'First + (Pos - 1)) :=
              Character'Val (Character'Pos ('0') + B);
         end if;
      end Append_Octet;
   begin
      Output  := [others => ' '];
      Out_Len := 0;
      if Output'Length < 15 then
         return;
      end if;
      Append_Octet (Net_Addr);
      Pos := Pos + 1;
      Output (Output'First + (Pos - 1)) := '.';
      Append_Octet (Interfaces.Shift_Right (Net_Addr, 8));
      Pos := Pos + 1;
      Output (Output'First + (Pos - 1)) := '.';
      Append_Octet (Interfaces.Shift_Right (Net_Addr, 16));
      Pos := Pos + 1;
      Output (Output'First + (Pos - 1)) := '.';
      Append_Octet (Interfaces.Shift_Right (Net_Addr, 24));
      Out_Len := Pos;
   end Format_IPv4_Network_Order;

   procedure Next_Line_Span
     (Text       : String;
      Start_Off  : Natural;
      Line_First : out Natural;
      Line_Last  : out Natural;
      Next_Off   : out Natural;
      Has_Line   : out Boolean)
     with Pre  => Start_Off <= Text'Length,
          Post => (if Has_Line then
                     Next_Off > Start_Off
                     and then Next_Off <= Text'Length
                     and then Line_First >= Start_Off
                     and then Line_Last <= Text'Length
                     and then (if Line_Last >= Line_First then
                                 Line_Last - Line_First + 1 <= 1_024)
                   else
                     Next_Off = Text'Length);

   procedure Next_Line_Span
     (Text       : String;
      Start_Off  : Natural;
      Line_First : out Natural;
      Line_Last  : out Natural;
      Next_Off   : out Natural;
      Has_Line   : out Boolean)
   is
      P   : Natural := Start_Off;
      End_Off : Natural;
   begin
      Line_First := Start_Off;
      Line_Last  := Start_Off;
      Next_Off   := Text'Length;
      Has_Line   := False;

      if Start_Off >= Text'Length then
         return;
      end if;

      while P < Text'Length
        and then Text (Text'First + P) /= ASCII.LF
      loop
         pragma Loop_Invariant (P in Start_Off .. Text'Length);
         pragma Loop_Variant (Increases => P);
         P := P + 1;
      end loop;

      End_Off := P;
      if End_Off > Start_Off
        and then Text (Text'First + (End_Off - 1)) = ASCII.CR
      then
         End_Off := End_Off - 1;
      end if;

      Line_First := Start_Off;
      if End_Off > Start_Off then
         if End_Off - Start_Off > 1_024 then
            Line_Last := Start_Off + 1_023;
         else
            Line_Last := End_Off - 1;
         end if;
      else
         Line_Last := Start_Off;
      end if;

      if P < Text'Length then
         Next_Off := P + 1;
      else
         Next_Off := Text'Length;
      end if;
      Has_Line := True;
   end Next_Line_Span;

   procedure Append_Unique_Host_Endpoint
     (Merged : in out Merged_Endpoint_List;
      Is_V6  : Boolean;
      V4     : IPv4_Address;
      V6     : IPv6_Address);

   procedure Append_Unique_Host_Endpoint
     (Merged : in out Merged_Endpoint_List;
      Is_V6  : Boolean;
      V4     : IPv4_Address;
      V6     : IPv6_Address)
   is
      Cand : constant Answer_Record :=
        (Kind => (if Is_V6 then Addr_IPv6 else Addr_IPv4),
         TTL  => 0,
         IPv4 => (if Is_V6 then Zero_IPv4 else V4),
         IPv6 => (if Is_V6 then V6 else Zero_IPv6));
   begin
      if Merged.Count = Max_Merged_Endpoints then
         return;
      end if;
      for I in 1 .. Merged.Count loop
         if Merged.Items (I).Kind = Cand.Kind
           and then ((Is_V6 and then Merged.Items (I).IPv6 = Cand.IPv6)
                     or else (not Is_V6
                              and then Merged.Items (I).IPv4 = Cand.IPv4))
         then
            return;
         end if;
      end loop;
      Merged.Count := Merged.Count + 1;
      Merged.Items (Merged.Count) := Cand;
   end Append_Unique_Host_Endpoint;

   procedure Resolve_Host_From_Buffer
     (Host       : String;
      Hosts_Text : String;
      Merged     : out Merged_Endpoint_List)
   is
      V4         : IPv4_Address;
      V6         : IPv6_Address;
      Lit_OK     : Boolean;
      Off        : Natural := 0;
      L_First    : Natural;
      L_Last     : Natural;
      Next_Off   : Natural;
      Has_Line   : Boolean;
      Is_V6      : Boolean;
      Hit        : Boolean;
   begin
      Merged := Empty_Merged_List;

      if Host'Length = 0 or else Host'Length > Max_Hostname_Length then
         return;
      end if;

      Parse_IPv4_Literal (Host, V4, Lit_OK);
      if Lit_OK then
         Append_Unique_Host_Endpoint (Merged, False, V4, Zero_IPv6);
         return;
      end if;

      Parse_IPv6_Literal (Host, V6, Lit_OK);
      if Lit_OK then
         Append_Unique_Host_Endpoint (Merged, True, Zero_IPv4, V6);
         return;
      end if;

      while Off < Hosts_Text'Length
        and then Merged.Count < Max_Merged_Endpoints
      loop
         pragma Loop_Invariant (Off <= Hosts_Text'Length);
         pragma Loop_Variant (Increases => Off);

         Next_Line_Span
           (Hosts_Text, Off, L_First, L_Last, Next_Off, Has_Line);
         exit when not Has_Line;

         if L_Last >= L_First
           and then L_Last < Hosts_Text'Length
           and then Hosts_Text (Hosts_Text'First + L_First) /= ASCII.LF
           and then Hosts_Text (Hosts_Text'First + L_First) /= ASCII.CR
         then
            Match_Hosts_Line
              (Hosts_Text (Hosts_Text'First + L_First
                           .. Hosts_Text'First + L_Last),
               Host, Is_V6, V4, V6, Hit);
            if Hit then
               Append_Unique_Host_Endpoint (Merged, Is_V6, V4, V6);
            end if;
         end if;

         Off := Next_Off;
      end loop;
   end Resolve_Host_From_Buffer;

   procedure Select_IPv4_Bind_Address
     (Host       : String;
      Hosts_Text : String;
      Addr       : out Interfaces.Unsigned_32;
      OK         : out Boolean)
   is
      V4     : IPv4_Address;
      Lit_OK : Boolean;
      Merged : Merged_Endpoint_List;
   begin
      Addr := 0;
      OK   := False;

      if Host = "" or else Host = "0.0.0.0" then
         Addr := 0;
         OK   := True;
         return;
      end if;

      if Host'Length <= 256 then
         Parse_IPv4_Literal (Host, V4, Lit_OK);
         if Lit_OK then
            Addr := Pack_IPv4_Network_Order (V4);
            OK   := True;
            return;
         end if;
      end if;

      Resolve_Host_From_Buffer (Host, Hosts_Text, Merged);
      for I in 1 .. Merged.Count loop
         if Merged.Items (I).Kind = Addr_IPv4 then
            Addr := Pack_IPv4_Network_Order (Merged.Items (I).IPv4);
            OK   := True;
            return;
         end if;
      end loop;
   end Select_IPv4_Bind_Address;

   procedure Parse_Resolv_Conf_Buffer_IPv4
     (Text  : String;
      Addr  : out IPv4_Address;
      Found : out Boolean)
   is
      Off      : Natural := 0;
      L_First  : Natural;
      L_Last   : Natural;
      Next_Off : Natural;
      Has_Line : Boolean;
      Cand     : IPv4_Address;
      Hit      : Boolean;
   begin
      Addr  := Zero_IPv4;
      Found := False;

      while Off < Text'Length loop
         pragma Loop_Invariant (Off <= Text'Length);
         pragma Loop_Variant (Increases => Off);

         Next_Line_Span (Text, Off, L_First, L_Last, Next_Off, Has_Line);
         exit when not Has_Line;

         if L_Last >= L_First
           and then L_Last < Text'Length
           and then Text (Text'First + L_First) /= ASCII.LF
           and then Text (Text'First + L_First) /= ASCII.CR
         then
            Parse_Resolv_Conf_Line
              (Text (Text'First + L_First .. Text'First + L_Last), Cand, Hit);
            if Hit then
               Addr  := Cand;
               Found := True;
               return;
            end if;
         end if;

         Off := Next_Off;
      end loop;
   end Parse_Resolv_Conf_Buffer_IPv4;

   procedure Parse_Resolv_Conf_Buffer
     (Text           : String;
      Nameservers    : out Nameserver_List;
      Search_Domains : out Search_Domain_List)
   is
      Off      : Natural := 0;
      L_First  : Natural;
      L_Last   : Natural;
      Next_Off : Natural;
      Has_Line : Boolean;
      NS       : Nameserver_Entry;
      NS_Hit   : Boolean;
      S_Match  : Boolean;
   begin
      Nameservers    := Empty_Nameserver_List;
      Search_Domains := Empty_Search_Domain_List;

      while Off < Text'Length loop
         pragma Loop_Invariant (Off <= Text'Length);
         pragma Loop_Invariant (Search_Domains_Valid (Search_Domains));
         pragma Loop_Variant (Increases => Off);

         Next_Line_Span (Text, Off, L_First, L_Last, Next_Off, Has_Line);
         exit when not Has_Line;

         if L_Last >= L_First
           and then L_Last < Text'Length
           and then Text (Text'First + L_First) /= ASCII.LF
           and then Text (Text'First + L_First) /= ASCII.CR
         then
            Parse_Resolv_Conf_Nameserver
              (Text (Text'First + L_First .. Text'First + L_Last), NS, NS_Hit);
            if NS_Hit then
               Append_Nameserver (Nameservers, NS);
            else
               Parse_Resolv_Conf_Search_Line
                 (Text (Text'First + L_First .. Text'First + L_Last),
                  Search_Domains, S_Match);
               if S_Match and then Search_Domains.Count = 0 then
                  Search_Domains := Empty_Search_Domain_List;
               end if;
            end if;
         end if;

         Off := Next_Off;
      end loop;
   end Parse_Resolv_Conf_Buffer;

end HTTP2_Webserver.DNS_Local;
