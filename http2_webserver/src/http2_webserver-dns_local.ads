--  Pure SPARK Gold parsers for IPv4/IPv6 address literals, /etc/resolv.conf
--  nameserver directives, and /etc/hosts entries (zero I/O, zero allocation).

with Interfaces; use Interfaces;
with DNS_Resolver.Types; use DNS_Resolver.Types;

package HTTP2_Webserver.DNS_Local
  with Pure, SPARK_Mode => On
is
   Max_Nameservers      : constant Positive := 4;
   Max_Search_Domains   : constant Positive := 6;
   Max_Candidate_Names  : constant Positive := Max_Search_Domains + 1;
   Max_Merged_Endpoints : constant Positive := 4;

   subtype Nameserver_Index is Positive range 1 .. Max_Nameservers;
   subtype Nameserver_Count is Natural range 0 .. Max_Nameservers;
   subtype DNS_Port_Number  is Positive range 1 .. 65_535;

   type Nameserver_Entry is record
      Is_IPv6 : Boolean         := False;
      IPv4    : IPv4_Address    := Zero_IPv4;
      IPv6    : IPv6_Address    := Zero_IPv6;
      Port    : DNS_Port_Number := 53;
   end record;

   Empty_Nameserver : constant Nameserver_Entry :=
     (Is_IPv6 => False,
      IPv4    => [others => 0],
      IPv6    => [others => 0],
      Port    => 53);

   type Nameserver_Array is array (Nameserver_Index) of Nameserver_Entry;

   type Nameserver_List is record
      Items : Nameserver_Array := [others => Empty_Nameserver];
      Count : Nameserver_Count := 0;
   end record;

   Empty_Nameserver_List : constant Nameserver_List :=
     (Items =>
        [others =>
           (Is_IPv6 => False,
            IPv4    => [others => 0],
            IPv6    => [others => 0],
            Port    => 53)],
      Count => 0);

   subtype Search_Domain_Index is Positive range 1 .. Max_Search_Domains;
   subtype Search_Domain_Count is Natural range 0 .. Max_Search_Domains;
   type Search_Domain_Array is
     array (Search_Domain_Index) of Hostname_Buffer;

   type Search_Domain_List is record
      Items : Search_Domain_Array := [others => Empty_Hostname];
      Count : Search_Domain_Count := 0;
   end record;

   Empty_Search_Domain_List : constant Search_Domain_List :=
     (Items => [others => (Length => 0, Data => [others => ' '])],
      Count => 0);

   subtype Candidate_Index is Positive range 1 .. Max_Candidate_Names;
   subtype Candidate_Count is Natural range 0 .. Max_Candidate_Names;
   type Candidate_Name_Array is array (Candidate_Index) of Hostname_Buffer;

   type Candidate_Name_List is record
      Items : Candidate_Name_Array := [others => Empty_Hostname];
      Count : Candidate_Count      := 0;
   end record;

   Empty_Candidate_List : constant Candidate_Name_List :=
     (Items => [others => (Length => 0, Data => [others => ' '])],
      Count => 0);

   subtype Merged_Index is Positive range 1 .. Max_Merged_Endpoints;
   subtype Merged_Count is Natural range 0 .. Max_Merged_Endpoints;
   type Merged_Endpoint_Array is array (Merged_Index) of Answer_Record;

   type Merged_Endpoint_List is record
      Items       : Merged_Endpoint_Array := [others => Empty_Answer];
      Count       : Merged_Count          := 0;
      Min_TTL     : Unsigned_32           := 0;
      Has_Min_TTL : Boolean               := False;
   end record;

   Empty_Merged_List : constant Merged_Endpoint_List :=
     (Items       =>
        [others =>
           (Kind => Addr_IPv4,
            TTL  => 0,
            IPv4 => [others => 0],
            IPv6 => [others => 0])],
      Count       => 0,
      Min_TTL     => 0,
      Has_Min_TTL => False);

   function Is_Space_Or_Tab (C : Character) return Boolean is
     (C = ' ' or else C = ASCII.HT);

   function To_Lower_ASCII (C : Character) return Character is
     (if C in 'A' .. 'Z'
      then Character'Val (Character'Pos (C) + 32)
      else C);

   function Equal_Case_Insensitive (A, B : String) return Boolean is
     (A'Length = B'Length
      and then (for all K in 0 .. A'Length - 1 =>
                  To_Lower_ASCII (A (A'First + K)) =
                    To_Lower_ASCII (B (B'First + K))));

   --  Parse dotted-quad IPv4 literal (e.g. "127.0.0.1").
   procedure Parse_IPv4_Literal
     (Text : String;
      Addr : out IPv4_Address;
      OK   : out Boolean)
     with Pre  => Text'Length <= 256,
          Post => (if not OK then Addr = Zero_IPv4);

   --  Parse IPv6 literal including "::" zero-compression (e.g. "::1").
   procedure Parse_IPv6_Literal
     (Text : String;
      Addr : out IPv6_Address;
      OK   : out Boolean)
     with Pre  => Text'Length <= 256,
          Post => (if not OK then Addr = Zero_IPv6);

   --  Extract an IPv4 address from a single /etc/resolv.conf line of the form
   --  "nameserver <ipv4>". Ignores leading whitespace and '#' / ';' comments.
   procedure Parse_Resolv_Conf_Line
     (Line  : String;
      Addr  : out IPv4_Address;
      Found : out Boolean)
     with Pre  => Line'Length <= 1_024,
          Post => (if not Found then Addr = Zero_IPv4);

   --  Extract an IPv4 or IPv6 nameserver from a /etc/resolv.conf line of the
   --  form "nameserver <ipv4|ipv6>".
   procedure Parse_Resolv_Conf_Nameserver
     (Line  : String;
      NS    : out Nameserver_Entry;
      Found : out Boolean)
     with Pre  => Line'Length <= 1_024,
          Post => (if not Found then NS = Empty_Nameserver);

   --  Deduplicated bounded append to a Nameserver_List.
   procedure Append_Nameserver
     (List : in out Nameserver_List;
      NS   : Nameserver_Entry)
     with Post => List.Count >= List.Count'Old
                  and then List.Count <= Max_Nameservers;

   function Search_Domains_Valid (Domains : Search_Domain_List) return Boolean
   is
     (for all I in 1 .. Domains.Count =>
        Domains.Items (I).Length > 0
        and then Is_Valid_Hostname
          (Domains.Items (I).Data (1 .. Domains.Items (I).Length)));

   --  Parse a /etc/resolv.conf "search <d1> ..." or "domain <d1>" directive.
   --  Per resolv.conf(5), a matching directive replaces prior search domains.
   procedure Parse_Resolv_Conf_Search_Line
     (Line    : String;
      Domains : in out Search_Domain_List;
      Matched : out Boolean)
     with Pre  => Line'Length <= 1_024
                  and then Search_Domains_Valid (Domains),
          Post => Search_Domains_Valid (Domains);

   function Candidates_Valid (Candidates : Candidate_Name_List) return Boolean
   is
     (for all I in 1 .. Candidates.Count =>
        Candidates.Items (I).Length > 0
        and then Is_Valid_Hostname
          (Candidates.Items (I).Data (1 .. Candidates.Items (I).Length)));

   --  Build ordered DNS lookup candidates for Host using /etc/resolv.conf
   --  search domains (ndots:1 semantics; FQDNs ending in '.' are unchanged).
   procedure Build_Search_Candidates
     (Host       : String;
      Domains    : Search_Domain_List;
      Candidates : out Candidate_Name_List)
     with Pre  => Host'Length <= Max_Hostname_Length,
          Post => Candidates_Valid (Candidates);

   --  RFC 8305-style Happy Eyeballs interleaving of AAAA (IPv6) and A (IPv4)
   --  answers: alternates IPv6 then IPv4, deduplicating identical endpoints.
   procedure Merge_Happy_Eyeballs
     (V6_Resp : Decoded_Response;
      Has_V6  : Boolean;
      V4_Resp : Decoded_Response;
      Has_V4  : Boolean;
      Merged  : out Merged_Endpoint_List)
     with Post => (if Merged.Count > 0
                   then Merged.Has_Min_TTL
                   else not Merged.Has_Min_TTL);

   --  Match a single /etc/hosts line ("<ip> <alias1> [alias2 ...]") against
   --  Target_Host (case-insensitive). Returns either an IPv4 or IPv6 address.
   procedure Match_Hosts_Line
     (Line        : String;
      Target_Host : String;
      Is_IPv6     : out Boolean;
      IPv4        : out IPv4_Address;
      IPv6        : out IPv6_Address;
      Found       : out Boolean)
     with Pre  => Line'Length <= 1_024
                  and then Target_Host'Length <= Max_Hostname_Length,
          Post => (if not Found then
                     not Is_IPv6
                     and then IPv4 = Zero_IPv4
                     and then IPv6 = Zero_IPv6);

   function Host_To_Net_16 (V : Positive) return Interfaces.Unsigned_16
     with Pre => V <= 65_535;

   function Pack_IPv4_Network_Order
     (B : IPv4_Address) return Interfaces.Unsigned_32;

   --  Format a network-byte-order IPv4 address (stored in little-endian
   --  host Unsigned_32) as a dotted-quad string.
   procedure Format_IPv4_Network_Order
     (Net_Addr : Interfaces.Unsigned_32;
      Output   : out String;
      Out_Len  : out Natural)
     with Post => Out_Len <= Output'Length
                  and then (if Output'Length >= 15 then Out_Len in 7 .. 15
                            else Out_Len = 0);

   --  Resolve Host against IPv4/IPv6 literals and a raw /etc/hosts buffer
   --  with bounded deduplication (zero I/O, zero exceptions).
   procedure Resolve_Host_From_Buffer
     (Host       : String;
      Hosts_Text : String;
      Merged     : out Merged_Endpoint_List)
     with Pre => Hosts_Text'Length <= 65_536;

   --  Resolve a bind host ("" / "0.0.0.0", IPv4 literal, or /etc/hosts IPv4
   --  entry) into a network-byte-order IPv4 Unsigned_32.
   procedure Select_IPv4_Bind_Address
     (Host       : String;
      Hosts_Text : String;
      Addr       : out Interfaces.Unsigned_32;
      OK         : out Boolean)
     with Pre => Hosts_Text'Length <= 65_536;

   --  Scan a raw /etc/resolv.conf buffer for the first IPv4 nameserver.
   procedure Parse_Resolv_Conf_Buffer_IPv4
     (Text  : String;
      Addr  : out IPv4_Address;
      Found : out Boolean)
     with Pre => Text'Length <= 65_536;

   --  Scan a raw /etc/resolv.conf buffer for all nameservers and search
   --  domains.
   procedure Parse_Resolv_Conf_Buffer
     (Text           : String;
      Nameservers    : out Nameserver_List;
      Search_Domains : out Search_Domain_List)
     with Pre  => Text'Length <= 65_536,
          Post => Search_Domains_Valid (Search_Domains);

end HTTP2_Webserver.DNS_Local;
