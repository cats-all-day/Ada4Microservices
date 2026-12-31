--  Thin Linux POSIX non-blocking socket, signalfd, poll, and random-entropy
--  boundary (SPARK_Mode => Off).

with Interfaces;
with Interfaces.C;
with DNS_Resolver.Types;
with HTTP2.Types;
with PG_Wire.Types;
with HTTP2_Webserver.DNS_Local;

package HTTP2_Webserver.POSIX
  with SPARK_Mode => Off
is
   use type Interfaces.C.int;

   subtype FD_Type is Interfaces.C.int;
   Invalid_FD : constant FD_Type := -1;

   POLLIN   : constant Interfaces.C.short := 1;
   POLLOUT  : constant Interfaces.C.short := 4;
   POLLERR  : constant Interfaces.C.short := 8;
   POLLHUP  : constant Interfaces.C.short := 16;
   POLLNVAL : constant Interfaces.C.short := 32;

   type Poll_FD is record
      FD      : FD_Type              := Invalid_FD;
      Events  : Interfaces.C.short   := 0;
      Revents : Interfaces.C.short   := 0;
   end record
     with Convention => C;

   type Poll_FD_Array is array (Positive range <>) of Poll_FD
     with Convention => C;

   function Event_Set
     (Mask : Interfaces.C.short;
      Flag : Interfaces.C.short) return Boolean;

   procedure Create_TCP_Listener
     (Host : String;
      Port : Positive;
      FD   : out FD_Type;
      OK   : out Boolean);

   procedure Accept_Client
     (Listen_FD   : FD_Type;
      Client_FD   : out FD_Type;
      Peer_IP     : out String;
      Peer_IP_Len : out Natural;
      Would_Block : out Boolean;
      OK          : out Boolean);

   Max_DNS_Endpoints : constant Positive := 4;
   subtype DNS_Endpoint_Index is Positive range 1 .. Max_DNS_Endpoints;
   subtype DNS_Endpoint_Count is Natural range 0 .. Max_DNS_Endpoints;

   type Address_Family is (Family_None, Family_IPv4, Family_IPv6);
   type Addr_Bytes_16 is array (1 .. 16) of Interfaces.Unsigned_8;

   type Resolved_Endpoint is record
      Family   : Address_Family         := Family_None;
      Addr     : Addr_Bytes_16          := [others => 0];
      Scope_ID : Interfaces.Unsigned_32 := 0;
   end record;

   Empty_Endpoint : constant Resolved_Endpoint :=
     (Family => Family_None, Addr => [others => 0], Scope_ID => 0);

   type Endpoint_Array is array (DNS_Endpoint_Index) of Resolved_Endpoint;

   type DNS_Address_List is record
      Items : Endpoint_Array     := [others => Empty_Endpoint];
      Count : DNS_Endpoint_Count := 0;
   end record;

   Empty_DNS_List : constant DNS_Address_List :=
     (Items => [others => Empty_Endpoint], Count => 0);

   --  Synchronous local-only resolution (IPv4/IPv6 literals and /etc/hosts).
   --  Never calls getaddrinfo(3) and never performs network I/O.
   procedure Resolve_Host
     (Host  : String;
      Addrs : out DNS_Address_List;
      OK    : out Boolean);

   procedure Load_Nameserver_IPv4
     (Addr  : out DNS_Resolver.Types.IPv4_Address;
      Found : out Boolean);

   procedure Load_Resolv_Conf
     (Nameservers    : out HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : out HTTP2_Webserver.DNS_Local.Search_Domain_List);

   procedure Open_UDP_Non_Blocking
     (Nameserver : DNS_Resolver.Types.IPv4_Address;
      Port       : Positive;
      FD         : out FD_Type;
      OK         : out Boolean);

   procedure Open_UDP_Endpoint_Non_Blocking
     (Nameserver : HTTP2_Webserver.DNS_Local.Nameserver_Entry;
      FD         : out FD_Type;
      OK         : out Boolean);

   procedure Send_UDP_Non_Blocking
     (FD   : FD_Type;
      Buf  : DNS_Resolver.Types.Octet_Array;
      Len  : Natural;
      OK   : out Boolean);

   procedure Recv_UDP_Non_Blocking
     (FD          : FD_Type;
      Buf         : out DNS_Resolver.Types.Octet_Array;
      Bytes_Read  : out Natural;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Read_DNS_Non_Blocking
     (FD          : FD_Type;
      Buf         : out DNS_Resolver.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Write_DNS_Non_Blocking
     (FD            : FD_Type;
      Buf           : DNS_Resolver.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean);

   procedure Connect_Endpoint_Non_Blocking
     (Ep          : Resolved_Endpoint;
      Port        : Positive;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean);

   procedure Connect_Unix_Non_Blocking
     (Socket_Path : String;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean);

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean);

   procedure Read_Non_Blocking
     (FD          : FD_Type;
      Buf         : out HTTP2.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Write_Non_Blocking
     (FD            : FD_Type;
      Buf           : HTTP2.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean);

   procedure Read_PG_Non_Blocking
     (FD          : FD_Type;
      Buf         : out PG_Wire.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Write_PG_Non_Blocking
     (FD            : FD_Type;
      Buf           : PG_Wire.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean);

   procedure Shutdown_Write (FD : FD_Type);
   procedure Close_FD (FD : in out FD_Type);

   procedure Poll_FDs
     (FDs        : in out Poll_FD_Array;
      Count      : Natural;
      Timeout_Ms : Integer;
      Ready      : out Integer;
      OK         : out Boolean);

   procedure Setup_Shutdown_Signal_FD
     (Sig_FD : out FD_Type;
      OK     : out Boolean);

   procedure Drain_Signal_FD
     (Sig_FD     : FD_Type;
      Got_Signal : out Boolean);

   procedure Read_Random_Bytes
     (Buf : out PG_Wire.Types.Octet_Array;
      OK  : out Boolean);

   procedure Current_Wall_Time
     (Unix_Seconds : out Interfaces.Integer_64;
      Millis       : out Natural);

   function Current_Unix_Seconds return Interfaces.Integer_64;

   function Current_Monotonic_Seconds return Interfaces.Integer_64;

   function Current_Monotonic_Ms return DNS_Resolver.Types.Timestamp_Ms;

   procedure Write_Stdout
     (Buf : String;
      Len : Natural);

end HTTP2_Webserver.POSIX;
