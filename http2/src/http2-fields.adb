package body HTTP2.Fields
  with SPARK_Mode => On
is
   function To_Lower_ASCII (C : Octet) return Octet is
     (if C in 16#41# .. 16#5A# then C + 32 else C);

   function Octets_Equal_String
     (Buf : Octet_Array;
      Str : String) return Boolean
   is
   begin
      if Buf'Length /= Str'Length then
         return False;
      end if;

      for I in 0 .. Buf'Length - 1 loop
         pragma Loop_Invariant
           (for all J in 0 .. I - 1 =>
              Buf (Buf'First + J) =
                Octet (Character'Pos (Str (Str'First + J))));
         if Buf (Buf'First + I) /=
           Octet (Character'Pos (Str (Str'First + I)))
         then
            return False;
         end if;
      end loop;

      return True;
   end Octets_Equal_String;

   function Octets_Equal_Ignore_ASCII_Case
     (A : Octet_Array;
      B : Octet_Array) return Boolean
   is
   begin
      if A'Length /= B'Length then
         return False;
      end if;

      for I in 0 .. A'Length - 1 loop
         if To_Lower_ASCII (A (A'First + I)) /=
           To_Lower_ASCII (B (B'First + I))
         then
            return False;
         end if;
      end loop;

      return True;
   end Octets_Equal_Ignore_ASCII_Case;

   function Is_Valid_Field_Name
     (Name                : Octet_Array;
      Allow_Leading_Colon : Boolean) return Boolean
   is
      C : Octet;
   begin
      if Name'Length = 0 then
         return False;
      end if;

      for I in 0 .. Name'Length - 1 loop
         C := Name (Name'First + I);
         if C <= 16#20# or else C in 16#41# .. 16#5A# or else C >= 16#7F# then
            return False;
         end if;
         if C = 16#3A# then
            if I /= 0 or else not Allow_Leading_Colon or else Name'Length = 1
            then
               return False;
            end if;
         end if;
      end loop;

      return True;
   end Is_Valid_Field_Name;

   function Is_Valid_Field_Value (Value : Octet_Array) return Boolean is
      C : Octet;
   begin
      if Value'Length = 0 then
         return True;
      end if;

      if Value (Value'First) in 16#20# | 16#09#
        or else Value (Value'Last) in 16#20# | 16#09#
      then
         return False;
      end if;

      for I in 0 .. Value'Length - 1 loop
         C := Value (Value'First + I);
         if C in 16#00# | 16#0A# | 16#0D# then
            return False;
         end if;
      end loop;

      return True;
   end Is_Valid_Field_Value;

   function Is_Forbidden_Connection_Header
     (Name  : Octet_Array;
      Value : Octet_Array) return Boolean
   is
   begin
      if Octets_Equal_String (Name, "connection")
        or else Octets_Equal_String (Name, "proxy-connection")
        or else Octets_Equal_String (Name, "keep-alive")
        or else Octets_Equal_String (Name, "transfer-encoding")
        or else Octets_Equal_String (Name, "upgrade")
      then
         return True;
      elsif Octets_Equal_String (Name, "te") then
         return not Octets_Equal_String (Value, "trailers");
      else
         return False;
      end if;
   end Is_Forbidden_Connection_Header;

   procedure Parse_Content_Length
     (Value  : Octet_Array;
      Length : out UInt32;
      Valid  : out Boolean)
   is
      use type Interfaces.Unsigned_64;
      Acc   : Interfaces.Unsigned_64 := 0;
      Digit : Interfaces.Unsigned_64;
      C     : Octet;
   begin
      Length := 0;
      if Value'Length = 0 then
         Valid := False;
         return;
      end if;

      for I in 0 .. Value'Length - 1 loop
         pragma Loop_Invariant (Acc <= Interfaces.Unsigned_64 (UInt32'Last));
         C := Value (Value'First + I);
         if C not in 16#30# .. 16#39# then
            Valid := False;
            return;
         end if;
         Digit := Interfaces.Unsigned_64 (C - 16#30#);
         if Acc > (Interfaces.Unsigned_64 (UInt32'Last) - Digit) / 10 then
            Valid := False;
            return;
         end if;
         Acc := Acc * 10 + Digit;
      end loop;

      Length := UInt32 (Acc);
      Valid  := True;
   end Parse_Content_Length;

   function Contains_At_Sign (Buf : Octet_Array) return Boolean;

   procedure Parse_Status_Code
     (Value : Octet_Array;
      Code  : out HTTP_Status_Code;
      Valid : out Boolean);

   function Contains_At_Sign (Buf : Octet_Array) return Boolean is
   begin
      for I in Buf'Range loop
         if Buf (I) = 16#40# then
            return True;
         end if;
      end loop;
      return False;
   end Contains_At_Sign;

   procedure Parse_Status_Code
     (Value : Octet_Array;
      Code  : out HTTP_Status_Code;
      Valid : out Boolean)
   is
      D0, D1, D2 : Natural;
      Total      : Natural;
   begin
      Code := 200;
      if Value'Length /= 3 then
         Valid := False;
         return;
      end if;

      if Value (Value'First) not in 16#31# .. 16#35#
        or else Value (Value'First + 1) not in 16#30# .. 16#39#
        or else Value (Value'First + 2) not in 16#30# .. 16#39#
      then
         Valid := False;
         return;
      end if;

      D0    := Natural (Value (Value'First) - 16#30#);
      D1    := Natural (Value (Value'First + 1) - 16#30#);
      D2    := Natural (Value (Value'First + 2) - 16#30#);
      Total := D0 * 100 + D1 * 10 + D2;

      if Total not in HTTP_Status_Code then
         Valid := False;
         return;
      end if;

      Code  := Total;
      Valid := True;
   end Parse_Status_Code;

   procedure Validate_Request_Headers
     (Fields          : Field_List;
      Is_Push_Promise : Boolean;
      Stream          : Non_Zero_Stream_ID;
      Info            : out Validated_Request_Info;
      Status          : out Protocol_Status)
   is
      Seen_Regular      : Boolean := False;
      Seen_Method       : Boolean := False;
      Seen_Scheme       : Boolean := False;
      Seen_Authority    : Boolean := False;
      Seen_Path         : Boolean := False;
      Seen_Host         : Boolean := False;
      Is_Connect        : Boolean := False;
      Is_Head           : Boolean := False;
      Is_Options        : Boolean := False;
      Is_Safe_Push_Meth : Boolean := False;
      Is_HTTP_Scheme    : Boolean := False;
      Has_CL            : Boolean := False;
      CL_Val            : UInt32  := 0;
      Auth_Idx          : Field_Index := 1;
      Host_Idx          : Field_Index := 1;
      Path_Idx          : Field_Index := 1;
      Cur_CL            : UInt32;
      CL_OK             : Boolean;
   begin
      Info :=
        (Is_Connect         => False,
         Is_Head            => False,
         Has_Content_Length => False,
         Content_Length     => 0);

      for I in 1 .. Fields.Count loop
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : Octet_Array renames F.Value (1 .. F.Value_Len);
         begin
            if not Is_Valid_Field_Name (Name, Allow_Leading_Colon => True)
              or else not Is_Valid_Field_Value (Val)
              or else Is_Forbidden_Connection_Header (Name, Val)
            then
               Status := Make_Stream_Error (Stream, Err_Protocol_Error);
               return;
            end if;

            if Name (1) = 16#3A# then
               if Seen_Regular then
                  Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                  return;
               end if;

               if Octets_Equal_String (Name, ":method") then
                  if Seen_Method or else Val'Length = 0 then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Seen_Method := True;
                  Is_Connect  := Octets_Equal_String (Val, "CONNECT");
                  Is_Head     := Octets_Equal_String (Val, "HEAD");
                  Is_Options  := Octets_Equal_String (Val, "OPTIONS");
                  Is_Safe_Push_Meth :=
                    Is_Head or else Octets_Equal_String (Val, "GET");

               elsif Octets_Equal_String (Name, ":scheme") then
                  if Seen_Scheme or else Val'Length = 0 then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Seen_Scheme    := True;
                  Is_HTTP_Scheme :=
                    Octets_Equal_String (Val, "http")
                    or else Octets_Equal_String (Val, "https");

               elsif Octets_Equal_String (Name, ":authority") then
                  if Seen_Authority then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Seen_Authority := True;
                  Auth_Idx       := I;

               elsif Octets_Equal_String (Name, ":path") then
                  if Seen_Path then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Seen_Path := True;
                  Path_Idx  := I;

               else
                  Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                  return;
               end if;
            else
               Seen_Regular := True;

               if Octets_Equal_String (Name, "content-length") then
                  Parse_Content_Length (Val, Cur_CL, CL_OK);
                  if not CL_OK
                    or else (Has_CL and then Cur_CL /= CL_Val)
                  then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Has_CL := True;
                  CL_Val := Cur_CL;
               elsif Octets_Equal_String (Name, "host") then
                  if Seen_Host
                    and then not Octets_Equal_Ignore_ASCII_Case
                                   (Fields.Items (Host_Idx).Value
                                      (1 .. Fields.Items (Host_Idx).Value_Len),
                                    Val)
                  then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Seen_Host := True;
                  Host_Idx  := I;
               end if;
            end if;
         end;
      end loop;

      if not Seen_Method then
         Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         return;
      end if;

      if Is_Push_Promise then
         if not Is_Safe_Push_Meth
           or else (Has_CL and then CL_Val /= 0)
         then
            Status := Make_Stream_Error (Stream, Err_Protocol_Error);
            return;
         end if;
      end if;

      if Is_Connect then
         if Seen_Scheme
           or else Seen_Path
           or else not Seen_Authority
           or else Fields.Items (Auth_Idx).Value_Len = 0
         then
            Status := Make_Stream_Error (Stream, Err_Protocol_Error);
            return;
         end if;
      else
         if not Seen_Scheme
           or else not Seen_Path
           or else Fields.Items (Path_Idx).Value_Len = 0
         then
            Status := Make_Stream_Error (Stream, Err_Protocol_Error);
            return;
         end if;

         if Is_HTTP_Scheme then
            declare
               Path_Val : constant Octet_Array :=
                 Fields.Items (Path_Idx).Value
                   (1 .. Fields.Items (Path_Idx).Value_Len);
            begin
               if Path_Val (1) /= 16#2F#
                 and then not (Is_Options
                               and then Octets_Equal_String (Path_Val, "*"))
               then
                  Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                  return;
               end if;
            end;

            if Seen_Authority
              and then Contains_At_Sign
                         (Fields.Items (Auth_Idx).Value
                            (1 .. Fields.Items (Auth_Idx).Value_Len))
            then
               Status := Make_Stream_Error (Stream, Err_Protocol_Error);
               return;
            end if;
         end if;
      end if;

      if Seen_Authority and then Seen_Host then
         if not Octets_Equal_Ignore_ASCII_Case
                  (Fields.Items (Auth_Idx).Value
                     (1 .. Fields.Items (Auth_Idx).Value_Len),
                   Fields.Items (Host_Idx).Value
                     (1 .. Fields.Items (Host_Idx).Value_Len))
         then
            Status := Make_Stream_Error (Stream, Err_Protocol_Error);
            return;
         end if;
      end if;

      Info :=
        (Is_Connect         => Is_Connect,
         Is_Head            => Is_Head,
         Has_Content_Length => Has_CL,
         Content_Length     => CL_Val);
      Status := Status_OK;
   end Validate_Request_Headers;

   procedure Validate_Response_Headers
     (Fields     : Field_List;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Info       : out Validated_Response_Info;
      Status     : out Protocol_Status)
   is
      Seen_Regular : Boolean := False;
      Seen_Status  : Boolean := False;
      Status_Code  : HTTP_Status_Code := 200;
      Code_OK      : Boolean;
      Has_CL       : Boolean := False;
      CL_Val       : UInt32  := 0;
      Cur_CL       : UInt32;
      CL_OK        : Boolean;
   begin
      Info :=
        (Status_Code        => 200,
         Is_Informational   => False,
         No_Content_Status  => False,
         Has_Content_Length => False,
         Content_Length     => 0);

      for I in 1 .. Fields.Count loop
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : Octet_Array renames F.Value (1 .. F.Value_Len);
         begin
            if not Is_Valid_Field_Name (Name, Allow_Leading_Colon => True)
              or else not Is_Valid_Field_Value (Val)
              or else Is_Forbidden_Connection_Header (Name, Val)
            then
               Status := Make_Stream_Error (Stream, Err_Protocol_Error);
               return;
            end if;

            if Name (1) = 16#3A# then
               if Seen_Regular
                 or else Seen_Status
                 or else not Octets_Equal_String (Name, ":status")
               then
                  Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                  return;
               end if;
               Parse_Status_Code (Val, Status_Code, Code_OK);
               if not Code_OK or else Status_Code = 101 then
                  Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                  return;
               end if;
               Seen_Status := True;
            else
               Seen_Regular := True;
               if Octets_Equal_String (Name, "content-length") then
                  Parse_Content_Length (Val, Cur_CL, CL_OK);
                  if not CL_OK
                    or else (Has_CL and then Cur_CL /= CL_Val)
                  then
                     Status := Make_Stream_Error (Stream, Err_Protocol_Error);
                     return;
                  end if;
                  Has_CL := True;
                  CL_Val := Cur_CL;
               end if;
            end if;
         end;
      end loop;

      if not Seen_Status then
         Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         return;
      end if;

      if Status_Code in 100 .. 199 and then End_Stream then
         Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         return;
      end if;

      Info :=
        (Status_Code        => Status_Code,
         Is_Informational   => (Status_Code in 100 .. 199),
         No_Content_Status  => (Status_Code in 204 | 304),
         Has_Content_Length => Has_CL,
         Content_Length     => CL_Val);
      Status := Status_OK;
   end Validate_Response_Headers;

   procedure Validate_Trailers
     (Fields     : Field_List;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Status     : out Protocol_Status)
   is
   begin
      if not End_Stream then
         Status := Make_Stream_Error (Stream, Err_Protocol_Error);
         return;
      end if;

      for I in 1 .. Fields.Count loop
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : Octet_Array renames F.Value (1 .. F.Value_Len);
         begin
            if not Is_Valid_Field_Name (Name, Allow_Leading_Colon => False)
              or else not Is_Valid_Field_Value (Val)
              or else Is_Forbidden_Connection_Header (Name, Val)
            then
               Status := Make_Stream_Error (Stream, Err_Protocol_Error);
               return;
            end if;
         end;
      end loop;

      Status := Status_OK;
   end Validate_Trailers;

   procedure Combine_Cookie_Headers
     (Fields  : Field_List;
      Output  : out Octet_Array;
      Out_Len : out Natural;
      OK      : out Boolean)
   is
      Pos        : Natural := 0;
      Have_First : Boolean := False;
   begin
      Output  := [others => 0];
      Out_Len := 0;

      for I in 1 .. Fields.Count loop
         pragma Loop_Invariant (Pos <= Output'Length);
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
         begin
            if Octets_Equal_String (Name, "cookie") then
               if Have_First then
                  if Output'Length - Pos < 2 then
                     OK := False;
                     return;
                  end if;
                  Output (Output'First + Pos)     := 16#3B#;
                  Output (Output'First + Pos + 1) := 16#20#;
                  Pos := Pos + 2;
               end if;

               if Output'Length - Pos < F.Value_Len then
                  OK := False;
                  return;
               end if;
               for J in 1 .. F.Value_Len loop
                  Output (Output'First + Pos + J - 1) := F.Value (J);
               end loop;
               Pos        := Pos + F.Value_Len;
               Have_First := True;
            end if;
         end;
      end loop;

      Out_Len := Pos;
      OK      := True;
   end Combine_Cookie_Headers;

end HTTP2.Fields;
