--  Pure SPARK Gold parsers for IPv4/IPv6 address literals, /etc/resolv.conf
--  nameserver directives, and /etc/hosts entries (zero I/O, zero allocation).

with DNS_Resolver.Types; use DNS_Resolver.Types;

package HTTP2_Webserver.DNS_Local
  with Pure, SPARK_Mode => On
is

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

end HTTP2_Webserver.DNS_Local;
