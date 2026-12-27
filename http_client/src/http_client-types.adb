--  Implementation of HTTP_Client.Types.

package body HTTP_Client.Types
  with SPARK_Mode => On
is
   function To_Lower_Byte (B : Octet) return Octet is
     (if B in 65 .. 90 then B + 32 else B);

   function Is_TChar (B : Octet) return Boolean is
   begin
      if B in Character'Pos ('0') .. Character'Pos ('9')
        or else B in Character'Pos ('A') .. Character'Pos ('Z')
        or else B in Character'Pos ('a') .. Character'Pos ('z')
      then
         return True;
      end if;

      case B is
         when Character'Pos ('!')
            | Character'Pos ('#')
            | Character'Pos ('$')
            | Character'Pos ('%')
            | Character'Pos ('&')
            | Character'Pos (''')
            | Character'Pos ('*')
            | Character'Pos ('+')
            | Character'Pos ('-')
            | Character'Pos ('.')
            | Character'Pos ('^')
            | Character'Pos ('_')
            | Character'Pos ('`')
            | Character'Pos ('|')
            | Character'Pos ('~') =>
            return True;
         when others =>
            return False;
      end case;
   end Is_TChar;

   function Is_Valid_Header_Name (Name : Octet_Array) return Boolean is
   begin
      if Name'Length = 0
        or else Name'Length > HTTP2.HPACK.Max_Field_Name_Len
      then
         return False;
      end if;

      for I in Name'Range loop
         if not Is_TChar (Name (I)) then
            return False;
         end if;
      end loop;
      return True;
   end Is_Valid_Header_Name;

   function Is_Valid_Header_Value (Value : Octet_Array) return Boolean is
   begin
      if Value'Length > HTTP2.HPACK.Max_Field_Value_Len then
         return False;
      end if;

      for I in Value'Range loop
         declare
            B : constant Octet := Value (I);
         begin
            --  Reject NUL, CR, LF, DEL, and all CTLs other than HTAB (9).
            if B /= 9 and then (B < 32 or else B = 127) then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_Header_Value;

   function Is_Valid_Host (H : Bounded_Host) return Boolean is
   begin
      if H.Length = 0 then
         return False;
      end if;

      --  RFC 3986 bracketed IPv6 literal: "[...]" with hex, ':', or '.'
      --  and at least one ':'.
      if H.Data (1) = '[' then
         declare
            Has_Colon : Boolean := False;
         begin
            if H.Length < 4 or else H.Data (H.Length) /= ']' then
               return False;
            end if;
            for I in 2 .. H.Length - 1 loop
               declare
                  C : constant Character := H.Data (I);
               begin
                  if C = ':' then
                     Has_Colon := True;
                  elsif not (C in '0' .. '9'
                             or else C in 'a' .. 'f'
                             or else C in 'A' .. 'F'
                             or else C = '.')
                  then
                     return False;
                  end if;
               end;
            end loop;
            return Has_Colon;
         end;
      end if;

      for I in 1 .. H.Length loop
         declare
            C : constant Character := H.Data (I);
         begin
            if C <= ' ' or else C >= ASCII.DEL
              or else C = '/' or else C = '\'
              or else C = '?' or else C = '#'
              or else C = '@' or else C = ':'
              or else C = '[' or else C = ']'
            then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_Host;

   function Unbracket_Host (H : Bounded_Host) return String is
   begin
      if H.Length >= 4
        and then H.Data (1) = '['
        and then H.Data (H.Length) = ']'
      then
         return H.Data (2 .. H.Length - 1);
      end if;
      return H.Data (1 .. H.Length);
   end Unbracket_Host;

   function Is_Valid_Target (T : Bounded_Target) return Boolean is
   begin
      if T.Length = 0 then
         return False;
      end if;

      if T.Data (1) /= '/'
        and then not (T.Length = 1 and then T.Data (1) = '*')
      then
         return False;
      end if;

      for I in 1 .. T.Length loop
         declare
            C : constant Character := T.Data (I);
         begin
            if C <= ' ' or else C >= ASCII.DEL then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_Target;

   procedure Make_Host
     (S      : String;
      Host   : out Bounded_Host;
      Status : out Client_Status)
   is
   begin
      Host := Empty_Host;
      if S'Length = 0 or else S'Length > Max_Host_Length then
         Status := Status_Invalid_Request;
         return;
      end if;

      for I in 0 .. S'Length - 1 loop
         pragma Loop_Invariant (Host.Length = 0);
         Host.Data (1 + I) := S (S'First + I);
      end loop;
      Host.Length := S'Length;

      if Is_Valid_Host (Host) then
         Status := Status_OK;
      else
         Host   := Empty_Host;
         Status := Status_Invalid_Request;
      end if;
   end Make_Host;

   procedure Make_Target
     (S      : String;
      Target : out Bounded_Target;
      Status : out Client_Status)
   is
   begin
      Target := Empty_Target;
      if S'Length = 0 or else S'Length > Max_Target_Length then
         Status := Status_Invalid_Request;
         return;
      end if;

      for I in 0 .. S'Length - 1 loop
         pragma Loop_Invariant (Target.Length = 0);
         Target.Data (1 + I) := S (S'First + I);
      end loop;
      Target.Length := S'Length;

      if Is_Valid_Target (Target) then
         Status := Status_OK;
      else
         Target := Empty_Target;
         Status := Status_Invalid_Request;
      end if;
   end Make_Target;

   function Empty_Request return Request_Spec is
      R : Request_Spec;
   begin
      R.Target.Data (1) := '/';
      R.Target.Length   := 1;
      return R;
   end Empty_Request;

   function Is_Valid_Request (Req : Request_Spec) return Boolean is
   begin
      if not Is_Valid_Host (Req.Host)
        or else not Is_Valid_Target (Req.Target)
      then
         return False;
      end if;

      if Req.Target.Length = 1
        and then Req.Target.Data (1) = '*'
        and then Req.Method /= Method_OPTIONS
      then
         return False;
      end if;

      for I in 1 .. Req.Headers.Count loop
         declare
            Name : constant Octet_Array :=
              HTTP2.HPACK.Field_Name (Req.Headers, I);
            Val  : constant Octet_Array :=
              HTTP2.HPACK.Field_Value (Req.Headers, I);
         begin
            if not Is_Valid_Header_Name (Name)
              or else not Is_Valid_Header_Value (Val)
            then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_Request;

   procedure Add_Header
     (Req    : in out Request_Spec;
      Name   : String;
      Value  : String;
      Status : out Client_Status)
   is
      Line : HTTP2.HPACK.Field_Line;
      OK   : Boolean;
   begin
      if Name'Length = 0
        or else Name'Length > HTTP2.HPACK.Max_Field_Name_Len
        or else Value'Length > HTTP2.HPACK.Max_Field_Value_Len
      then
         Status := Status_Invalid_Header;
         return;
      end if;

      if Req.Headers.Count = HTTP2.HPACK.Max_Header_Fields then
         Status := Status_Too_Many_Headers;
         return;
      end if;

      Line := HTTP2.HPACK.Make_Field_From_String (Name, Value);
      if not Is_Valid_Header_Name (Line.Name (1 .. Line.Name_Len))
        or else not Is_Valid_Header_Value (Line.Value (1 .. Line.Value_Len))
      then
         Status := Status_Invalid_Header;
         return;
      end if;

      HTTP2.HPACK.Try_Append_Field_Line (Req.Headers, Line, OK);
      if not OK then
         Status := Status_Header_Too_Large;
         return;
      end if;
      Status := Status_OK;
   end Add_Header;

   function Equal_Ignore_Case
     (Buf : Octet_Array;
      Str : String) return Boolean
   is
   begin
      if Buf'Length /= Str'Length then
         return False;
      end if;

      for I in 0 .. Buf'Length - 1 loop
         declare
            A : constant Octet := To_Lower_Byte (Buf (Buf'First + I));
            B : constant Octet :=
              To_Lower_Byte (Octet (Character'Pos (Str (Str'First + I))));
         begin
            if A /= B then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Equal_Ignore_Case;

   function Has_Header
     (Headers : HTTP2.HPACK.Field_List;
      Name    : String) return Boolean
   is
   begin
      for I in 1 .. Headers.Count loop
         if Equal_Ignore_Case
              (HTTP2.HPACK.Field_Name (Headers, I), Name)
         then
            return True;
         end if;
      end loop;
      return False;
   end Has_Header;

   procedure Find_Header
     (Headers : HTTP2.HPACK.Field_List;
      Name    : String;
      Found   : out Boolean;
      Index   : out HTTP2.HPACK.Field_Index)
   is
   begin
      Found := False;
      Index := HTTP2.HPACK.Field_Index'First;
      for I in 1 .. Headers.Count loop
         pragma Loop_Invariant (not Found);
         if Equal_Ignore_Case
              (HTTP2.HPACK.Field_Name (Headers, I), Name)
         then
            Found := True;
            Index := I;
            return;
         end if;
      end loop;
   end Find_Header;

   procedure Parse_URL
     (URL    : String;
      Scheme : out Scheme_Kind;
      Host   : out Bounded_Host;
      Port   : out Port_Number;
      Target : out Bounded_Target;
      Status : out Client_Status)
   is
      Pos        : Natural;
      Auth_Start : Natural;
      Auth_End   : Natural;
      Colon_Pos  : Natural := 0;
      Host_End   : Natural;
      Port_Acc   : Natural := 0;
      Tmp_Stat   : Client_Status;
   begin
      Scheme := Scheme_HTTP;
      Host   := Empty_Host;
      Port   := 80;
      Target := Empty_Target;

      if URL'Length < 8 then
         Status := Status_Invalid_URL;
         return;
      end if;

      --  Check scheme prefix (http:// or https://)
      if URL'Length >= 8
        and then URL (URL'First .. URL'First + 6) = "http://"
      then
         Scheme     := Scheme_HTTP;
         Port       := 80;
         Auth_Start := URL'First + 7;
      elsif URL'Length >= 9
        and then URL (URL'First .. URL'First + 7) = "https://"
      then
         Scheme     := Scheme_HTTPS;
         Port       := 443;
         Auth_Start := URL'First + 8;
      else
         Status := Status_Invalid_URL;
         return;
      end if;

      if Auth_Start > URL'Last then
         Status := Status_Invalid_URL;
         return;
      end if;

      --  Find end of authority ('/' or '?' or end of string)
      Auth_End := URL'Last;
      Pos      := Auth_Start;
      if URL (Auth_Start) = '[' then
         declare
            Close_Brk : Natural := 0;
         begin
            while Pos <= URL'Last loop
               pragma Loop_Invariant (Pos in Auth_Start .. URL'Last);
               pragma Loop_Invariant
                 (Close_Brk = 0
                  or else Close_Brk in Auth_Start + 1 .. Pos - 1);
               pragma Loop_Invariant
                 (Colon_Pos = 0
                  or else (Colon_Pos in Auth_Start + 2 .. Pos - 1
                           and then Colon_Pos < URL'Last));
               if URL (Pos) = '/' or else URL (Pos) = '?' then
                  Auth_End := Pos - 1;
                  exit;
               end if;
               if URL (Pos) = '#' or else URL (Pos) = '@' then
                  Status := Status_Invalid_URL;
                  return;
               end if;
               if URL (Pos) = ']' then
                  if Close_Brk /= 0 or else Pos = Auth_Start then
                     Status := Status_Invalid_URL;
                     return;
                  end if;
                  Close_Brk := Pos;
               elsif Close_Brk /= 0 then
                  if Pos = Close_Brk + 1 then
                     if URL (Pos) /= ':' or else Pos = URL'Last then
                        Status := Status_Invalid_URL;
                        return;
                     end if;
                     Colon_Pos := Pos;
                  end if;
               end if;
               exit when Pos = URL'Last;
               Pos := Pos + 1;
            end loop;

            if Close_Brk = 0 or else Auth_End < Close_Brk then
               Status := Status_Invalid_URL;
               return;
            end if;
            if Close_Brk < Auth_End and then Colon_Pos = 0 then
               Status := Status_Invalid_URL;
               return;
            end if;
         end;
      else
         while Pos <= URL'Last loop
            pragma Loop_Invariant (Pos in Auth_Start .. URL'Last);
            pragma Loop_Invariant
              (Colon_Pos = 0
               or else (Colon_Pos in Auth_Start .. Pos - 1
                        and then Colon_Pos < URL'Last));
            if URL (Pos) = '/' or else URL (Pos) = '?' then
               Auth_End := Pos - 1;
               exit;
            end if;
            if URL (Pos) = '#' or else URL (Pos) = '@'
              or else URL (Pos) = '[' or else URL (Pos) = ']'
            then
               Status := Status_Invalid_URL;
               return;
            end if;
            if URL (Pos) = ':' and then Colon_Pos = 0 then
               if Pos = URL'Last then
                  Status := Status_Invalid_URL;
                  return;
               end if;
               Colon_Pos := Pos;
            end if;
            exit when Pos = URL'Last;
            Pos := Pos + 1;
         end loop;
      end if;

      if Auth_End < Auth_Start then
         Status := Status_Invalid_URL;
         return;
      end if;

      if Colon_Pos /= 0 then
         if Colon_Pos = Auth_Start or else Colon_Pos = Auth_End then
            Status := Status_Invalid_URL;
            return;
         end if;
         Host_End := Colon_Pos - 1;

         --  Parse decimal port 1 .. 65535
         for I in Colon_Pos + 1 .. Auth_End loop
            pragma Loop_Invariant (Port_Acc <= 65_535);
            declare
               C : constant Character := URL (I);
               D : Natural;
            begin
               if C not in '0' .. '9' then
                  Status := Status_Invalid_URL;
                  return;
               end if;
               D := Character'Pos (C) - Character'Pos ('0');
               if Port_Acc > (65_535 - D) / 10 then
                  Status := Status_Invalid_URL;
                  return;
               end if;
               Port_Acc := Port_Acc * 10 + D;
            end;
         end loop;

         if Port_Acc = 0 then
            Status := Status_Invalid_URL;
            return;
         end if;
         Port := Port_Number (Port_Acc);
      else
         Host_End := Auth_End;
      end if;

      Make_Host (URL (Auth_Start .. Host_End), Host, Tmp_Stat);
      if Tmp_Stat /= Status_OK then
         Status := Status_Invalid_URL;
         return;
      end if;

      --  Extract target (default "/" if omitted, or "/?..." if '?'-prefixed)
      if Auth_End = URL'Last then
         Make_Target ("/", Target, Tmp_Stat);
      elsif URL (Auth_End + 1) = '?' then
         declare
            Q_Len : constant Natural := URL'Last - Auth_End;
         begin
            if Q_Len + 1 > Max_Target_Length then
               Status := Status_Invalid_URL;
               return;
            end if;
            Target := Empty_Target;
            Target.Data (1) := '/';
            for I in 0 .. Q_Len - 1 loop
               pragma Loop_Invariant (Target.Length = 0);
               Target.Data (2 + I) := URL (Auth_End + 1 + I);
            end loop;
            Target.Length := Q_Len + 1;
            if Is_Valid_Target (Target) then
               Tmp_Stat := Status_OK;
            else
               Target   := Empty_Target;
               Tmp_Stat := Status_Invalid_URL;
            end if;
         end;
      else
         Make_Target (URL (Auth_End + 1 .. URL'Last), Target, Tmp_Stat);
      end if;

      if Tmp_Stat /= Status_OK then
         Host   := Empty_Host;
         Target := Empty_Target;
         Status := Status_Invalid_URL;
         return;
      end if;

      Status := Status_OK;
   end Parse_URL;

end HTTP_Client.Types;
