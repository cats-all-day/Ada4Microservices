--  Strict RFC 6265 / 6265bis HTTP Cookie parsing and Set-Cookie formatting
--  with flat error status, duplicate rejection (including cross-header in
--  HTTP/2 Field_List), prefix/SameSite invariants, and header-injection guard.

with Interfaces;
with Crypto.Types;
with HTTP2.HPACK;
with App_Session_Management.Types; use App_Session_Management.Types;

package App_Session_Management.Cookies
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   type SameSite_Mode is (SameSite_Strict, SameSite_Lax, SameSite_None);

   type Cookie_Config is record
      Name       : Bounded_Cookie_Name   := (Data => [others => 0],
                                             Length => 0);
      Path       : Bounded_Cookie_Path   := (Data => [others => 0],
                                             Length => 0);
      Has_Domain : Boolean               := False;
      Domain     : Bounded_Cookie_Domain := (Data => [others => 0],
                                             Length => 0);
      Secure     : Boolean               := True;
      Http_Only  : Boolean               := True;
      Same_Site  : SameSite_Mode         := SameSite_Lax;
   end record;

   --  Secure defaults: "session", Path=/, Secure, HttpOnly, SameSite=Lax.
   Default_Cookie_Config : constant Cookie_Config :=
     (Name       =>
        (Data =>
           [1 => Character'Pos ('s'), 2 => Character'Pos ('e'),
            3 => Character'Pos ('s'), 4 => Character'Pos ('s'),
            5 => Character'Pos ('i'), 6 => Character'Pos ('o'),
            7 => Character'Pos ('n'), others => 0],
         Length => 7),
      Path       =>
        (Data => [1 => Character'Pos ('/'), others => 0], Length => 1),
      Has_Domain => False,
      Domain     => (Data => [others => 0], Length => 0),
      Secure     => True,
      Http_Only  => True,
      Same_Site  => SameSite_Lax);

   --  Strict host-locked defaults: "__Host-session", Path=/, Secure,
   --  HttpOnly, SameSite=Strict, no Domain.
   Strict_Host_Cookie_Config : constant Cookie_Config :=
     (Name       =>
        (Data =>
           [1  => Character'Pos ('_'), 2  => Character'Pos ('_'),
            3  => Character'Pos ('H'), 4  => Character'Pos ('o'),
            5  => Character'Pos ('s'), 6  => Character'Pos ('t'),
            7  => Character'Pos ('-'), 8  => Character'Pos ('s'),
            9  => Character'Pos ('e'), 10 => Character'Pos ('s'),
            11 => Character'Pos ('s'), 12 => Character'Pos ('i'),
            13 => Character'Pos ('o'), 14 => Character'Pos ('n'),
            others => 0],
         Length => 14),
      Path       =>
        (Data => [1 => Character'Pos ('/'), others => 0], Length => 1),
      Has_Domain => False,
      Domain     => (Data => [others => 0], Length => 0),
      Secure     => True,
      Http_Only  => True,
      Same_Site  => SameSite_Strict);

   --  RFC 9110 Section 5.6.2 token character (tchar).
   function Is_Token_Char (B : Crypto.Types.Octet) return Boolean is
     ((B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9'))
      or else B = Character'Pos ('!') or else B = Character'Pos ('#')
      or else B = Character'Pos ('$') or else B = Character'Pos ('%')
      or else B = Character'Pos ('&') or else B = Character'Pos (''')
      or else B = Character'Pos ('*') or else B = Character'Pos ('+')
      or else B = Character'Pos ('-') or else B = Character'Pos ('.')
      or else B = Character'Pos ('^') or else B = Character'Pos ('_')
      or else B = Character'Pos ('`') or else B = Character'Pos ('|')
      or else B = Character'Pos ('~'));

   --  RFC 6265 Section 4.1.1 cookie-octet.
   function Is_Cookie_Octet (B : Crypto.Types.Octet) return Boolean is
     (B = 16#21#
      or else (B >= 16#23# and then B <= 16#2B#)
      or else (B >= 16#2D# and then B <= 16#3A#)
      or else (B >= 16#3C# and then B <= 16#5B#)
      or else (B >= 16#5D# and then B <= 16#7E#));

   --  Path attribute char: printable ASCII excluding CTL, ';', and space.
   function Is_Path_Char (B : Crypto.Types.Octet) return Boolean is
     (B >= 16#21# and then B <= 16#7E# and then B /= Character'Pos (';'));

   --  Domain attribute char: ASCII hostname characters (letters, digits,
   --  '-', '.').
   function Is_Domain_Char (B : Crypto.Types.Octet) return Boolean is
     ((B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9'))
      or else B = Character'Pos ('-')
      or else B = Character'Pos ('.'));

   function Is_Valid_Cookie_Name (Name : Bounded_Cookie_Name) return Boolean
   is (Name.Length >= 1
       and then
         (for all I in 1 .. Name.Length => Is_Token_Char (Name.Data (I))));

   function Is_Valid_Cookie_Path (Path : Bounded_Cookie_Path) return Boolean
   is (Path.Length >= 1
       and then Path.Data (1) = Character'Pos ('/')
       and then
         (for all I in 1 .. Path.Length => Is_Path_Char (Path.Data (I))));

   function Is_Valid_Cookie_Domain
     (Domain : Bounded_Cookie_Domain) return Boolean
   is (Domain.Length >= 1
       and then Domain.Data (1) /= Character'Pos ('-')
       and then Domain.Data (1) /= Character'Pos ('.')
       and then Domain.Data (Domain.Length) /= Character'Pos ('-')
       and then Domain.Data (Domain.Length) /= Character'Pos ('.')
       and then
         (for all I in 1 .. Domain.Length =>
            Is_Domain_Char (Domain.Data (I))));

   function Has_Host_Prefix (Name : Bounded_Cookie_Name) return Boolean is
     (Name.Length >= 7
      and then Name.Data (1) = Character'Pos ('_')
      and then Name.Data (2) = Character'Pos ('_')
      and then Name.Data (3) = Character'Pos ('H')
      and then Name.Data (4) = Character'Pos ('o')
      and then Name.Data (5) = Character'Pos ('s')
      and then Name.Data (6) = Character'Pos ('t')
      and then Name.Data (7) = Character'Pos ('-'));

   function Has_Secure_Prefix (Name : Bounded_Cookie_Name) return Boolean is
     (Name.Length >= 9
      and then Name.Data (1) = Character'Pos ('_')
      and then Name.Data (2) = Character'Pos ('_')
      and then Name.Data (3) = Character'Pos ('S')
      and then Name.Data (4) = Character'Pos ('e')
      and then Name.Data (5) = Character'Pos ('c')
      and then Name.Data (6) = Character'Pos ('u')
      and then Name.Data (7) = Character'Pos ('r')
      and then Name.Data (8) = Character'Pos ('e')
      and then Name.Data (9) = Character'Pos ('-'));

   --  Enforces RFC 6265bis cookie prefix and SameSite=None invariants.
   function Is_Valid_Cookie_Config (Cfg : Cookie_Config) return Boolean is
     (Is_Valid_Cookie_Name (Cfg.Name)
      and then Is_Valid_Cookie_Path (Cfg.Path)
      and then
        (if Cfg.Has_Domain then
           Is_Valid_Cookie_Domain (Cfg.Domain)
         else
           Cfg.Domain.Length = 0)
      and then
        (if Cfg.Same_Site = SameSite_None then Cfg.Secure)
      and then
        (if Has_Secure_Prefix (Cfg.Name) then Cfg.Secure)
      and then
        (if Has_Host_Prefix (Cfg.Name) then
           Cfg.Secure
           and then not Cfg.Has_Domain
           and then Cfg.Path.Length = 1
           and then Cfg.Path.Data (1) = Character'Pos ('/')));

   function Is_Header_Safe_Bytes (Header : Bounded_Set_Cookie) return Boolean
   is (for all I in 1 .. Header.Length =>
         Is_Printable_ASCII_No_CTL (Header.Data (I)));

   --  Strictly parses a single HTTP Cookie header value and extracts the
   --  target cookie. Scans the entire header (never early-returns on match)
   --  so trailing malformations and duplicates are always rejected.
   procedure Parse_Cookie_Header
     (Header_Value : Crypto.Types.Octet_Array;
      Target_Name  : Bounded_Cookie_Name;
      Token        : out Bounded_Token;
      Status       : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Token.Length in 1 .. Max_Token_Length
          and then
            (for all I in 1 .. Token.Length =>
               Is_Cookie_Octet (Token.Data (I)))
        else
          Token.Length = 0);

   --  Extracts Target_Name across all "cookie" fields in an HTTP/2 Field_List
   --  (RFC 9113 Section 8.2.3). Rejects cross-header duplicates as well as
   --  malformed or oversized cookie headers.
   procedure Extract_Session_Cookie_From_Headers
     (Fields      : HTTP2.HPACK.Field_List;
      Target_Name : Bounded_Cookie_Name;
      Token       : out Bounded_Token;
      Status      : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Token.Length in 1 .. Max_Token_Length
          and then
            (for all I in 1 .. Token.Length =>
               Is_Cookie_Octet (Token.Data (I)))
        else
          Token.Length = 0);

   --  Formats a Set-Cookie header value with Max-Age, Path, optional Domain,
   --  Secure, HttpOnly, and SameSite attributes.
   procedure Format_Set_Cookie
     (Config  : Cookie_Config;
      Token   : Bounded_Token;
      Max_Age : Duration_Seconds;
      Header  : out Bounded_Set_Cookie;
      Status  : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Header.Length in 1 .. Max_Set_Cookie_Length
          and then Is_Header_Safe_Bytes (Header)
        else
          Header.Length = 0);

   --  Formats an expired Set-Cookie value for logout/revocation:
   --  "<name>=; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; ..."
   procedure Format_Expired_Set_Cookie
     (Config : Cookie_Config;
      Header : out Bounded_Set_Cookie;
      Status : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Header.Length in 1 .. Max_Set_Cookie_Length
          and then Is_Header_Safe_Bytes (Header)
        else
          Header.Length = 0);

   --  Appends a formatted Set-Cookie header to an HTTP/2 Field_List.
   procedure Append_Set_Cookie_Header
     (Fields : in out HTTP2.HPACK.Field_List;
      Header : Bounded_Set_Cookie)
     with Always_Terminates,
          Pre  => HTTP2.HPACK.Can_Append (Fields, 10, Header.Length)
                  and then Header.Length in 1 .. Max_Set_Cookie_Length
                  and then Is_Header_Safe_Bytes (Header),
          Post => Fields.Count = Fields'Old.Count + 1
                  and then Fields.Arena_Len =
                             Fields'Old.Arena_Len + 10 + Header.Length;

end App_Session_Management.Cookies;
