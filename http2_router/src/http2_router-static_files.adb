--  Implementation of HTTP2_Router.Static_Files path validation, MIME type
--  resolution, and chunked-streaming descriptor generation.

package body HTTP2_Router.Static_Files
  with SPARK_Mode => On
is
   use HTTP2.Types;

   function Is_Hex_Digit (B : Octet) return Boolean is
     (B in Character'Pos ('0') .. Character'Pos ('9')
      or else B in Character'Pos ('a') .. Character'Pos ('f')
      or else B in Character'Pos ('A') .. Character'Pos ('F'));

   function Hex_Val (B : Octet) return Octet
     with Pre  => Is_Hex_Digit (B),
          Post => Hex_Val'Result <= 15;

   function Hex_Val (B : Octet) return Octet is
   begin
      if B in Character'Pos ('0') .. Character'Pos ('9') then
         return B - Character'Pos ('0');
      elsif B in Character'Pos ('a') .. Character'Pos ('f') then
         return 10 + (B - Character'Pos ('a'));
      else
         return 10 + (B - Character'Pos ('A'));
      end if;
   end Hex_Val;

   function Make_Extension (S : String) return Bounded_Extension is
      Res : Bounded_Extension := Empty_Extension;
   begin
      for I in 1 .. S'Length loop
         Res.Data (I) := Is_ASCII_Lower
           (Octet (Character'Pos (S (S'First + (I - 1)))));
      end loop;
      Res.Length := S'Length;
      return Res;
   end Make_Extension;

   procedure Add_Allowed_Extension
     (Config : in out Static_Mount_Config;
      Ext    : String;
      OK     : out Boolean)
   is
   begin
      if Config.Allowed_Ext_Count = Max_Allowed_Extensions then
         OK := False;
         return;
      end if;
      Config.Allowed_Ext_Count := Config.Allowed_Ext_Count + 1;
      Config.Allowed_Extensions (Config.Allowed_Ext_Count) :=
        Make_Extension (Ext);
      OK := True;
   end Add_Allowed_Extension;

   function Default_Web_Assets_Config return Static_Mount_Config is
      Cfg : Static_Mount_Config;
   begin
      Cfg.URL_Prefix         := Make_Path ("/static");
      Cfg.Root_Name          := Make_Path ("public");
      Cfg.Default_Index      := Make_Path ("index.html");
      Cfg.Require_Allowlist  := True;
      Cfg.Max_File_Size      := 64 * 1024 * 1024;
      Cfg.Chunk_Size         := Default_Stream_Chunk_Size;
      Cfg.Default_Cache_Ctrl := Make_Header_Text ("public, max-age=3600");

      Cfg.Allowed_Extensions (1)  := Make_Extension (".html");
      Cfg.Allowed_Extensions (2)  := Make_Extension (".css");
      Cfg.Allowed_Extensions (3)  := Make_Extension (".js");
      Cfg.Allowed_Extensions (4)  := Make_Extension (".json");
      Cfg.Allowed_Extensions (5)  := Make_Extension (".svg");
      Cfg.Allowed_Extensions (6)  := Make_Extension (".png");
      Cfg.Allowed_Extensions (7)  := Make_Extension (".jpg");
      Cfg.Allowed_Extensions (8)  := Make_Extension (".ico");
      Cfg.Allowed_Extensions (9)  := Make_Extension (".txt");
      Cfg.Allowed_Extensions (10) := Make_Extension (".wasm");
      Cfg.Allowed_Ext_Count       := 10;
      return Cfg;
   end Default_Web_Assets_Config;

   function Extension_Matches
     (Rel : Bounded_Path;
      Ext : Bounded_Extension) return Boolean
   is
      Last_Slash : Path_Length_Type := 0;
      Last_Dot   : Path_Length_Type := 0;
      Ext_Start  : Positive;
   begin
      if Ext.Length = 0 or else Rel.Length < Ext.Length then
         return False;
      end if;

      for I in 1 .. Rel.Length loop
         if Rel.Data (I) = Character'Pos ('/') then
            Last_Slash := I;
         elsif Rel.Data (I) = Character'Pos ('.') then
            Last_Dot := I;
         end if;
      end loop;

      --  Require '.' inside the final path segment (not in a parent dir)
      --  and require at least one character before it if it's a filename.
      if Last_Dot = 0 or else Last_Dot <= Last_Slash then
         return False;
      end if;

      Ext_Start := Last_Dot;
      if Ext.Data (1) /= Character'Pos ('.') then
         if Last_Dot = Rel.Length then
            return False;
         end if;
         Ext_Start := Last_Dot + 1;
      end if;

      if (Rel.Length - Ext_Start) + 1 /= Ext.Length then
         return False;
      end if;

      for I in 0 .. Ext.Length - 1 loop
         if Is_ASCII_Lower (Rel.Data (Ext_Start + I)) /=
           Is_ASCII_Lower (Ext.Data (1 + I))
         then
            return False;
         end if;
      end loop;
      return True;
   end Extension_Matches;

   procedure Check_Prefix
     (Prefix  : Bounded_Path;
      Req     : Bounded_Path;
      Matched : out Boolean;
      Start   : out Path_Length_Type)
     with Post =>
       (if Matched then Start <= Req.Length);

   procedure Check_Prefix
     (Prefix  : Bounded_Path;
      Req     : Bounded_Path;
      Matched : out Boolean;
      Start   : out Path_Length_Type)
   is
   begin
      Matched := False;
      Start   := 0;

      if Prefix.Length = 0 or else Req.Length < Prefix.Length then
         return;
      end if;

      for I in 1 .. Prefix.Length loop
         if Req.Data (I) /= Prefix.Data (I) then
            return;
         end if;
      end loop;

      if Req.Length = Prefix.Length then
         Matched := True;
         Start   := Prefix.Length;
      elsif Prefix.Data (Prefix.Length) = Character'Pos ('/') then
         Matched := True;
         Start   := Prefix.Length;
      elsif Req.Data (Prefix.Length + 1) = Character'Pos ('/') then
         Matched := True;
         Start   := Prefix.Length + 1;
      end if;
   end Check_Prefix;

   procedure Decode_And_Validate_Relative
     (Src    : Bounded_Path;
      Offset : Path_Length_Type;
      Dst    : out Bounded_Path;
      Status : out Path_Validation_Status)
     with Pre  => Offset <= Src.Length,
          Post => (if Status = Path_Valid then
                     Is_Safe_Relative_Path (Dst)
                   else
                     Dst.Length = 0);

   procedure Decode_And_Validate_Relative
     (Src    : Bounded_Path;
      Offset : Path_Length_Type;
      Dst    : out Bounded_Path;
      Status : out Path_Validation_Status)
   is
      Pos      : Natural := Offset + 1;
      Out_Buf  : Bounded_Path := Empty_Path;
      Seg_Len  : Natural := 0;
      Seg_Dots : Natural := 0;
   begin
      Dst := Empty_Path;

      if Offset = Src.Length then
         Status := Path_Empty;
         return;
      end if;

      if Src.Data (Pos) = Character'Pos ('/') then
         Status := Path_Traversal_Rejected;
         return;
      end if;

      while Pos <= Src.Length loop
         pragma Loop_Invariant (Pos in Offset + 1 .. Src.Length);
         pragma Loop_Invariant (Out_Buf.Length <= Max_Path_Length);
         pragma Loop_Invariant (All_Bytes_Safe (Out_Buf));
         pragma Loop_Invariant (not Has_Double_Slash (Out_Buf));
         pragma Loop_Invariant (Seg_Len <= Out_Buf.Length);
         pragma Loop_Invariant (Seg_Dots <= Seg_Len);
         pragma Loop_Invariant
           (if Out_Buf.Length > 0 then
              Out_Buf.Data (1) /= Character'Pos ('/'));
         pragma Loop_Invariant
           (if Seg_Len = 0 then
              (Out_Buf.Length = 0
               or else Out_Buf.Data (Out_Buf.Length) = Character'Pos ('/'))
            else
              (for all K in Out_Buf.Length - Seg_Len + 1 .. Out_Buf.Length =>
                 Out_Buf.Data (K) /= Character'Pos ('/'))
              and then
                (Out_Buf.Length = Seg_Len
                 or else Out_Buf.Data (Out_Buf.Length - Seg_Len) =
                           Character'Pos ('/')));
         pragma Loop_Invariant
           (for all I in 1 .. Out_Buf.Length - Seg_Len =>
              not (Is_Segment_Start (Out_Buf, I)
                   and then (Is_Dot_At (Out_Buf, I)
                             or else Is_Dot_Dot_At (Out_Buf, I))));
         pragma Loop_Invariant
           (if Seg_Len = 1 and then Seg_Dots = 0 then
              Out_Buf.Data (Out_Buf.Length) /= Character'Pos ('.'));
         pragma Loop_Invariant
           (if Seg_Len = 2 and then Seg_Dots < 2 then
              Out_Buf.Data (Out_Buf.Length - 1) /= Character'Pos ('.')
              or else Out_Buf.Data (Out_Buf.Length) /= Character'Pos ('.'));
         pragma Loop_Variant (Increases => Pos);

         declare
            B    : Octet := Src.Data (Pos);
            Step : Positive := 1;
         begin
            if B = 0 then
               Status := Path_Null_Byte_Rejected;
               return;
            end if;

            if B = Character'Pos ('%') then
               if Src.Length - Pos < 2 then
                  Status := Path_Invalid_Encoding;
                  return;
               end if;
               declare
                  H1 : constant Octet := Src.Data (Pos + 1);
                  H2 : constant Octet := Src.Data (Pos + 2);
               begin
                  if not Is_Hex_Digit (H1) or else not Is_Hex_Digit (H2) then
                     Status := Path_Invalid_Encoding;
                     return;
                  end if;
                  B := Hex_Val (H1) * 16 + Hex_Val (H2);
                  Step := 3;
               end;

               --  Strictly reject dangerous percent-encoded sequences even
               --  when they would otherwise decode to an ASCII byte.
               if B = 0 then
                  Status := Path_Null_Byte_Rejected;
                  return;
               elsif B = Character'Pos ('%') then
                  Status := Path_Invalid_Encoding;
                  return;
               elsif B = Character'Pos ('.')
                 or else B = Character'Pos ('/')
                 or else B = Character'Pos ('\')
               then
                  Status := Path_Traversal_Rejected;
                  return;
               end if;
            end if;

            if B = Character'Pos ('\') then
               Status := Path_Traversal_Rejected;
               return;
            end if;

            if not Is_Safe_Byte (B) then
               Status := Path_Invalid_Character;
               return;
            end if;

            if Out_Buf.Length = Max_Path_Length then
               Status := Path_Too_Long;
               return;
            end if;

            if B = Character'Pos ('/') then
               --  Reject empty segments ("//"), "." and "..".
               if Seg_Len = 0
                 or else (Seg_Len = 1 and then Seg_Dots = 1)
                 or else (Seg_Len = 2 and then Seg_Dots = 2)
               then
                  Status := Path_Traversal_Rejected;
                  return;
               end if;
               Out_Buf.Length := Out_Buf.Length + 1;
               Out_Buf.Data (Out_Buf.Length) := B;
               Seg_Len  := 0;
               Seg_Dots := 0;
            else
               Out_Buf.Length := Out_Buf.Length + 1;
               Out_Buf.Data (Out_Buf.Length) := B;
               Seg_Len := Seg_Len + 1;
               if B = Character'Pos ('.') then
                  Seg_Dots := Seg_Dots + 1;
               end if;
            end if;

            Pos := Pos + Step;
         end;
      end loop;

      --  Reject empty result, trailing slash, or trailing "." / ".." segment.
      if Out_Buf.Length = 0 then
         Status := Path_Empty;
         return;
      end if;

      if Out_Buf.Data (Out_Buf.Length) = Character'Pos ('/')
        or else (Seg_Len = 1 and then Seg_Dots = 1)
        or else (Seg_Len = 2 and then Seg_Dots = 2)
      then
         Status := Path_Traversal_Rejected;
         return;
      end if;

      Dst    := Out_Buf;
      Status := Path_Valid;
   end Decode_And_Validate_Relative;

   procedure Resolve_Static_Path
     (Config        : Static_Mount_Config;
      Request_Path  : Bounded_Path;
      Path_Too_Long : Boolean;
      Relative_Path : out Bounded_Path;
      Status        : out Path_Validation_Status)
   is
      Matched  : Boolean;
      Start    : Path_Length_Type;
      Candidate : Bounded_Path;
      Val_St   : Path_Validation_Status;
   begin
      Relative_Path := Empty_Path;

      if Path_Too_Long then
         Status := Static_Files.Path_Too_Long;
         return;
      end if;

      Check_Prefix (Config.URL_Prefix, Request_Path, Matched, Start);
      if not Matched then
         Status := Path_Outside_Prefix;
         return;
      end if;

      if Start = Request_Path.Length then
         if Config.Default_Index.Length = 0 then
            Status := Path_Empty;
            return;
         end if;
         Decode_And_Validate_Relative
           (Config.Default_Index, 0, Candidate, Val_St);
      else
         Decode_And_Validate_Relative
           (Request_Path, Start, Candidate, Val_St);
      end if;

      if Val_St /= Path_Valid then
         Status := Val_St;
         return;
      end if;

      if Config.Require_Allowlist
        and then not Extension_Allowed (Config, Candidate)
      then
         Status := Path_Extension_Forbidden;
         return;
      end if;

      Relative_Path := Candidate;
      Status        := Path_Valid;
   end Resolve_Static_Path;

   function MIME_Type_For_Path (Rel : Bounded_Path) return String is
   begin
      if Extension_Matches (Rel, Make_Extension (".html"))
        or else Extension_Matches (Rel, Make_Extension (".htm"))
      then
         return "text/html; charset=utf-8";
      elsif Extension_Matches (Rel, Make_Extension (".css")) then
         return "text/css; charset=utf-8";
      elsif Extension_Matches (Rel, Make_Extension (".js"))
        or else Extension_Matches (Rel, Make_Extension (".mjs"))
      then
         return "text/javascript; charset=utf-8";
      elsif Extension_Matches (Rel, Make_Extension (".json")) then
         return "application/json";
      elsif Extension_Matches (Rel, Make_Extension (".svg")) then
         return "image/svg+xml";
      elsif Extension_Matches (Rel, Make_Extension (".png")) then
         return "image/png";
      elsif Extension_Matches (Rel, Make_Extension (".jpg"))
        or else Extension_Matches (Rel, Make_Extension (".jpeg"))
      then
         return "image/jpeg";
      elsif Extension_Matches (Rel, Make_Extension (".gif")) then
         return "image/gif";
      elsif Extension_Matches (Rel, Make_Extension (".ico")) then
         return "image/x-icon";
      elsif Extension_Matches (Rel, Make_Extension (".txt")) then
         return "text/plain; charset=utf-8";
      elsif Extension_Matches (Rel, Make_Extension (".wasm")) then
         return "application/wasm";
      elsif Extension_Matches (Rel, Make_Extension (".pdf")) then
         return "application/pdf";
      else
         return "application/octet-stream";
      end if;
   end MIME_Type_For_Path;

   procedure Build_Stream_Descriptor
     (Config        : Static_Mount_Config;
      Method        : HTTP_Method;
      Relative_Path : Bounded_Path;
      Meta          : Static_File_Metadata;
      Descriptor    : out Stream_Descriptor;
      Headers       : out HTTP2.HPACK.Field_List;
      HTTP_Status   : out HTTP_Status_Code;
      Status        : out Descriptor_Status)
   is
      MIME_Str : constant String := MIME_Type_For_Path (Relative_Path);
      CT_Text  : constant Bounded_Header_Text := Make_Header_Text (MIME_Str);
      Use_CC   : constant Boolean :=
        Meta.Has_Cache_Control or else Config.Default_Cache_Ctrl.Length > 0;
      CC_Text  : constant Bounded_Header_Text :=
        (if Meta.Has_Cache_Control
         then Meta.Cache_Control
         else Config.Default_Cache_Ctrl);
   begin
      Descriptor :=
        (Valid          => False,
         Head_Only      => False,
         Root_Name      => Empty_Path,
         Relative_Path  => Empty_Path,
         Content_Type   => Empty_Header_Text,
         Content_Length => 0,
         Chunk_Size     => Config.Chunk_Size,
         Bytes_Sent     => 0,
         Has_ETag       => False,
         ETag           => Empty_Header_Text,
         Has_Cache_Ctrl => False,
         Cache_Control  => Empty_Header_Text);

      if Method /= Method_GET and then Method /= Method_HEAD then
         HTTP_Status := Status_405_Method_Not_Allowed;
         Status      := Desc_Method_Not_Allowed;
         Build_Method_Not_Allowed_Headers
           (GET_And_HEAD, Content_Type_JSON, 0, Headers);
         return;
      end if;

      if not Meta.Exists then
         HTTP_Status := Status_404_Not_Found;
         Status      := Desc_Not_Found;
         Build_Basic_Response_Headers
           (Status_404_Not_Found, Content_Type_JSON, 0, Headers);
         return;
      end if;

      if Meta.File_Size > Config.Max_File_Size then
         HTTP_Status := Status_413_Payload_Too_Large;
         Status      := Desc_File_Too_Large;
         Build_Basic_Response_Headers
           (Status_413_Payload_Too_Large, Content_Type_JSON, 0, Headers);
         return;
      end if;

      Build_Basic_Response_Headers
        (Status_200_OK, MIME_Str, Meta.File_Size, Headers);

      if Meta.Has_ETag then
         Append_Header_Octets
           (Headers, "etag", Meta.ETag.Data (1 .. Meta.ETag.Length));
      end if;

      if Use_CC then
         Append_Header_Octets
           (Headers, "cache-control", CC_Text.Data (1 .. CC_Text.Length));
      end if;

      Descriptor :=
        (Valid          => True,
         Head_Only      => (Method = Method_HEAD),
         Root_Name      => Config.Root_Name,
         Relative_Path  => Relative_Path,
         Content_Type   => CT_Text,
         Content_Length => Meta.File_Size,
         Chunk_Size     => Config.Chunk_Size,
         Bytes_Sent     => 0,
         Has_ETag       => Meta.Has_ETag,
         ETag           => Meta.ETag,
         Has_Cache_Ctrl => Use_CC,
         Cache_Control  => CC_Text);

      HTTP_Status := Status_200_OK;
      Status      := Desc_OK;
   end Build_Stream_Descriptor;

   procedure Next_Chunk_Plan
     (D                : Stream_Descriptor;
      Window_Available : Natural;
      Plan             : out Chunk_Plan)
   is
      Remaining : Interfaces.Unsigned_64;
      Max_Step  : Interfaces.Unsigned_64;
      Take      : Interfaces.Unsigned_64;
   begin
      if not D.Valid
        or else D.Head_Only
        or else D.Bytes_Sent = D.Content_Length
        or else Window_Available = 0
      then
         Plan :=
           (Done     => True,
            Offset   => D.Bytes_Sent,
            Length   => 0,
            Is_Final => (not D.Valid
                         or else D.Head_Only
                         or else D.Bytes_Sent = D.Content_Length));
         return;
      end if;

      Remaining := D.Content_Length - D.Bytes_Sent;
      Max_Step  := Interfaces.Unsigned_64
        (Natural'Min (D.Chunk_Size, Window_Available));
      Take := (if Remaining < Max_Step then Remaining else Max_Step);

      Plan :=
        (Done     => False,
         Offset   => D.Bytes_Sent,
         Length   => Natural (Take),
         Is_Final => (Take = Remaining));
   end Next_Chunk_Plan;

   procedure Advance_Stream
     (D          : in out Stream_Descriptor;
      Sent_Bytes : Natural)
   is
   begin
      D.Bytes_Sent := D.Bytes_Sent + Interfaces.Unsigned_64 (Sent_Bytes);
   end Advance_Stream;

end HTTP2_Router.Static_Files;
