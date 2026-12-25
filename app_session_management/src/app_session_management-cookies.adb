--  Implementation of App_Session_Management.Cookies.

with HTTP2.Types;

package body App_Session_Management.Cookies
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;

   Expired_Date : constant String := "Thu, 01 Jan 1970 00:00:00 GMT";

   function Is_OWS (B : PG_Wire.Types.Octet) return Boolean is
     (B = Character'Pos (' ') or else B = Character'Pos (ASCII.HT));

   function Name_Matches_Slice
     (Target : Bounded_Cookie_Name;
      Buf    : PG_Wire.Types.Octet_Array;
      First  : Natural;
      Length : Natural) return Boolean
     with Pre => First >= Buf'First
                 and then First <= Buf'Last
                 and then Length >= 1
                 and then Length - 1 <= Buf'Last - First;

   function Name_Matches_Slice
     (Target : Bounded_Cookie_Name;
      Buf    : PG_Wire.Types.Octet_Array;
      First  : Natural;
      Length : Natural) return Boolean
   is
   begin
      if Target.Length /= Length then
         return False;
      end if;

      for I in 0 .. Length - 1 loop
         if Target.Data (1 + I) /= Buf (First + I) then
            return False;
         end if;
      end loop;
      return True;
   end Name_Matches_Slice;

   function Is_Cookie_Header_Name
     (Item : HTTP2.HPACK.Field_Line) return Boolean;

   function Is_Cookie_Header_Name
     (Item : HTTP2.HPACK.Field_Line) return Boolean
   is
      Cookie_Name : constant String := "cookie";
   begin
      if Item.Name_Len /= Cookie_Name'Length then
         return False;
      end if;

      for I in 1 .. Cookie_Name'Length loop
         if Item.Name (I) /=
           HTTP2.Types.Octet (Character'Pos (Cookie_Name (I)))
         then
            return False;
         end if;
      end loop;
      return True;
   end Is_Cookie_Header_Name;

   procedure Append_String
     (Header : in out Bounded_Set_Cookie;
      Text   : String;
      OK     : out Boolean)
     with Pre  => Is_Header_Safe_Bytes (Header)
                  and then
                    (for all I in Text'Range =>
                       Is_Printable_ASCII_No_CTL
                         (PG_Wire.Types.Octet (Character'Pos (Text (I))))),
          Post => Is_Header_Safe_Bytes (Header)
                  and then
                    (if OK then
                       Header.Length = Header'Old.Length + Text'Length
                     else
                       Header = Header'Old);

   procedure Append_String
     (Header : in out Bounded_Set_Cookie;
      Text   : String;
      OK     : out Boolean)
   is
   begin
      if Text'Length > Max_Set_Cookie_Length - Header.Length then
         OK := False;
         return;
      end if;

      for K in 0 .. Text'Length - 1 loop
         Header.Data (Header.Length + 1 + K) :=
           PG_Wire.Types.Octet (Character'Pos (Text (Text'First + K)));
         pragma Loop_Invariant
           (for all I in 1 .. Header.Length + 1 + K =>
              Is_Printable_ASCII_No_CTL (Header.Data (I)));
      end loop;
      Header.Length := Header.Length + Text'Length;
      OK := True;
   end Append_String;

   procedure Append_Octets
     (Header : in out Bounded_Set_Cookie;
      Data   : PG_Wire.Types.Octet_Array;
      OK     : out Boolean)
     with Pre  => Is_Header_Safe_Bytes (Header)
                  and then
                    (for all I in Data'Range =>
                       Is_Printable_ASCII_No_CTL (Data (I))),
          Post => Is_Header_Safe_Bytes (Header)
                  and then
                    (if OK then
                       Header.Length = Header'Old.Length + Data'Length
                     else
                       Header = Header'Old);

   procedure Append_Octets
     (Header : in out Bounded_Set_Cookie;
      Data   : PG_Wire.Types.Octet_Array;
      OK     : out Boolean)
   is
   begin
      if Data'Length > Max_Set_Cookie_Length - Header.Length then
         OK := False;
         return;
      end if;

      for K in 0 .. Data'Length - 1 loop
         Header.Data (Header.Length + 1 + K) := Data (Data'First + K);
         pragma Loop_Invariant
           (for all I in 1 .. Header.Length + 1 + K =>
              Is_Printable_ASCII_No_CTL (Header.Data (I)));
      end loop;
      Header.Length := Header.Length + Data'Length;
      OK := True;
   end Append_Octets;

   procedure Append_Duration_Decimal
     (Header : in out Bounded_Set_Cookie;
      Value  : Duration_Seconds;
      OK     : out Boolean)
     with Pre  => Is_Header_Safe_Bytes (Header),
          Post => Is_Header_Safe_Bytes (Header)
                  and then
                    (if OK then Header.Length > Header'Old.Length
                     else Header = Header'Old);

   procedure Append_Duration_Decimal
     (Header : in out Bounded_Set_Cookie;
      Value  : Duration_Seconds;
      OK     : out Boolean)
   is
      Buf   : PG_Wire.Types.Octet_Array (1 .. 20) := [others => 0];
      Len   : Natural range 0 .. 20 := 0;
      Cur   : Duration_Seconds := Value;
      Digit : Duration_Seconds;
      Out_B : PG_Wire.Types.Octet_Array (1 .. 20) := [others => 0];
   begin
      if Value = 0 then
         Out_B (1) := Character'Pos ('0');
         Append_Octets (Header, Out_B (1 .. 1), OK);
         return;
      end if;

      for I in 1 .. 20 loop
         exit when Cur = 0;
         pragma Loop_Invariant (Len < I);
         pragma Loop_Invariant
           (for all K in 1 .. Len =>
              Buf (K) >= Character'Pos ('0')
              and then Buf (K) <= Character'Pos ('9'));
         Digit := Cur mod 10;
         Cur   := Cur / 10;
         Len   := Len + 1;
         Buf (Len) := PG_Wire.Types.Octet (Character'Pos ('0') + Digit);
      end loop;

      pragma Assert (Len >= 1);
      for K in 1 .. Len loop
         Out_B (K) := Buf (Len - K + 1);
         pragma Loop_Invariant
           (for all J in 1 .. K =>
              Is_Printable_ASCII_No_CTL (Out_B (J)));
      end loop;

      Append_Octets (Header, Out_B (1 .. Len), OK);
   end Append_Duration_Decimal;

   procedure Append_Common_Attributes
     (Config : Cookie_Config;
      Header : in out Bounded_Set_Cookie;
      OK     : out Boolean)
     with Pre  => Is_Valid_Cookie_Config (Config)
                  and then Is_Header_Safe_Bytes (Header),
          Post => Is_Header_Safe_Bytes (Header)
                  and then
                    (if OK then Header.Length >= Header'Old.Length
                     else Header = Header'Old);

   procedure Append_Common_Attributes
     (Config : Cookie_Config;
      Header : in out Bounded_Set_Cookie;
      OK     : out Boolean)
   is
      Tmp : Bounded_Set_Cookie := Header;
   begin
      Append_String (Tmp, "; Path=", OK);
      if not OK then
         return;
      end if;

      Append_Octets (Tmp, Config.Path.Data (1 .. Config.Path.Length), OK);
      if not OK then
         return;
      end if;

      if Config.Has_Domain then
         Append_String (Tmp, "; Domain=", OK);
         if not OK then
            return;
         end if;
         Append_Octets
           (Tmp, Config.Domain.Data (1 .. Config.Domain.Length), OK);
         if not OK then
            return;
         end if;
      end if;

      if Config.Secure then
         Append_String (Tmp, "; Secure", OK);
         if not OK then
            return;
         end if;
      end if;

      if Config.Http_Only then
         Append_String (Tmp, "; HttpOnly", OK);
         if not OK then
            return;
         end if;
      end if;

      case Config.Same_Site is
         when SameSite_Strict =>
            Append_String (Tmp, "; SameSite=Strict", OK);
         when SameSite_Lax =>
            Append_String (Tmp, "; SameSite=Lax", OK);
         when SameSite_None =>
            Append_String (Tmp, "; SameSite=None", OK);
      end case;
      if not OK then
         return;
      end if;

      Header := Tmp;
   end Append_Common_Attributes;

   procedure Parse_Cookie_Header
     (Header_Value : PG_Wire.Types.Octet_Array;
      Target_Name  : Bounded_Cookie_Name;
      Token        : out Bounded_Token;
      Status       : out Session_Status)
   is
      Found      : Boolean := False;
      Found_Tok  : Bounded_Token := Empty_Token;
      Pos        : Natural;
      End_Pos    : Natural;
      Seg_End    : Natural;
      Name_First : Natural;
      Name_Len   : Natural;
      Eq_Pos     : Natural;
      Val_First  : Natural;
      Val_Len    : Natural;
      Is_Target  : Boolean;
   begin
      Token := Empty_Token;

      if not Is_Valid_Cookie_Name (Target_Name) then
         Status := Status_Cookie_Invalid_Name;
         return;
      end if;

      if Header_Value'Length > Max_Cookie_Header_Length then
         Status := Status_Cookie_Too_Long;
         return;
      end if;

      if Header_Value'Length = 0 then
         Status := Status_Cookie_Not_Found;
         return;
      end if;

      --  Reject any CTL, CR, LF, NUL, or non-ASCII byte upfront.
      for I in Header_Value'Range loop
         declare
            B : constant PG_Wire.Types.Octet := Header_Value (I);
         begin
            if not Is_Printable_ASCII_No_CTL (B)
              and then B /= Character'Pos (ASCII.HT)
            then
               Status := Status_Cookie_Malformed;
               return;
            end if;
         end;
      end loop;

      Pos     := Header_Value'First;
      End_Pos := Header_Value'Last;

      loop
         pragma Loop_Invariant (Pos >= Header_Value'First);
         pragma Loop_Invariant (Pos <= End_Pos);
         pragma Loop_Invariant
           (if Found then
              Found_Tok.Length in 1 .. Max_Token_Length
              and then
                (for all I in 1 .. Found_Tok.Length =>
                   Is_Cookie_Octet (Found_Tok.Data (I)))
            else
              Found_Tok.Length = 0);
         pragma Loop_Variant (Decreases => End_Pos - Pos);

         --  Find end of current ';' delimited segment.
         Seg_End := Pos;
         while Seg_End <= End_Pos
           and then Header_Value (Seg_End) /= Character'Pos (';')
         loop
            pragma Loop_Invariant (Seg_End >= Pos);
            pragma Loop_Invariant (Seg_End <= End_Pos);
            exit when Seg_End = End_Pos;
            Seg_End := Seg_End + 1;
         end loop;

         declare
            Has_Semi : constant Boolean :=
              Header_Value (Seg_End) = Character'Pos (';');
            Seg_Last : Natural;
         begin
            if Has_Semi then
               --  Reject leading ';', empty ";;", or trailing ';'.
               if Seg_End = Pos or else Seg_End = End_Pos then
                  Status := Status_Cookie_Malformed;
                  return;
               end if;
               Seg_Last := Seg_End - 1;
            else
               Seg_Last := Seg_End;
            end if;

            --  Trim leading OWS on segment name.
            Name_First := Pos;
            while Name_First <= Seg_Last
              and then Is_OWS (Header_Value (Name_First))
            loop
               pragma Loop_Invariant (Name_First >= Pos);
               pragma Loop_Invariant (Name_First <= Seg_Last);
               exit when Name_First = Seg_Last;
               Name_First := Name_First + 1;
            end loop;

            --  Reject whitespace-only segment.
            if Is_OWS (Header_Value (Name_First)) then
               Status := Status_Cookie_Malformed;
               return;
            end if;

            --  Find '=' inside segment.
            Eq_Pos := Name_First;
            while Eq_Pos <= Seg_Last
              and then Header_Value (Eq_Pos) /= Character'Pos ('=')
            loop
               pragma Loop_Invariant (Eq_Pos >= Name_First);
               pragma Loop_Invariant (Eq_Pos <= Seg_Last);
               exit when Eq_Pos = Seg_Last;
               Eq_Pos := Eq_Pos + 1;
            end loop;

            if Header_Value (Eq_Pos) /= Character'Pos ('=') then
               Status := Status_Cookie_Malformed;
               return;
            end if;

            --  Name must be non-empty.
            if Eq_Pos = Name_First then
               Status := Status_Cookie_Malformed;
               return;
            end if;

            Name_Len := Eq_Pos - Name_First;

            --  Validate every byte of the cookie name is RFC 9110 tchar.
            for I in 0 .. Name_Len - 1 loop
               if not Is_Token_Char (Header_Value (Name_First + I)) then
                  Status := Status_Cookie_Malformed;
                  return;
               end if;
            end loop;

            --  Compute value bounds and trim trailing OWS.
            if Eq_Pos = Seg_Last then
               Val_First := Eq_Pos;
               Val_Len   := 0;
            else
               declare
                  Val_Last : Natural := Seg_Last;
               begin
                  Val_First := Eq_Pos + 1;
                  while Val_Last >= Val_First
                    and then Is_OWS (Header_Value (Val_Last))
                  loop
                     pragma Loop_Invariant (Val_Last >= Val_First);
                     pragma Loop_Invariant (Val_Last <= Seg_Last);
                     exit when Val_Last = Val_First;
                     Val_Last := Val_Last - 1;
                  end loop;

                  if Is_OWS (Header_Value (Val_Last)) then
                     Val_Len := 0;
                  else
                     Val_Len := (Val_Last - Val_First) + 1;
                  end if;
               end;
            end if;

            --  Validate every byte of the cookie value is a cookie-octet.
            if Val_Len > 0 then
               for I in 0 .. Val_Len - 1 loop
                  if not Is_Cookie_Octet (Header_Value (Val_First + I)) then
                     Status := Status_Cookie_Malformed;
                     return;
                  end if;
                  pragma Loop_Invariant
                    (for all K in 0 .. I =>
                       Is_Cookie_Octet (Header_Value (Val_First + K)));
               end loop;
            end if;

            Is_Target :=
              Name_Matches_Slice (Target_Name, Header_Value, Name_First,
                                  Name_Len);
            if Is_Target then
               if Found then
                  Status := Status_Cookie_Duplicate;
                  return;
               end if;

               if Val_Len = 0 then
                  Status := Status_Cookie_Malformed;
                  return;
               end if;

               if Val_Len > Max_Token_Length then
                  Status := Status_Cookie_Too_Long;
                  return;
               end if;

               Found_Tok := Empty_Token;
               Found_Tok.Length := Val_Len;
               for I in 0 .. Val_Len - 1 loop
                  Found_Tok.Data (1 + I) := Header_Value (Val_First + I);
                  pragma Loop_Invariant
                    (for all K in 1 .. I + 1 =>
                       Is_Cookie_Octet (Found_Tok.Data (K)));
               end loop;
               Found := True;
            end if;

            exit when not Has_Semi;
            Pos := Seg_End + 1;
         end;
      end loop;

      if Found then
         Token  := Found_Tok;
         Status := Status_OK;
      else
         Status := Status_Cookie_Not_Found;
      end if;
   end Parse_Cookie_Header;

   procedure Extract_Session_Cookie_From_Headers
     (Fields      : HTTP2.HPACK.Field_List;
      Target_Name : Bounded_Cookie_Name;
      Token       : out Bounded_Token;
      Status      : out Session_Status)
   is
      Found     : Boolean := False;
      Found_Tok : Bounded_Token := Empty_Token;
   begin
      Token := Empty_Token;

      if not Is_Valid_Cookie_Name (Target_Name) then
         Status := Status_Cookie_Invalid_Name;
         return;
      end if;

      for I in 1 .. Fields.Count loop
         pragma Loop_Invariant
           (if Found then
              Found_Tok.Length in 1 .. Max_Token_Length
              and then
                (for all K in 1 .. Found_Tok.Length =>
                   Is_Cookie_Octet (Found_Tok.Data (K)))
            else
              Found_Tok.Length = 0);

         if Is_Cookie_Header_Name (Fields.Items (I)) then
            declare
               V_Len  : constant HTTP2.HPACK.Field_Value_Length :=
                 Fields.Items (I).Value_Len;
               PG_Val : PG_Wire.Types.Octet_Array (1 .. V_Len) :=
                 [others => 0];
               Cur_T  : Bounded_Token;
               Cur_S  : Session_Status;
            begin
               if V_Len > 0 then
                  Copy_HTTP2_To_PG
                    (Fields.Items (I).Value (1 .. V_Len), PG_Val, V_Len);
               end if;

               Parse_Cookie_Header (PG_Val, Target_Name, Cur_T, Cur_S);
               if Cur_S = Status_OK then
                  if Found then
                     Status := Status_Cookie_Duplicate;
                     return;
                  end if;
                  Found_Tok := Cur_T;
                  Found     := True;
               elsif Cur_S /= Status_Cookie_Not_Found then
                  Status := Cur_S;
                  return;
               end if;
            end;
         end if;
      end loop;

      if Found then
         Token  := Found_Tok;
         Status := Status_OK;
      else
         Status := Status_Cookie_Not_Found;
      end if;
   end Extract_Session_Cookie_From_Headers;

   procedure Format_Set_Cookie
     (Config  : Cookie_Config;
      Token   : Bounded_Token;
      Max_Age : Duration_Seconds;
      Header  : out Bounded_Set_Cookie;
      Status  : out Session_Status)
   is
      Buf : Bounded_Set_Cookie := Empty_Set_Cookie;
      OK  : Boolean;
   begin
      Header := Empty_Set_Cookie;

      if not Is_Valid_Cookie_Config (Config) then
         Status := Status_Cookie_Invalid_Attr;
         return;
      end if;

      if Token.Length = 0
        or else
          not (for all I in 1 .. Token.Length =>
                 Is_Cookie_Octet (Token.Data (I)))
      then
         Status := Status_Invalid_Token;
         return;
      end if;

      Append_Octets (Buf, Config.Name.Data (1 .. Config.Name.Length), OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_String (Buf, "=", OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_Octets (Buf, Token.Data (1 .. Token.Length), OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_String (Buf, "; Max-Age=", OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_Duration_Decimal (Buf, Max_Age, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_Common_Attributes (Config, Buf, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      pragma Assert (Buf.Length >= 1);
      Header := Buf;
      Status := Status_OK;
   end Format_Set_Cookie;

   procedure Format_Expired_Set_Cookie
     (Config : Cookie_Config;
      Header : out Bounded_Set_Cookie;
      Status : out Session_Status)
   is
      Buf : Bounded_Set_Cookie := Empty_Set_Cookie;
      OK  : Boolean;
   begin
      Header := Empty_Set_Cookie;

      if not Is_Valid_Cookie_Config (Config) then
         Status := Status_Cookie_Invalid_Attr;
         return;
      end if;

      Append_Octets (Buf, Config.Name.Data (1 .. Config.Name.Length), OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_String (Buf, "=; Max-Age=0; Expires=" & Expired_Date, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Append_Common_Attributes (Config, Buf, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      pragma Assert (Buf.Length >= 1);
      Header := Buf;
      Status := Status_OK;
   end Format_Expired_Set_Cookie;

   procedure Append_Set_Cookie_Header
     (Fields : in out HTTP2.HPACK.Field_List;
      Header : Bounded_Set_Cookie)
   is
      Name_Str : constant String := "set-cookie";
      H2_Name  : HTTP2.Types.Octet_Array (1 .. Name_Str'Length);
      H2_Val   : HTTP2.Types.Octet_Array (1 .. Header.Length);
   begin
      for I in Name_Str'Range loop
         H2_Name (I) := HTTP2.Types.Octet (Character'Pos (Name_Str (I)));
      end loop;
      Copy_PG_To_HTTP2 (Header.Data (1 .. Header.Length), H2_Val,
                        Header.Length);
      Fields.Count := Fields.Count + 1;
      Fields.Items (Fields.Count) :=
        HTTP2.HPACK.Make_Field_Line (H2_Name, H2_Val);
   end Append_Set_Cookie_Header;

end App_Session_Management.Cookies;
