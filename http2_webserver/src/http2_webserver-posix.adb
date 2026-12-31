--  Linux POSIX syscall wrapper implementation (SPARK_Mode => Off).

with Ada.Text_IO;
with GNAT.OS_Lib;
with System;

package body HTTP2_Webserver.POSIX
  with SPARK_Mode => Off
is
   use Interfaces;
   use Interfaces.C;

   AF_UNIX      : constant int := 1;
   AF_INET      : constant int := 2;
   SOCK_STREAM  : constant int := 1;
   SOL_SOCKET   : constant int := 1;
   SO_REUSEADDR : constant int := 2;
   SO_ERROR     : constant int := 4;
   IPPROTO_TCP  : constant int := 6;
   TCP_NODELAY  : constant int := 1;
   MSG_NOSIGNAL : constant int := 16#4000#;
   SHUT_WR      : constant int := 1;
   FIONBIO      : constant unsigned_long := 16#5421#;

   EINTR       : constant int := 4;
   EAGAIN      : constant int := 11;
   EWOULDBLOCK : constant int := 11;
   EINPROGRESS : constant int := 115;

   SIG_BLOCK : constant int := 0;
   SIGINT    : constant int := 2;
   SIGPIPE   : constant int := 13;
   SIGTERM   : constant int := 15;

   type UChar_Array is array (Positive range <>) of unsigned_char
     with Convention => C;
   subtype Sig_Buffer is UChar_Array (1 .. 128);
   subtype Sockaddr_Len is unsigned;

   type Sockaddr_In is record
      Sin_Family : unsigned_short := 0;
      Sin_Port   : unsigned_short := 0;
      Sin_Addr   : unsigned       := 0;
      Sin_Zero   : UChar_Array (1 .. 8) := [others => 0];
   end record
     with Convention => C, Size => 128;

   type Sockaddr_Un is record
      Sun_Family : unsigned_short := 0;
      Sun_Path   : UChar_Array (1 .. 108) := [others => 0];
   end record
     with Convention => C, Size => 880;

   type Errno_Access is access all int
     with Convention => C;

   function C_Errno_Location return Errno_Access
     with Import => True, Convention => C, External_Name => "__errno_location";

   function C_Socket
     (Domain    : int;
      Sock_Type : int;
      Protocol  : int) return int
     with Import => True, Convention => C, External_Name => "socket";

   function C_Bind
     (FD      : int;
      Addr    : System.Address;
      Addrlen : Sockaddr_Len) return int
     with Import => True, Convention => C, External_Name => "bind";

   function C_Listen
     (FD      : int;
      Backlog : int) return int
     with Import => True, Convention => C, External_Name => "listen";

   function C_Accept
     (FD      : int;
      Addr    : System.Address;
      Addrlen : System.Address) return int
     with Import => True, Convention => C, External_Name => "accept";

   function C_Connect
     (FD      : int;
      Addr    : System.Address;
      Addrlen : Sockaddr_Len) return int
     with Import => True, Convention => C, External_Name => "connect";

   function C_Setsockopt
     (FD      : int;
      Level   : int;
      Optname : int;
      Optval  : System.Address;
      Optlen  : Sockaddr_Len) return int
     with Import => True, Convention => C, External_Name => "setsockopt";

   function C_Getsockopt
     (FD      : int;
      Level   : int;
      Optname : int;
      Optval  : System.Address;
      Optlen  : System.Address) return int
     with Import => True, Convention => C, External_Name => "getsockopt";

   function C_Ioctl
     (FD  : int;
      Req : unsigned_long;
      Arg : System.Address) return int
     with Import => True, Convention => C, External_Name => "ioctl";

   function C_Recv
     (FD    : int;
      Buf   : System.Address;
      Len   : size_t;
      Flags : int) return ptrdiff_t
     with Import => True, Convention => C, External_Name => "recv";

   function C_Send
     (FD    : int;
      Buf   : System.Address;
      Len   : size_t;
      Flags : int) return ptrdiff_t
     with Import => True, Convention => C, External_Name => "send";

   function C_Read
     (FD  : int;
      Buf : System.Address;
      Len : size_t) return ptrdiff_t
     with Import => True, Convention => C, External_Name => "read";

   function C_Write
     (FD  : int;
      Buf : System.Address;
      Len : size_t) return ptrdiff_t
     with Import => True, Convention => C, External_Name => "write";

   CLOCK_REALTIME : constant int := 0;

   type C_Timespec is record
      Tv_Sec  : long := 0;
      Tv_Nsec : long := 0;
   end record
     with Convention => C;

   function C_Clock_Gettime
     (Clk_ID : int;
      TP     : System.Address) return int
     with Import => True, Convention => C, External_Name => "clock_gettime";

   function C_Shutdown
     (FD  : int;
      How : int) return int
     with Import => True, Convention => C, External_Name => "shutdown";

   function C_Close (FD : int) return int
     with Import => True, Convention => C, External_Name => "close";

   function C_Poll
     (FDs     : System.Address;
      NFDs    : unsigned_long;
      Timeout : int) return int
     with Import => True, Convention => C, External_Name => "poll";

   function C_Sigemptyset (Set : System.Address) return int
     with Import => True, Convention => C, External_Name => "sigemptyset";

   function C_Sigaddset
     (Set : System.Address;
      Sig : int) return int
     with Import => True, Convention => C, External_Name => "sigaddset";

   function C_Sigprocmask
     (How     : int;
      Set     : System.Address;
      Old_Set : System.Address) return int
     with Import => True, Convention => C, External_Name => "sigprocmask";

   function C_Signalfd
     (FD    : int;
      Mask  : System.Address;
      Flags : int) return int
     with Import => True, Convention => C, External_Name => "signalfd";

   function Last_Errno return int;
   function Host_To_Net_16 (V : Positive) return unsigned_short;
   procedure Set_Non_Blocking (FD : FD_Type; OK : out Boolean);
   procedure Resolve_IPv4
     (Host : String;
      Addr : out unsigned;
      OK   : out Boolean);

   function Last_Errno return int is
      Ptr : constant Errno_Access := C_Errno_Location;
   begin
      if Ptr = null then
         return 0;
      end if;
      return Ptr.all;
   end Last_Errno;

   function Host_To_Net_16 (V : Positive) return unsigned_short is
      U : constant Unsigned_16 := Unsigned_16 (V);
   begin
      return unsigned_short (Shift_Left (U and 16#00FF#, 8)
                             or Shift_Right (U and 16#FF00#, 8));
   end Host_To_Net_16;

   procedure Set_Non_Blocking (FD : FD_Type; OK : out Boolean) is
      Flag : aliased int := 1;
   begin
      OK := (C_Ioctl (FD, FIONBIO, Flag'Address) = 0);
   end Set_Non_Blocking;

   procedure Resolve_IPv4
     (Host : String;
      Addr : out unsigned;
      OK   : out Boolean)
   is
      V4    : DNS_Resolver.Types.IPv4_Address;
      LitOK : Boolean;
      Addrs : DNS_Address_List;
      ResOK : Boolean;

      function Pack_IPv4
        (B : DNS_Resolver.Types.IPv4_Address) return unsigned;

      function Pack_IPv4
        (B : DNS_Resolver.Types.IPv4_Address) return unsigned
      is
      begin
         --  Little-endian network-order IPv4 bytes on x86_64 Linux.
         return unsigned
           (Unsigned_32 (B (1))
            or Shift_Left (Unsigned_32 (B (2)), 8)
            or Shift_Left (Unsigned_32 (B (3)), 16)
            or Shift_Left (Unsigned_32 (B (4)), 24));
      end Pack_IPv4;
   begin
      Addr := 0;
      OK   := False;

      if Host = "" or else Host = "0.0.0.0" then
         Addr := 0;
         OK   := True;
         return;
      end if;

      if Host'Length <= 256 then
         DNS_Local.Parse_IPv4_Literal (Host, V4, LitOK);
         if LitOK then
            Addr := Pack_IPv4 (V4);
            OK   := True;
            return;
         end if;
      end if;

      Resolve_Host (Host, Addrs, ResOK);
      if ResOK then
         for I in 1 .. Addrs.Count loop
            if Addrs.Items (I).Family = Family_IPv4 then
               for K in 1 .. 4 loop
                  V4 (K) := Addrs.Items (I).Addr (K);
               end loop;
               Addr := Pack_IPv4 (V4);
               OK   := True;
               return;
            end if;
         end loop;
      end if;
   end Resolve_IPv4;

   function Event_Set
     (Mask : Interfaces.C.short;
      Flag : Interfaces.C.short) return Boolean
   is
   begin
      return (Unsigned_16 (Mask) and Unsigned_16 (Flag)) /= 0;
   end Event_Set;

   procedure Create_TCP_Listener
     (Host : String;
      Port : Positive;
      FD   : out FD_Type;
      OK   : out Boolean)
   is
      Sock      : FD_Type;
      One       : aliased int := 1;
      Addr_Val  : unsigned;
      Bind_Addr : aliased Sockaddr_In;
      RC        : int;
   begin
      FD := Invalid_FD;
      OK := False;

      Resolve_IPv4 (Host, Addr_Val, OK);
      if not OK then
         return;
      end if;

      Sock := C_Socket (AF_INET, SOCK_STREAM, 0);
      if Sock < 0 then
         OK := False;
         return;
      end if;

      RC := C_Setsockopt
        (Sock, SOL_SOCKET, SO_REUSEADDR,
         One'Address, Sockaddr_Len (One'Size / 8));
      if RC /= 0 then
         Close_FD (Sock);
         OK := False;
         return;
      end if;

      Set_Non_Blocking (Sock, OK);
      if not OK then
         Close_FD (Sock);
         return;
      end if;

      Bind_Addr :=
        (Sin_Family => unsigned_short (AF_INET),
         Sin_Port   => Host_To_Net_16 (Port),
         Sin_Addr   => Addr_Val,
         Sin_Zero   => [others => 0]);

      if C_Bind (Sock, Bind_Addr'Address,
                 Sockaddr_Len (Bind_Addr'Size / 8)) /= 0
      then
         Close_FD (Sock);
         OK := False;
         return;
      end if;

      if C_Listen (Sock, 128) /= 0 then
         Close_FD (Sock);
         OK := False;
         return;
      end if;

      FD := Sock;
      OK := True;
   end Create_TCP_Listener;

   procedure Format_IPv4_Addr
     (Net_Addr : unsigned;
      Output   : out String;
      Out_Len  : out Natural);

   procedure Format_IPv4_Addr
     (Net_Addr : unsigned;
      Output   : out String;
      Out_Len  : out Natural)
   is
      V   : constant Unsigned_32 := Unsigned_32 (Net_Addr);
      Pos : Natural := 0;

      procedure Append_Octet (Byte_Val : Unsigned_32);
      procedure Append_Octet (Byte_Val : Unsigned_32) is
         B : constant Natural := Natural (Byte_Val and 16#FF#);
      begin
         if B >= 100 then
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + B / 100);
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + (B / 10) mod 10);
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + B mod 10);
         elsif B >= 10 then
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + B / 10);
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + B mod 10);
         else
            Pos := Pos + 1;
            Output (Output'First + Pos - 1) :=
              Character'Val (Character'Pos ('0') + B);
         end if;
      end Append_Octet;
   begin
      Output  := [others => ' '];
      Out_Len := 0;
      if Output'Length < 15 then
         return;
      end if;
      Append_Octet (V);
      Pos := Pos + 1;
      Output (Output'First + Pos - 1) := '.';
      Append_Octet (Shift_Right (V, 8));
      Pos := Pos + 1;
      Output (Output'First + Pos - 1) := '.';
      Append_Octet (Shift_Right (V, 16));
      Pos := Pos + 1;
      Output (Output'First + Pos - 1) := '.';
      Append_Octet (Shift_Right (V, 24));
      Out_Len := Pos;
   end Format_IPv4_Addr;

   procedure Accept_Client
     (Listen_FD   : FD_Type;
      Client_FD   : out FD_Type;
      Peer_IP     : out String;
      Peer_IP_Len : out Natural;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      Sock      : FD_Type;
      One       : aliased int := 1;
      Peer_Addr : aliased Sockaddr_In :=
        (Sin_Family => 0, Sin_Port => 0, Sin_Addr => 0,
         Sin_Zero => [others => 0]);
      Addr_Len  : aliased Sockaddr_Len := Sockaddr_Len (Peer_Addr'Size / 8);
      Err       : int;
      NB_OK     : Boolean;
      Ignored   : int;
   begin
      Client_FD   := Invalid_FD;
      Peer_IP     := [others => ' '];
      Peer_IP_Len := 0;
      Would_Block := False;
      OK          := False;

      Sock := C_Accept (Listen_FD, Peer_Addr'Address, Addr_Len'Address);
      if Sock < 0 then
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
         return;
      end if;

      Set_Non_Blocking (Sock, NB_OK);
      if not NB_OK then
         Close_FD (Sock);
         return;
      end if;

      Ignored := C_Setsockopt
        (Sock, IPPROTO_TCP, TCP_NODELAY,
         One'Address, Sockaddr_Len (One'Size / 8));
      pragma Unreferenced (Ignored);

      if Peer_Addr.Sin_Family = unsigned_short (AF_INET)
        and then Peer_IP'Length >= 15
      then
         Format_IPv4_Addr (Peer_Addr.Sin_Addr, Peer_IP, Peer_IP_Len);
      elsif Peer_IP'Length >= 7 then
         declare
            Unk : constant String := "unknown";
         begin
            for I in 0 .. Unk'Length - 1 loop
               Peer_IP (Peer_IP'First + I) := Unk (Unk'First + I);
            end loop;
            Peer_IP_Len := Unk'Length;
         end;
      end if;

      Client_FD := Sock;
      OK        := True;
   end Accept_Client;

   function C_WS_Connect_NB
     (Family          : Unsigned_8;
      Addr_16         : System.Address;
      Scope_ID        : Unsigned_32;
      Port            : Unsigned_16;
      Out_FD          : access int;
      Out_In_Progress : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_connect_nb";

   function C_WS_UDP_Open_NB
     (NS_IPv4 : System.Address;
      Port    : Unsigned_16;
      Out_FD  : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_udp_open_nb";

   function C_WS_UDP_Open_NB_Ep
     (Family  : Unsigned_8;
      Addr_16 : System.Address;
      Port    : Unsigned_16;
      Out_FD  : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_udp_open_nb_ep";

   function C_WS_UDP_Send_NB
     (FD       : int;
      Buf      : System.Address;
      Len      : int;
      Out_Sent : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_udp_send_nb";

   function C_WS_UDP_Recv_NB
     (FD              : int;
      Buf             : System.Address;
      Cap             : int;
      Out_Len         : access int;
      Out_Would_Block : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_udp_recv_nb";

   function C_WS_Monotonic_Sec return Integer_64
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_monotonic_sec";

   function C_WS_Monotonic_Ms return Unsigned_64
     with Import => True, Convention => C,
          External_Name => "ada4m_ws_monotonic_ms";

   procedure Resolve_Host
     (Host  : String;
      Addrs : out DNS_Address_List;
      OK    : out Boolean)
   is
      V4    : DNS_Resolver.Types.IPv4_Address;
      V6    : DNS_Resolver.Types.IPv6_Address;
      LitOK : Boolean;
      File  : Ada.Text_IO.File_Type;
      Line  : String (1 .. 1_024);
      Last  : Natural;
      Is_V6 : Boolean;
      Found : Boolean;

      procedure Append_Endpoint
        (Fam : Address_Family;
         B   : Addr_Bytes_16);

      procedure Append_Endpoint
        (Fam : Address_Family;
         B   : Addr_Bytes_16)
      is
      begin
         if Addrs.Count = Max_DNS_Endpoints then
            return;
         end if;
         for I in 1 .. Addrs.Count loop
            if Addrs.Items (I).Family = Fam
              and then Addrs.Items (I).Addr = B
            then
               return;
            end if;
         end loop;
         Addrs.Count := Addrs.Count + 1;
         Addrs.Items (Addrs.Count) :=
           (Family => Fam, Addr => B, Scope_ID => 0);
      end Append_Endpoint;
   begin
      Addrs := Empty_DNS_List;
      OK    := False;

      if Host'Length = 0
        or else Host'Length > DNS_Resolver.Types.Max_Hostname_Length
      then
         return;
      end if;

      --  1. IPv4 literal
      DNS_Local.Parse_IPv4_Literal (Host, V4, LitOK);
      if LitOK then
         declare
            B : Addr_Bytes_16 := [others => 0];
         begin
            for K in 1 .. 4 loop
               B (K) := V4 (K);
            end loop;
            Append_Endpoint (Family_IPv4, B);
         end;
         OK := True;
         return;
      end if;

      --  2. IPv6 literal
      DNS_Local.Parse_IPv6_Literal (Host, V6, LitOK);
      if LitOK then
         declare
            B : Addr_Bytes_16 := [others => 0];
         begin
            for K in 1 .. 16 loop
               B (K) := V6 (K);
            end loop;
            Append_Endpoint (Family_IPv6, B);
         end;
         OK := True;
         return;
      end if;

      --  3. Local /etc/hosts lookup (zero network I/O, zero getaddrinfo)
      begin
         Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/etc/hosts");
         while not Ada.Text_IO.End_Of_File (File)
           and then Addrs.Count < Max_DNS_Endpoints
         loop
            Ada.Text_IO.Get_Line (File, Line, Last);
            DNS_Local.Match_Hosts_Line
              (Line (1 .. Last), Host, Is_V6, V4, V6, Found);
            if Found then
               declare
                  B : Addr_Bytes_16 := [others => 0];
               begin
                  if Is_V6 then
                     for K in 1 .. 16 loop
                        B (K) := V6 (K);
                     end loop;
                     Append_Endpoint (Family_IPv6, B);
                  else
                     for K in 1 .. 4 loop
                        B (K) := V4 (K);
                     end loop;
                     Append_Endpoint (Family_IPv4, B);
                  end if;
               end;
            end if;
         end loop;
         Ada.Text_IO.Close (File);
      exception
         when others =>
            if Ada.Text_IO.Is_Open (File) then
               Ada.Text_IO.Close (File);
            end if;
      end;

      OK := (Addrs.Count > 0);
   end Resolve_Host;

   procedure Load_Nameserver_IPv4
     (Addr  : out DNS_Resolver.Types.IPv4_Address;
      Found : out Boolean)
   is
      File : Ada.Text_IO.File_Type;
      Line : String (1 .. 1_024);
      Last : Natural;
      Cand : DNS_Resolver.Types.IPv4_Address;
      Hit  : Boolean;
   begin
      Addr  := DNS_Resolver.Types.Zero_IPv4;
      Found := False;

      begin
         Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/etc/resolv.conf");
         while not Ada.Text_IO.End_Of_File (File) loop
            Ada.Text_IO.Get_Line (File, Line, Last);
            DNS_Local.Parse_Resolv_Conf_Line (Line (1 .. Last), Cand, Hit);
            if Hit then
               Addr  := Cand;
               Found := True;
               exit;
            end if;
         end loop;
         Ada.Text_IO.Close (File);
      exception
         when others =>
            if Ada.Text_IO.Is_Open (File) then
               Ada.Text_IO.Close (File);
            end if;
      end;
   end Load_Nameserver_IPv4;

   procedure Load_Resolv_Conf
     (Nameservers    : out HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : out HTTP2_Webserver.DNS_Local.Search_Domain_List)
   is
      File    : Ada.Text_IO.File_Type;
      Line    : String (1 .. 1_024);
      Last    : Natural;
      NS      : DNS_Local.Nameserver_Entry;
      NS_Hit  : Boolean;
   begin
      Nameservers    := DNS_Local.Empty_Nameserver_List;
      Search_Domains := DNS_Local.Empty_Search_Domain_List;

      begin
         Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/etc/resolv.conf");
         while not Ada.Text_IO.End_Of_File (File) loop
            Ada.Text_IO.Get_Line (File, Line, Last);
            DNS_Local.Parse_Resolv_Conf_Nameserver
              (Line (1 .. Last), NS, NS_Hit);
            if NS_Hit then
               DNS_Local.Append_Nameserver (Nameservers, NS);
            else
               declare
                  S_Match : Boolean;
               begin
                  DNS_Local.Parse_Resolv_Conf_Search_Line
                    (Line (1 .. Last), Search_Domains, S_Match);
                  pragma Unreferenced (S_Match);
               end;
            end if;
         end loop;
         Ada.Text_IO.Close (File);
      exception
         when others =>
            if Ada.Text_IO.Is_Open (File) then
               Ada.Text_IO.Close (File);
            end if;
      end;
   end Load_Resolv_Conf;

   procedure Open_UDP_Non_Blocking
     (Nameserver : DNS_Resolver.Types.IPv4_Address;
      Port       : Positive;
      FD         : out FD_Type;
      OK         : out Boolean)
   is
      type Raw_4 is array (1 .. 4) of Unsigned_8 with Convention => C;
      Raw    : aliased Raw_4;
      Out_FD : aliased int := -1;
      RC     : int;
   begin
      FD := Invalid_FD;
      OK := False;

      if Port > 65_535 then
         return;
      end if;

      for I in 1 .. 4 loop
         Raw (I) := Nameserver (I);
      end loop;

      RC := C_WS_UDP_Open_NB (Raw'Address, Unsigned_16 (Port), Out_FD'Access);
      if RC = 0 and then Out_FD >= 0 then
         FD := Out_FD;
         OK := True;
      end if;
   end Open_UDP_Non_Blocking;

   procedure Open_UDP_Endpoint_Non_Blocking
     (Nameserver : HTTP2_Webserver.DNS_Local.Nameserver_Entry;
      FD         : out FD_Type;
      OK         : out Boolean)
   is
      type Raw_16 is array (1 .. 16) of Unsigned_8 with Convention => C;
      Raw      : aliased Raw_16 := [others => 0];
      Fam_Code : Unsigned_8;
      Out_FD   : aliased int := -1;
      RC       : int;
   begin
      FD := Invalid_FD;
      OK := False;

      if Nameserver.Is_IPv6 then
         Fam_Code := 6;
         for I in 1 .. 16 loop
            Raw (I) := Nameserver.IPv6 (I);
         end loop;
      else
         Fam_Code := 4;
         for I in 1 .. 4 loop
            Raw (I) := Nameserver.IPv4 (I);
         end loop;
      end if;

      RC := C_WS_UDP_Open_NB_Ep
        (Fam_Code, Raw'Address, Unsigned_16 (Nameserver.Port), Out_FD'Access);
      if RC = 0 and then Out_FD >= 0 then
         FD := Out_FD;
         OK := True;
      end if;
   end Open_UDP_Endpoint_Non_Blocking;

   procedure Send_UDP_Non_Blocking
     (FD   : FD_Type;
      Buf  : DNS_Resolver.Types.Octet_Array;
      Len  : Natural;
      OK   : out Boolean)
   is
      Sent : aliased int := 0;
      RC   : int;
   begin
      OK := False;
      if FD = Invalid_FD or else Len = 0 or else Len > Buf'Length then
         return;
      end if;

      RC := C_WS_UDP_Send_NB (FD, Buf (Buf'First)'Address, int (Len),
                              Sent'Access);
      OK := (RC = 0 and then Natural (Sent) = Len);
   end Send_UDP_Non_Blocking;

   procedure Recv_UDP_Non_Blocking
     (FD          : FD_Type;
      Buf         : out DNS_Resolver.Types.Octet_Array;
      Bytes_Read  : out Natural;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      Got : aliased int := 0;
      WB  : aliased int := 0;
      RC  : int;
   begin
      Buf         := [others => 0];
      Bytes_Read  := 0;
      Would_Block := False;
      OK          := False;

      if FD = Invalid_FD or else Buf'Length = 0 then
         return;
      end if;

      RC := C_WS_UDP_Recv_NB
        (FD              => FD,
         Buf             => Buf (Buf'First)'Address,
         Cap             => int (Buf'Length),
         Out_Len         => Got'Access,
         Out_Would_Block => WB'Access);
      if RC /= 0 then
         return;
      end if;

      if WB /= 0 then
         Would_Block := True;
         OK          := True;
         return;
      end if;

      if Got >= 0 and then Natural (Got) <= Buf'Length then
         Bytes_Read := Natural (Got);
         OK         := True;
      end if;
   end Recv_UDP_Non_Blocking;

   procedure Read_DNS_Non_Blocking
     (FD          : FD_Type;
      Buf         : out DNS_Resolver.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Buf         := [others => 0];
      Bytes_Read  := 0;
      EOF         := False;
      Would_Block := False;
      OK          := False;

      if FD = Invalid_FD or else Buf'Length = 0 then
         return;
      end if;

      RC := C_Read (FD, Buf (Buf'First)'Address, size_t (Buf'Length));
      if RC > 0 then
         Bytes_Read := Natural (RC);
         OK         := True;
      elsif RC = 0 then
         EOF := True;
         OK  := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Read_DNS_Non_Blocking;

   procedure Write_DNS_Non_Blocking
     (FD            : FD_Type;
      Buf           : DNS_Resolver.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Bytes_Written := 0;
      Would_Block   := False;
      OK            := False;

      if FD = Invalid_FD then
         return;
      end if;
      if Len = 0 then
         OK := True;
         return;
      end if;
      if Len > Buf'Length then
         return;
      end if;

      RC := C_Send (FD, Buf (Buf'First)'Address, size_t (Len), MSG_NOSIGNAL);
      if RC >= 0 then
         Bytes_Written := Natural (RC);
         OK            := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Write_DNS_Non_Blocking;

   procedure Connect_Endpoint_Non_Blocking
     (Ep          : Resolved_Endpoint;
      Port        : Positive;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean)
   is
      type Raw_16 is array (1 .. 16) of Unsigned_8
        with Convention => C;

      Fam_Code : Unsigned_8 := 0;
      Raw      : aliased Raw_16 := [others => 0];
      Out_FD   : aliased int := -1;
      Out_Prog : aliased int := 0;
      RC       : int;
   begin
      FD          := Invalid_FD;
      In_Progress := False;
      OK          := False;

      if Ep.Family = Family_IPv4 then
         Fam_Code := 4;
      elsif Ep.Family = Family_IPv6 then
         Fam_Code := 6;
      else
         return;
      end if;

      for B in 1 .. 16 loop
         Raw (B) := Ep.Addr (B);
      end loop;

      RC := C_WS_Connect_NB
        (Family          => Fam_Code,
         Addr_16         => Raw'Address,
         Scope_ID        => Ep.Scope_ID,
         Port            => Unsigned_16 (Port),
         Out_FD          => Out_FD'Access,
         Out_In_Progress => Out_Prog'Access);
      if RC = 0 and then Out_FD >= 0 then
         FD          := Out_FD;
         In_Progress := (Out_Prog /= 0);
         OK          := True;
      end if;
   end Connect_Endpoint_Non_Blocking;

   procedure Connect_Unix_Non_Blocking
     (Socket_Path : String;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean)
   is
      Sock  : FD_Type;
      SA    : aliased Sockaddr_Un;
      RC    : int;
      Err   : int;
      NB_OK : Boolean;
   begin
      FD          := Invalid_FD;
      In_Progress := False;
      OK          := False;

      if Socket_Path'Length = 0 or else Socket_Path'Length > 107 then
         return;
      end if;

      Sock := C_Socket (AF_UNIX, SOCK_STREAM, 0);
      if Sock < 0 then
         return;
      end if;

      Set_Non_Blocking (Sock, NB_OK);
      if not NB_OK then
         Close_FD (Sock);
         return;
      end if;

      SA.Sun_Family := unsigned_short (AF_UNIX);
      SA.Sun_Path   := [others => 0];
      for I in 0 .. Socket_Path'Length - 1 loop
         SA.Sun_Path (1 + I) :=
           unsigned_char (Character'Pos (Socket_Path (Socket_Path'First + I)));
      end loop;

      RC := C_Connect
        (Sock, SA'Address, Sockaddr_Len (2 + Socket_Path'Length + 1));
      if RC = 0 then
         FD := Sock;
         OK := True;
         return;
      end if;

      Err := Last_Errno;
      if Err = EINPROGRESS then
         FD          := Sock;
         In_Progress := True;
         OK          := True;
      else
         Close_FD (Sock);
         OK := False;
      end if;
   end Connect_Unix_Non_Blocking;

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean)
   is
      Sock_Err : aliased int := 0;
      Opt_Len  : aliased Sockaddr_Len := Sockaddr_Len (Sock_Err'Size / 8);
   begin
      if C_Getsockopt
        (FD, SOL_SOCKET, SO_ERROR, Sock_Err'Address, Opt_Len'Address) = 0
        and then Sock_Err = 0
      then
         OK := True;
      else
         OK := False;
      end if;
   end Check_Connect_Complete;

   procedure Read_Non_Blocking
     (FD          : FD_Type;
      Buf         : out HTTP2.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Bytes_Read  := 0;
      EOF         := False;
      Would_Block := False;
      OK          := False;

      if Buf'Length = 0 then
         Would_Block := True;
         OK          := True;
         return;
      end if;

      RC := C_Recv (FD, Buf'Address, size_t (Buf'Length), 0);
      if RC > 0 then
         Bytes_Read := Natural (RC);
         OK         := True;
      elsif RC = 0 then
         EOF := True;
         OK  := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Read_Non_Blocking;

   procedure Write_Non_Blocking
     (FD            : FD_Type;
      Buf           : HTTP2.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Bytes_Written := 0;
      Would_Block   := False;
      OK            := False;

      if Len = 0 then
         OK := True;
         return;
      end if;

      RC := C_Send (FD, Buf'Address, size_t (Len), MSG_NOSIGNAL);
      if RC >= 0 then
         Bytes_Written := Natural (RC);
         OK            := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Write_Non_Blocking;

   procedure Read_PG_Non_Blocking
     (FD          : FD_Type;
      Buf         : out PG_Wire.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Bytes_Read  := 0;
      EOF         := False;
      Would_Block := False;
      OK          := False;

      if Buf'Length = 0 then
         Would_Block := True;
         OK          := True;
         return;
      end if;

      RC := C_Recv (FD, Buf'Address, size_t (Buf'Length), 0);
      if RC > 0 then
         Bytes_Read := Natural (RC);
         OK         := True;
      elsif RC = 0 then
         EOF := True;
         OK  := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Read_PG_Non_Blocking;

   procedure Write_PG_Non_Blocking
     (FD            : FD_Type;
      Buf           : PG_Wire.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean)
   is
      RC  : ptrdiff_t;
      Err : int;
   begin
      Bytes_Written := 0;
      Would_Block   := False;
      OK            := False;

      if Len = 0 then
         OK := True;
         return;
      end if;

      RC := C_Send (FD, Buf'Address, size_t (Len), MSG_NOSIGNAL);
      if RC >= 0 then
         Bytes_Written := Natural (RC);
         OK            := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK or else Err = EINTR then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Write_PG_Non_Blocking;

   procedure Shutdown_Write (FD : FD_Type) is
      Ignored : int;
   begin
      if FD >= 0 then
         Ignored := C_Shutdown (FD, SHUT_WR);
         pragma Unreferenced (Ignored);
      end if;
   end Shutdown_Write;

   procedure Close_FD (FD : in out FD_Type) is
      Ignored : int;
   begin
      if FD >= 0 then
         Ignored := C_Close (FD);
         pragma Unreferenced (Ignored);
         FD := Invalid_FD;
      end if;
   end Close_FD;

   procedure Poll_FDs
     (FDs        : in out Poll_FD_Array;
      Count      : Natural;
      Timeout_Ms : Integer;
      Ready      : out Integer;
      OK         : out Boolean)
   is
      RC  : int;
      Err : int;
   begin
      Ready := 0;
      OK    := True;

      if Count = 0 then
         return;
      end if;

      RC := C_Poll (FDs'Address, unsigned_long (Count), int (Timeout_Ms));
      if RC >= 0 then
         Ready := Integer (RC);
      else
         Err := Last_Errno;
         if Err /= EINTR then
            OK := False;
         end if;
      end if;
   end Poll_FDs;

   procedure Setup_Shutdown_Signal_FD
     (Sig_FD : out FD_Type;
      OK     : out Boolean)
   is
      Block_Mask : aliased Sig_Buffer := [others => 0];
      Term_Mask  : aliased Sig_Buffer := [others => 0];
      SFD        : FD_Type;
      NB_OK      : Boolean;
   begin
      Sig_FD := Invalid_FD;
      OK     := False;

      if C_Sigemptyset (Block_Mask'Address) /= 0
        or else C_Sigaddset (Block_Mask'Address, SIGPIPE) /= 0
        or else C_Sigaddset (Block_Mask'Address, SIGTERM) /= 0
        or else C_Sigaddset (Block_Mask'Address, SIGINT) /= 0
        or else C_Sigprocmask
                  (SIG_BLOCK, Block_Mask'Address, System.Null_Address) /= 0
      then
         return;
      end if;

      if C_Sigemptyset (Term_Mask'Address) /= 0
        or else C_Sigaddset (Term_Mask'Address, SIGTERM) /= 0
        or else C_Sigaddset (Term_Mask'Address, SIGINT) /= 0
      then
         return;
      end if;

      SFD := C_Signalfd (Invalid_FD, Term_Mask'Address, 0);
      if SFD < 0 then
         return;
      end if;

      Set_Non_Blocking (SFD, NB_OK);
      if not NB_OK then
         Close_FD (SFD);
         return;
      end if;

      Sig_FD := SFD;
      OK     := True;
   end Setup_Shutdown_Signal_FD;

   procedure Drain_Signal_FD
     (Sig_FD     : FD_Type;
      Got_Signal : out Boolean)
   is
      Info : aliased Sig_Buffer := [others => 0];
      RC   : ptrdiff_t;
   begin
      Got_Signal := False;
      if Sig_FD < 0 then
         return;
      end if;

      loop
         RC := C_Read (Sig_FD, Info'Address, size_t (Info'Length));
         exit when RC <= 0;
         Got_Signal := True;
      end loop;
   end Drain_Signal_FD;

   procedure Read_Random_Bytes
     (Buf : out PG_Wire.Types.Octet_Array;
      OK  : out Boolean)
   is
      use GNAT.OS_Lib;
      FD  : File_Descriptor;
      Pos : Natural := 0;
      N   : Integer;
   begin
      Buf := [others => 0];
      OK  := False;
      FD  := Open_Read ("/dev/urandom", Binary);
      if FD = GNAT.OS_Lib.Invalid_FD then
         return;
      end if;

      while Pos < Buf'Length loop
         N := Read (FD, Buf (Buf'First + Pos)'Address, Buf'Length - Pos);
         if N <= 0 then
            Close (FD);
            return;
         end if;
         Pos := Pos + Natural (N);
      end loop;

      Close (FD);
      OK := True;
   end Read_Random_Bytes;

   procedure Current_Wall_Time
     (Unix_Seconds : out Interfaces.Integer_64;
      Millis       : out Natural)
   is
      TS : aliased C_Timespec;
   begin
      if C_Clock_Gettime (CLOCK_REALTIME, TS'Address) = 0
        and then TS.Tv_Sec >= 0
      then
         Unix_Seconds := Integer_64 (TS.Tv_Sec);
         if TS.Tv_Nsec >= 0 and then TS.Tv_Nsec < 1_000_000_000 then
            Millis := Natural (TS.Tv_Nsec / 1_000_000);
         else
            Millis := 0;
         end if;
      else
         Unix_Seconds := 0;
         Millis       := 0;
      end if;
   end Current_Wall_Time;

   function Current_Unix_Seconds return Interfaces.Integer_64 is
      Sec : Integer_64;
      Ms  : Natural;
   begin
      Current_Wall_Time (Sec, Ms);
      if Sec < 0 then
         return 0;
      end if;
      return Sec;
   end Current_Unix_Seconds;

   function Current_Monotonic_Seconds return Interfaces.Integer_64 is
      Raw : constant Integer_64 := C_WS_Monotonic_Sec;
   begin
      if Raw < 0 then
         return 0;
      end if;
      return Raw;
   end Current_Monotonic_Seconds;

   function Current_Monotonic_Ms return DNS_Resolver.Types.Timestamp_Ms is
   begin
      return C_WS_Monotonic_Ms;
   end Current_Monotonic_Ms;

   procedure Write_Stdout
     (Buf : String;
      Len : Natural)
   is
      Written : Natural := 0;
      RC      : ptrdiff_t;
      Err     : int;
   begin
      if Len = 0 or else Len > Buf'Length then
         return;
      end if;

      while Written < Len loop
         RC := C_Write
           (1, Buf (Buf'First + Written)'Address, size_t (Len - Written));
         if RC > 0 then
            Written := Written + Natural (RC);
         elsif RC = 0 then
            exit;
         else
            Err := Last_Errno;
            exit when Err /= EINTR;
         end if;
      end loop;
   end Write_Stdout;

end HTTP2_Webserver.POSIX;
