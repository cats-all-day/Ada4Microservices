--  Implementation of HTTP_Client.HTTP1 (RFC 9112).

with HTTP2.HPACK;
with HTTP2.Fields;

package body HTTP_Client.HTTP1
  with SPARK_Mode => On
is
   CR : constant Octet := 13;
   LF : constant Octet := 10;
   SP : constant Octet := 32;
   HT : constant Octet := 9;

   procedure Append_String
     (Buf : in out Octet_Array;
      Len : in out Natural;
      S   : String;
      OK  : out Boolean)
     with Pre  => Len <= Buf'Length,
          Post => Len <= Buf'Length;

   procedure Append_Octets
     (Buf  : in out Octet_Array;
      Len  : in out Natural;
      Data : Octet_Array;
      OK   : out Boolean)
     with Pre  => Len <= Buf'Length,
          Post => Len <= Buf'Length;

   procedure Append_CRLF
     (Buf : in out Octet_Array;
      Len : in out Natural;
      OK  : out Boolean)
     with Pre  => Len <= Buf'Length,
          Post => Len <= Buf'Length;

   procedure Append_Natural
     (Buf : in out Octet_Array;
      Len : in out Natural;
      Val : Natural;
      OK  : out Boolean)
     with Pre  => Len <= Buf'Length,
          Post => Len <= Buf'Length;

   procedure Fail_Parser
     (P      : in out HTTP1_Parser;
      Reason : Client_Status)
     with Post => P.State = State_Error and then P.Error_Status = Reason;

   procedure Parse_Status_Line (P : in out HTTP1_Parser);
   procedure Parse_Header_Line (P : in out HTTP1_Parser);
   procedure Finalize_Headers (P : in out HTTP1_Parser);
   procedure Parse_Chunk_Size_Line (P : in out HTTP1_Parser);
   procedure Parse_Trailer_Line (P : in out HTTP1_Parser);

   function Value_Has_Token_CI
     (Val   : Octet_Array;
      Token : String) return Boolean
     with Pre => Val'Length = 0
                 or else (Val'First >= 1 and then Val'Last < Positive'Last);

   function Transfer_Encoding_Ends_Chunked
     (Val : Octet_Array) return Boolean
     with Pre => Val'Length = 0
                 or else (Val'First >= 1 and then Val'Last < Positive'Last);

   procedure Append_String
     (Buf : in out Octet_Array;
      Len : in out Natural;
      S   : String;
      OK  : out Boolean)
   is
   begin
      if S'Length > Buf'Length - Len then
         OK := False;
         return;
      end if;

      for I in 0 .. S'Length - 1 loop
         pragma Loop_Invariant (Len <= Buf'Length);
         Buf (Buf'First + Len + I) :=
           Octet (Character'Pos (S (S'First + I)));
      end loop;
      Len := Len + S'Length;
      OK  := True;
   end Append_String;

   procedure Append_Octets
     (Buf  : in out Octet_Array;
      Len  : in out Natural;
      Data : Octet_Array;
      OK   : out Boolean)
   is
   begin
      if Data'Length > Buf'Length - Len then
         OK := False;
         return;
      end if;

      for I in 0 .. Data'Length - 1 loop
         pragma Loop_Invariant (Len <= Buf'Length);
         Buf (Buf'First + Len + I) := Data (Data'First + I);
      end loop;
      Len := Len + Data'Length;
      OK  := True;
   end Append_Octets;

   procedure Append_CRLF
     (Buf : in out Octet_Array;
      Len : in out Natural;
      OK  : out Boolean)
   is
   begin
      if Buf'Length - Len < 2 then
         OK := False;
         return;
      end if;
      Buf (Buf'First + Len)     := CR;
      Buf (Buf'First + Len + 1) := LF;
      Len := Len + 2;
      OK  := True;
   end Append_CRLF;

   procedure Append_Natural
     (Buf : in out Octet_Array;
      Len : in out Natural;
      Val : Natural;
      OK  : out Boolean)
   is
      Digits_Buf : Octet_Array (1 .. 12) := [others => 0];
      Count      : Natural := 0;
      Rem_Val    : Natural := Val;
   begin
      if Rem_Val = 0 then
         Count := 1;
         Digits_Buf (1) := Character'Pos ('0');
      else
         while Rem_Val > 0 and then Count < 12 loop
            Count := Count + 1;
            Digits_Buf (Count) :=
              Octet (Character'Pos ('0') + (Rem_Val mod 10));
            Rem_Val := Rem_Val / 10;
            pragma Loop_Invariant (Count in 1 .. 12);
         end loop;
      end if;

      if Count > Buf'Length - Len then
         OK := False;
         return;
      end if;

      for I in 1 .. Count loop
         pragma Loop_Invariant (Len <= Buf'Length);
         Buf (Buf'First + Len + (I - 1)) := Digits_Buf (Count - I + 1);
      end loop;
      Len := Len + Count;
      OK  := True;
   end Append_Natural;

   procedure Encode_Request_Head
     (Req     : Request_Spec;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural;
      Status  : out Client_Status)
   is
      Pos      : Natural := 0;
      OK       : Boolean;
      Has_Host : Boolean;
      Has_CL   : Boolean;
      Has_TE   : Boolean;
   begin
      Out_Buf := [others => 0];
      Out_Len := 0;

      if not Is_Valid_Request (Req) then
         Status := Status_Invalid_Request;
         return;
      end if;

      Has_Host := Has_Header (Req.Headers, "host");
      Has_CL   := Has_Header (Req.Headers, "content-length");
      Has_TE   := Has_Header (Req.Headers, "transfer-encoding");

      --  Reject framing ambiguity on outbound requests.
      if Has_TE and then (Has_CL or else Req.Body_Len > 0) then
         Status := Status_Invalid_Header;
         return;
      end if;

      --  Request-line: METHOD SP request-target SP HTTP/1.1 CRLF
      Append_String (Out_Buf, Pos, Method_String (Req.Method), OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;
      Append_String (Out_Buf, Pos, " ", OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;
      Append_String
        (Out_Buf, Pos, Req.Target.Data (1 .. Req.Target.Length), OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;
      Append_String (Out_Buf, Pos, " HTTP/1.1", OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;
      Append_CRLF (Out_Buf, Pos, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      --  Auto-emit Host header unless caller supplied one.
      if not Has_Host then
         Append_String (Out_Buf, Pos, "Host: ", OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
         Append_String
           (Out_Buf, Pos, Req.Host.Data (1 .. Req.Host.Length), OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
         if Req.Port /= Default_Port (Req.Scheme) then
            Append_String (Out_Buf, Pos, ":", OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
            Append_Natural (Out_Buf, Pos, Req.Port, OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
         end if;
         Append_CRLF (Out_Buf, Pos, OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
      end if;

      --  Auto-emit Content-Length when body present or body-bearing method.
      if not Has_CL and then not Has_TE
        and then (Req.Body_Len > 0
                  or else Req.Method in Method_POST | Method_PUT |
                                        Method_PATCH)
      then
         Append_String (Out_Buf, Pos, "Content-Length: ", OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
         Append_Natural (Out_Buf, Pos, Req.Body_Len, OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
         Append_CRLF (Out_Buf, Pos, OK);
         if not OK then
            Status := Status_Buffer_Too_Small;
            return;
         end if;
      end if;

      --  Emit caller headers.
      for I in 1 .. Req.Headers.Count loop
         pragma Loop_Invariant (Pos <= Out_Buf'Length);
         declare
            Name : constant Octet_Array :=
              HTTP2.HPACK.Field_Name (Req.Headers, I);
            Val  : constant Octet_Array :=
              HTTP2.HPACK.Field_Value (Req.Headers, I);
         begin
            Append_Octets (Out_Buf, Pos, Name, OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
            Append_String (Out_Buf, Pos, ": ", OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
            Append_Octets (Out_Buf, Pos, Val, OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
            Append_CRLF (Out_Buf, Pos, OK);
            if not OK then
               Status := Status_Buffer_Too_Small;
               return;
            end if;
         end;
      end loop;

      --  Blank line terminating header section.
      Append_CRLF (Out_Buf, Pos, OK);
      if not OK then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      if Pos = 0 then
         Status := Status_Invalid_Request;
         return;
      end if;

      Out_Len := Pos;
      Status  := Status_OK;
   end Encode_Request_Head;

   procedure Fail_Parser
     (P      : in out HTTP1_Parser;
      Reason : Client_Status)
   is
   begin
      P.State        := State_Error;
      P.Error_Status := Reason;
   end Fail_Parser;

   procedure Initialize
     (P      : out HTTP1_Parser;
      Method : HTTP_Method)
   is
   begin
      P :=
        (State                 => State_Status_Line,
         Request_Method        => Method,
         Resp                  => Empty_Response_Head,
         Interim_Count         => 0,
         Line_Buf              => [others => 0],
         Line_Len              => 0,
         Remaining_Bytes       => 0,
         Chunk_CRLF_Seen_CR    => False,
         HTTP_Version_1_0      => False,
         Has_Keep_Alive        => False,
         Saw_Transfer_Encoding => False,
         Saw_Content_Length    => False,
         Error_Status          => Status_OK);
   end Initialize;

   function Value_Has_Token_CI
     (Val   : Octet_Array;
      Token : String) return Boolean
   is
      Start_Pos : Natural;
      End_Pos   : Natural;
      T_First   : Natural;
      T_Last    : Natural;
   begin
      if Val'Length = 0 or else Token'Length = 0 then
         return False;
      end if;

      Start_Pos := Val'First;
      while Start_Pos <= Val'Last loop
         pragma Loop_Invariant (Start_Pos in Val'First .. Val'Last);
         pragma Loop_Variant (Increases => Start_Pos);
         End_Pos := Start_Pos;
         while End_Pos <= Val'Last
           and then Val (End_Pos) /= Character'Pos (',')
         loop
            pragma Loop_Invariant (End_Pos in Start_Pos .. Val'Last);
            pragma Loop_Variant (Increases => End_Pos);
            End_Pos := End_Pos + 1;
         end loop;

         if End_Pos > Start_Pos then
            T_First := Start_Pos;
            T_Last  := End_Pos - 1;
            while T_First <= T_Last
              and then (Val (T_First) = SP or else Val (T_First) = HT)
            loop
               pragma Loop_Invariant (T_First in Start_Pos .. T_Last);
               pragma Loop_Variant (Increases => T_First);
               T_First := T_First + 1;
            end loop;
            while T_Last >= T_First
              and then (Val (T_Last) = SP or else Val (T_Last) = HT)
            loop
               pragma Loop_Invariant (T_Last in T_First .. End_Pos - 1);
               pragma Loop_Variant (Decreases => T_Last);
               T_Last := T_Last - 1;
            end loop;

            if T_First <= T_Last
              and then Equal_Ignore_Case (Val (T_First .. T_Last), Token)
            then
               return True;
            end if;
         end if;

         exit when End_Pos >= Val'Last;
         Start_Pos := End_Pos + 1;
      end loop;
      return False;
   end Value_Has_Token_CI;

   function Transfer_Encoding_Ends_Chunked
     (Val : Octet_Array) return Boolean
   is
      Last_Comma : Natural := 0;
      T_First    : Natural;
      T_Last     : Natural;
   begin
      if Val'Length = 0 then
         return False;
      end if;

      for I in Val'Range loop
         pragma Loop_Invariant
           (Last_Comma = 0 or else Last_Comma in Val'First .. I);
         if Val (I) = Character'Pos (',') then
            Last_Comma := I;
         end if;
      end loop;

      if Last_Comma = Val'Last then
         return False;
      end if;

      T_First := (if Last_Comma = 0 then Val'First else Last_Comma + 1);
      T_Last  := Val'Last;

      while T_First <= T_Last
        and then (Val (T_First) = SP or else Val (T_First) = HT)
      loop
         pragma Loop_Invariant (T_First in Val'First .. T_Last);
         pragma Loop_Variant (Increases => T_First);
         T_First := T_First + 1;
      end loop;
      while T_Last >= T_First
        and then (Val (T_Last) = SP or else Val (T_Last) = HT)
      loop
         pragma Loop_Invariant (T_Last in T_First .. Val'Last);
         pragma Loop_Variant (Decreases => T_Last);
         T_Last := T_Last - 1;
      end loop;

      return T_First <= T_Last
        and then Equal_Ignore_Case (Val (T_First .. T_Last), "chunked");
   end Transfer_Encoding_Ends_Chunked;

   procedure Parse_Status_Line (P : in out HTTP1_Parser) is
      --  Expected: "HTTP/1.1 SSS" or "HTTP/1.0 SSS [reason]"
      --  Minimum length = 12 ("HTTP/1.1 200")
      D1, D2, D3 : Natural;
      Code       : Natural;
   begin
      if P.Line_Len < 12 then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      --  Check "HTTP/1."
      if P.Line_Buf (1) /= Character'Pos ('H')
        or else P.Line_Buf (2) /= Character'Pos ('T')
        or else P.Line_Buf (3) /= Character'Pos ('T')
        or else P.Line_Buf (4) /= Character'Pos ('P')
        or else P.Line_Buf (5) /= Character'Pos ('/')
        or else P.Line_Buf (6) /= Character'Pos ('1')
        or else P.Line_Buf (7) /= Character'Pos ('.')
      then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      if P.Line_Buf (8) = Character'Pos ('1') then
         P.HTTP_Version_1_0 := False;
      elsif P.Line_Buf (8) = Character'Pos ('0') then
         P.HTTP_Version_1_0 := True;
      else
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      if P.Line_Buf (9) /= SP then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      if P.Line_Buf (10) not in Character'Pos ('0') .. Character'Pos ('9')
        or else
          P.Line_Buf (11) not in Character'Pos ('0') .. Character'Pos ('9')
        or else
          P.Line_Buf (12) not in Character'Pos ('0') .. Character'Pos ('9')
      then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      if P.Line_Len > 12 and then P.Line_Buf (13) /= SP then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      --  Validate optional reason-phrase bytes (reject NUL/CR/LF/CTLs).
      if P.Line_Len > 13 then
         if not Is_Valid_Header_Value (P.Line_Buf (14 .. P.Line_Len)) then
            Fail_Parser (P, Status_Invalid_Response);
            return;
         end if;
      end if;

      D1 := Natural (P.Line_Buf (10) - Character'Pos ('0'));
      D2 := Natural (P.Line_Buf (11) - Character'Pos ('0'));
      D3 := Natural (P.Line_Buf (12) - Character'Pos ('0'));
      Code := D1 * 100 + D2 * 10 + D3;

      if Code < 100 or else Code > 599 then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      P.Resp                  := Empty_Response_Head;
      P.Resp.Status_Code      := HTTP_Status_Code (Code);
      P.Resp.Connection_Close := P.HTTP_Version_1_0;
      P.Has_Keep_Alive        := False;
      P.Saw_Transfer_Encoding := False;
      P.Saw_Content_Length    := False;
      P.State                 := State_Headers;
   end Parse_Status_Line;

   procedure Parse_Header_Line (P : in out HTTP1_Parser) is
      Colon_Pos : Natural := 0;
      Val_First : Natural;
      Val_Last  : Natural;
      Name_Len  : Natural;
      Val_Len   : Natural;
      Line_Item : HTTP2.HPACK.Field_Line := HTTP2.HPACK.Empty_Field;
      CL_Val    : UInt32;
      CL_OK     : Boolean;
   begin
      if P.Line_Len = 0 then
         Finalize_Headers (P);
         return;
      end if;

      --  Reject obs-fold (RFC 9112 Section 5.2).
      if P.Line_Buf (1) = SP or else P.Line_Buf (1) = HT then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;

      for I in 1 .. P.Line_Len loop
         if P.Line_Buf (I) = Character'Pos (':') then
            Colon_Pos := I;
            exit;
         end if;
      end loop;

      if Colon_Pos <= 1 then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;

      Name_Len := Colon_Pos - 1;
      if not Is_Valid_Header_Name (P.Line_Buf (1 .. Name_Len)) then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;

      --  Trim optional leading/trailing OWS from field-value.
      Val_First := Colon_Pos + 1;
      Val_Last  := P.Line_Len;
      while Val_First <= Val_Last
        and then (P.Line_Buf (Val_First) = SP
                  or else P.Line_Buf (Val_First) = HT)
      loop
         pragma Loop_Invariant (Val_First in Colon_Pos + 1 .. Val_Last);
         Val_First := Val_First + 1;
      end loop;
      while Val_Last >= Val_First
        and then (P.Line_Buf (Val_Last) = SP
                  or else P.Line_Buf (Val_Last) = HT)
      loop
         pragma Loop_Invariant (Val_Last in Val_First .. P.Line_Len);
         Val_Last := Val_Last - 1;
      end loop;

      Val_Len := (if Val_First <= Val_Last then Val_Last - Val_First + 1
                  else 0);
      if Val_Len > HTTP2.HPACK.Max_Field_Value_Len then
         Fail_Parser (P, Status_Header_Too_Large);
         return;
      end if;

      if Val_Len > 0
        and then not Is_Valid_Header_Value (P.Line_Buf (Val_First .. Val_Last))
      then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;

      --  Track framing and connection headers.
      if Equal_Ignore_Case (P.Line_Buf (1 .. Name_Len), "content-length") then
         if Val_Len = 0 then
            Fail_Parser (P, Status_Invalid_Header);
            return;
         end if;
         HTTP2.Fields.Parse_Content_Length
           (P.Line_Buf (Val_First .. Val_Last), CL_Val, CL_OK);
         if not CL_OK then
            Fail_Parser (P, Status_Invalid_Header);
            return;
         end if;
         if P.Saw_Content_Length and then P.Resp.Content_Length /= CL_Val then
            Fail_Parser (P, Status_Invalid_Response);
            return;
         end if;
         P.Saw_Content_Length      := True;
         P.Resp.Has_Content_Length := True;
         P.Resp.Content_Length     := CL_Val;
      elsif Equal_Ignore_Case
              (P.Line_Buf (1 .. Name_Len), "transfer-encoding")
      then
         P.Saw_Transfer_Encoding := True;
         if Val_Len > 0
           and then Transfer_Encoding_Ends_Chunked
                      (P.Line_Buf (Val_First .. Val_Last))
         then
            P.Resp.Is_Chunked := True;
         else
            P.Resp.Is_Chunked := False;
         end if;
      elsif Equal_Ignore_Case (P.Line_Buf (1 .. Name_Len), "connection") then
         if Val_Len > 0 then
            if Value_Has_Token_CI
                 (P.Line_Buf (Val_First .. Val_Last), "close")
            then
               P.Resp.Connection_Close := True;
            elsif Value_Has_Token_CI
                    (P.Line_Buf (Val_First .. Val_Last), "keep-alive")
            then
               P.Has_Keep_Alive := True;
            end if;
         end if;
      end if;

      --  Store header in Response_Head.Headers.
      if P.Resp.Headers.Count = HTTP2.HPACK.Max_Header_Fields then
         Fail_Parser (P, Status_Too_Many_Headers);
         return;
      end if;

      for I in 1 .. Name_Len loop
         Line_Item.Name (I) := P.Line_Buf (I);
      end loop;
      Line_Item.Name_Len := Name_Len;

      if Val_Len > 0 then
         for I in 0 .. Val_Len - 1 loop
            Line_Item.Value (1 + I) := P.Line_Buf (Val_First + I);
         end loop;
      end if;
      Line_Item.Value_Len := Val_Len;

      declare
         Add_OK : Boolean;
      begin
         HTTP2.HPACK.Try_Append_Field_Line (P.Resp.Headers, Line_Item, Add_OK);
         if not Add_OK then
            Fail_Parser (P, Status_Header_Too_Large);
            return;
         end if;
      end;
   end Parse_Header_Line;

   procedure Finalize_Headers (P : in out HTTP1_Parser) is
   begin
      if P.HTTP_Version_1_0 and then P.Has_Keep_Alive then
         P.Resp.Connection_Close := False;
      end if;

      --  Interim 1xx response (except 101 Switching Protocols): consume and
      --  loop back to parse the next status line.
      if P.Resp.Status_Code in 100 .. 199 and then P.Resp.Status_Code /= 101
      then
         if P.Interim_Count >= Max_Interim_Responses then
            Fail_Parser (P, Status_Too_Many_Interim);
            return;
         end if;
         P.Interim_Count := P.Interim_Count + 1;
         P.State         := State_Status_Line;
         return;
      end if;

      --  RFC 9112 Section 6.3 Rule 1: HEAD, 101, 204, 304 have no body.
      if P.Request_Method = Method_HEAD
        or else P.Resp.Status_Code = 101
        or else P.Resp.Status_Code = 204
        or else P.Resp.Status_Code = 304
      then
         P.State := State_Complete;
         return;
      end if;

      --  RFC 9112 Section 6.3 Rule 3: reject conflicting TE + Content-Length.
      if P.Saw_Transfer_Encoding and then P.Saw_Content_Length then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      if P.Saw_Transfer_Encoding then
         if not P.Resp.Is_Chunked then
            Fail_Parser (P, Status_Invalid_Response);
            return;
         end if;
         P.State := State_Chunk_Size;
         return;
      end if;

      if P.Saw_Content_Length then
         if P.Resp.Content_Length = 0 then
            P.State := State_Complete;
         else
            P.Remaining_Bytes := P.Resp.Content_Length;
            P.State           := State_Body_Fixed;
         end if;
         return;
      end if;

      --  Close-delimited body until transport EOF.
      P.Resp.Connection_Close := True;
      P.State                 := State_Body_EOF;
   end Finalize_Headers;

   procedure Parse_Chunk_Size_Line (P : in out HTTP1_Parser) is
      Size_End : Natural := P.Line_Len;
      Acc      : UInt32  := 0;
      Nib      : UInt32;
      B        : Octet;
   begin
      if P.Line_Len = 0 then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      --  Strip optional ";chunk-ext" (and validate extension bytes).
      for I in 1 .. P.Line_Len loop
         if P.Line_Buf (I) = Character'Pos (';') then
            Size_End := I - 1;
            if I < P.Line_Len
              and then not Is_Valid_Header_Value
                             (P.Line_Buf (I + 1 .. P.Line_Len))
            then
               Fail_Parser (P, Status_Invalid_Response);
               return;
            end if;
            exit;
         end if;
      end loop;

      --  Trim optional trailing OWS before ';' (BWS).
      while Size_End > 0
        and then (P.Line_Buf (Size_End) = SP
                  or else P.Line_Buf (Size_End) = HT)
      loop
         pragma Loop_Invariant (Size_End <= P.Line_Len);
         Size_End := Size_End - 1;
      end loop;

      if Size_End = 0 then
         Fail_Parser (P, Status_Invalid_Response);
         return;
      end if;

      for I in 1 .. Size_End loop
         B := P.Line_Buf (I);
         if B in Character'Pos ('0') .. Character'Pos ('9') then
            Nib := UInt32 (B - Character'Pos ('0'));
         elsif B in Character'Pos ('a') .. Character'Pos ('f') then
            Nib := UInt32 (B - Character'Pos ('a')) + 10;
         elsif B in Character'Pos ('A') .. Character'Pos ('F') then
            Nib := UInt32 (B - Character'Pos ('A')) + 10;
         else
            Fail_Parser (P, Status_Invalid_Response);
            return;
         end if;

         if Acc > (UInt32'Last - Nib) / 16 then
            Fail_Parser (P, Status_Body_Too_Large);
            return;
         end if;
         Acc := Acc * 16 + Nib;
      end loop;

      if Acc = 0 then
         P.State := State_Trailers;
      else
         P.Remaining_Bytes := Acc;
         P.State           := State_Chunk_Data;
      end if;
   end Parse_Chunk_Size_Line;

   procedure Parse_Trailer_Line (P : in out HTTP1_Parser) is
   begin
      if P.Line_Len = 0 then
         P.State := State_Complete;
         return;
      end if;

      --  Validate trailer line has no NUL/CTL/obs-fold; discard trailer fields
      --  after validating well-formedness.
      if P.Line_Buf (1) = SP or else P.Line_Buf (1) = HT then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;
      if not Is_Valid_Header_Value (P.Line_Buf (1 .. P.Line_Len)) then
         Fail_Parser (P, Status_Invalid_Header);
         return;
      end if;
   end Parse_Trailer_Line;

   procedure Feed
     (P        : in out HTTP1_Parser;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Consumed : out Natural;
      Status   : out Client_Status)
   is
      Pos : Natural := 0;
      B   : Octet;
   begin
      Consumed := 0;

      if P.State = State_Complete then
         Status := Status_OK;
         return;
      elsif P.State = State_Error then
         Status :=
           (if P.Error_Status = Status_OK then
              Status_Protocol_Error
            else
              P.Error_Status);
         return;
      end if;

      while Pos < Input'Length
        and then P.State /= State_Complete
        and then P.State /= State_Error
      loop
         pragma Loop_Invariant (Pos <= Input'Length);
         pragma Loop_Invariant (Body_Len <= Body_Buf'Length);

         case P.State is
            when State_Status_Line | State_Headers | State_Chunk_Size |
                 State_Trailers =>
               B   := Input (Input'First + Pos);
               Pos := Pos + 1;

               if B = 0 then
                  Fail_Parser (P, Status_Invalid_Response);
               elsif B = LF then
                  if P.Line_Len = 0 or else P.Line_Buf (P.Line_Len) /= CR then
                     --  Reject bare LF (CRLF required by RFC 9112).
                     Fail_Parser (P, Status_Invalid_Response);
                  else
                     P.Line_Len := P.Line_Len - 1;
                     case P.State is
                        when State_Status_Line =>
                           Parse_Status_Line (P);
                        when State_Headers =>
                           Parse_Header_Line (P);
                        when State_Chunk_Size =>
                           Parse_Chunk_Size_Line (P);
                        when State_Trailers =>
                           Parse_Trailer_Line (P);
                        when others =>
                           null;
                     end case;
                     P.Line_Len := 0;
                  end if;
               else
                  if P.Line_Len = Max_Line_Bytes then
                     Fail_Parser (P, Status_Header_Too_Large);
                  else
                     P.Line_Len := P.Line_Len + 1;
                     P.Line_Buf (P.Line_Len) := B;
                  end if;
               end if;

            when State_Body_Fixed | State_Chunk_Data =>
               declare
                  Avail : constant Natural := Input'Length - Pos;
                  Take  : Natural;
               begin
                  if P.Remaining_Bytes = 0 then
                     if P.State = State_Body_Fixed then
                        P.State := State_Complete;
                     else
                        P.Chunk_CRLF_Seen_CR := False;
                        P.State              := State_Chunk_CRLF;
                     end if;
                  else
                     if UInt32 (Avail) <= P.Remaining_Bytes then
                        Take := Avail;
                     else
                        Take := Natural (P.Remaining_Bytes);
                     end if;

                     if Take > Body_Buf'Length - Body_Len then
                        Fail_Parser (P, Status_Body_Too_Large);
                     else
                        for I in 0 .. Take - 1 loop
                           pragma Loop_Invariant (Body_Len <= Body_Buf'Length);
                           Body_Buf (Body_Buf'First + Body_Len + I) :=
                             Input (Input'First + Pos + I);
                        end loop;
                        Body_Len          := Body_Len + Take;
                        Pos               := Pos + Take;
                        P.Remaining_Bytes := P.Remaining_Bytes - UInt32 (Take);

                        if P.Remaining_Bytes = 0 then
                           if P.State = State_Body_Fixed then
                              P.State := State_Complete;
                           else
                              P.Chunk_CRLF_Seen_CR := False;
                              P.State              := State_Chunk_CRLF;
                           end if;
                        end if;
                     end if;
                  end if;
               end;

            when State_Chunk_CRLF =>
               B   := Input (Input'First + Pos);
               Pos := Pos + 1;

               if not P.Chunk_CRLF_Seen_CR then
                  if B = CR then
                     P.Chunk_CRLF_Seen_CR := True;
                  else
                     Fail_Parser (P, Status_Invalid_Response);
                  end if;
               else
                  if B = LF then
                     P.Chunk_CRLF_Seen_CR := False;
                     P.State              := State_Chunk_Size;
                  else
                     Fail_Parser (P, Status_Invalid_Response);
                  end if;
               end if;

            when State_Body_EOF =>
               declare
                  Avail : constant Natural := Input'Length - Pos;
               begin
                  if Avail > Body_Buf'Length - Body_Len then
                     Fail_Parser (P, Status_Body_Too_Large);
                  else
                     for I in 0 .. Avail - 1 loop
                        pragma Loop_Invariant (Body_Len <= Body_Buf'Length);
                        Body_Buf (Body_Buf'First + Body_Len + I) :=
                          Input (Input'First + Pos + I);
                     end loop;
                     Body_Len := Body_Len + Avail;
                     Pos      := Pos + Avail;
                  end if;
               end;

            when State_Complete | State_Error =>
               null;
         end case;
      end loop;

      Consumed := Pos;
      if P.State = State_Complete then
         Status := Status_OK;
      elsif P.State = State_Error then
         Status :=
           (if P.Error_Status = Status_OK then
              Status_Protocol_Error
            else
              P.Error_Status);
      else
         Status := Status_Need_More_Data;
      end if;
   end Feed;

   procedure Feed_EOF
     (P      : in out HTTP1_Parser;
      Status : out Client_Status)
   is
   begin
      if P.State = State_Complete then
         Status := Status_OK;
      elsif P.State = State_Body_EOF then
         P.State := State_Complete;
         Status  := Status_OK;
      elsif P.State = State_Error then
         Status :=
           (if P.Error_Status = Status_OK then
              Status_Protocol_Error
            else
              P.Error_Status);
      else
         Fail_Parser (P, Status_Invalid_Response);
         Status := Status_Invalid_Response;
      end if;
   end Feed_EOF;

end HTTP_Client.HTTP1;
