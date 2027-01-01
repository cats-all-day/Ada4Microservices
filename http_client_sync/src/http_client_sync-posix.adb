--  Implementation of HTTP_Client_Sync.POSIX (SPARK_Mode => Off).

with Interfaces.C.Strings;
with System;

package body HTTP_Client_Sync.POSIX
  with SPARK_Mode => Off
is
   use Interfaces;
   use Interfaces.C;
   use HTTP_Client_Sync.Types;

   SOL_SOCKET   : constant int := 1;
   SO_ERROR     : constant int := 4;
   MSG_NOSIGNAL : constant int := 16#4000#;

   EINTR       : constant int := 4;
   EAGAIN      : constant int := 11;
   EWOULDBLOCK : constant int := 11;

   POLLIN   : constant short := 1;
   POLLOUT  : constant short := 4;
   POLLERR  : constant short := 8;
   POLLHUP  : constant short := 16;
   POLLNVAL : constant short := 32;

   subtype Sockaddr_Len is unsigned;

   type Poll_FD is record
      FD      : int   := -1;
      Events  : short := 0;
      Revents : short := 0;
   end record
     with Convention => C;

   type Errno_Access is access all int
     with Convention => C;

   function C_Errno_Location return Errno_Access
     with Import => True, Convention => C, External_Name => "__errno_location";

   function C_Resolve
     (Host      : Interfaces.C.Strings.chars_ptr;
      Families  : System.Address;
      Addrs_16  : System.Address;
      Scopes    : System.Address;
      Max_Addrs : int;
      Out_Count : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_sync_resolve";

   function C_Connect_NB
     (Family          : Unsigned_8;
      Addr_16         : System.Address;
      Scope_ID        : Unsigned_32;
      Port            : Unsigned_16;
      Out_FD          : access int;
      Out_In_Progress : access int) return int
     with Import => True, Convention => C,
          External_Name => "ada4m_sync_connect_nb";

   function C_Monotonic_Sec return Integer_64
     with Import => True, Convention => C,
          External_Name => "ada4m_sync_monotonic_sec";

   function C_Monotonic_Ms return Unsigned_64
     with Import => True, Convention => C,
          External_Name => "ada4m_sync_monotonic_ms";

   function C_Getsockopt
     (FD      : int;
      Level   : int;
      Optname : int;
      Optval  : System.Address;
      Optlen  : System.Address) return int
     with Import => True, Convention => C, External_Name => "getsockopt";

   function C_Recv
     (FD    : int;
      Buf   : System.Address;
      Len   : size_t;
      Flags : int) return long
     with Import => True, Convention => C, External_Name => "recv";

   function C_Send
     (FD    : int;
      Buf   : System.Address;
      Len   : size_t;
      Flags : int) return long
     with Import => True, Convention => C, External_Name => "send";

   function C_Poll
     (FDs     : System.Address;
      NFDs    : unsigned_long;
      Timeout : int) return int
     with Import => True, Convention => C, External_Name => "poll";

   function C_Close (FD : int) return int
     with Import => True, Convention => C, External_Name => "close";

   function Last_Errno return int;
   function Event_Set (Mask, Flag : short) return Boolean;

   function Last_Errno return int is
      Ptr : constant Errno_Access := C_Errno_Location;
   begin
      if Ptr = null then
         return 0;
      end if;
      return Ptr.all;
   end Last_Errno;

   function Event_Set (Mask, Flag : short) return Boolean is
   begin
      return (Unsigned_16 (Mask) and Unsigned_16 (Flag)) /= 0;
   end Event_Set;

   procedure Resolve_Host
     (Host  : String;
      Addrs : out HTTP_Client_Sync.Types.DNS_Address_List;
      OK    : out Boolean)
   is
      type Fam_Arr is array (1 .. Max_DNS_Endpoints) of Unsigned_8
        with Convention => C;
      type Raw_Addr_Arr is array (1 .. Max_DNS_Endpoints * 16) of Unsigned_8
        with Convention => C;
      type Scope_Arr is array (1 .. Max_DNS_Endpoints) of Unsigned_32
        with Convention => C;

      C_Host    : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Host);
      Fams      : aliased Fam_Arr := [others => 0];
      Raw_Addrs : aliased Raw_Addr_Arr := [others => 0];
      Scopes    : aliased Scope_Arr := [others => 0];
      Out_Cnt   : aliased int := 0;
      RC        : int;
   begin
      Addrs := Empty_DNS_List;
      OK    := False;

      RC := C_Resolve
        (Host      => C_Host,
         Families  => Fams'Address,
         Addrs_16  => Raw_Addrs'Address,
         Scopes    => Scopes'Address,
         Max_Addrs => int (Max_DNS_Endpoints),
         Out_Count => Out_Cnt'Access);
      Interfaces.C.Strings.Free (C_Host);

      if RC /= 0 or else Out_Cnt <= 0
        or else Natural (Out_Cnt) > Max_DNS_Endpoints
      then
         return;
      end if;

      Addrs.Count := DNS_Endpoint_Count (Out_Cnt);
      for I in 1 .. Addrs.Count loop
         if Fams (I) = 4 then
            Addrs.Items (I).Family := Family_IPv4;
         elsif Fams (I) = 6 then
            Addrs.Items (I).Family := Family_IPv6;
         else
            Addrs.Items (I).Family := Family_None;
         end if;
         for B in 1 .. 16 loop
            Addrs.Items (I).Addr (B) := Raw_Addrs ((I - 1) * 16 + B);
         end loop;
         Addrs.Items (I).Scope_ID := Scopes (I);
      end loop;
      OK := True;
   end Resolve_Host;

   procedure Connect_Endpoint_Non_Blocking
     (Ep          : HTTP_Client_Sync.Types.Resolved_Endpoint;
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

      RC := C_Connect_NB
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

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean)
   is
      Sock_Err : aliased int := 0;
      Err_Len  : aliased Sockaddr_Len := Sockaddr_Len (4);
      RC       : int;
   begin
      RC := C_Getsockopt
        (FD, SOL_SOCKET, SO_ERROR, Sock_Err'Address, Err_Len'Address);
      OK := (RC = 0 and then Sock_Err = 0);
   end Check_Connect_Complete;

   procedure Poll_Single
     (FD         : FD_Type;
      Want_Read  : Boolean;
      Want_Write : Boolean;
      Timeout_Ms : Natural;
      Readable   : out Boolean;
      Writable   : out Boolean;
      Hangup_Err : out Boolean;
      Timed_Out  : out Boolean;
      OK         : out Boolean)
   is
      PFD : aliased Poll_FD;
      Ev  : Unsigned_16 := 0;
      RC  : int;
   begin
      Readable   := False;
      Writable   := False;
      Hangup_Err := False;
      Timed_Out  := False;
      OK         := False;

      if Want_Read then
         Ev := Ev or Unsigned_16 (POLLIN);
      end if;
      if Want_Write then
         Ev := Ev or Unsigned_16 (POLLOUT);
      end if;

      PFD.FD      := FD;
      PFD.Events  := short (Ev);
      PFD.Revents := 0;

      loop
         RC := C_Poll (PFD'Address, 1, int (Timeout_Ms));
         exit when RC >= 0 or else Last_Errno /= EINTR;
      end loop;

      if RC < 0 then
         return;
      elsif RC = 0 then
         Timed_Out := True;
         OK        := True;
         return;
      end if;

      Readable   := Event_Set (PFD.Revents, POLLIN);
      Writable   := Event_Set (PFD.Revents, POLLOUT);
      Hangup_Err :=
        Event_Set (PFD.Revents, POLLERR)
        or else Event_Set (PFD.Revents, POLLHUP)
        or else Event_Set (PFD.Revents, POLLNVAL);
      OK := True;
   end Poll_Single;

   procedure Read_Non_Blocking
     (FD          : FD_Type;
      Buf         : out HTTP2.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean)
   is
      N   : long;
      Err : int;
   begin
      Buf         := [others => 0];
      Bytes_Read  := 0;
      EOF         := False;
      Would_Block := False;
      OK          := False;

      if Buf'Length = 0 then
         OK := True;
         return;
      end if;

      loop
         N := C_Recv (FD, Buf (Buf'First)'Address, size_t (Buf'Length), 0);
         exit when N >= 0 or else Last_Errno /= EINTR;
      end loop;

      if N > 0 and then N <= long (Buf'Length) then
         Bytes_Read := Natural (N);
         OK         := True;
      elsif N = 0 then
         EOF := True;
         OK  := True;
      else
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK then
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
      N   : long;
      Err : int;
   begin
      Bytes_Written := 0;
      Would_Block   := False;
      OK            := False;

      if Len = 0 then
         OK := True;
         return;
      end if;

      loop
         N := C_Send
           (FD, Buf (Buf'First)'Address, size_t (Len), MSG_NOSIGNAL);
         exit when N >= 0 or else Last_Errno /= EINTR;
      end loop;

      if N >= 0 and then N <= long (Len) then
         Bytes_Written := Natural (N);
         OK            := True;
      elsif N < 0 then
         Err := Last_Errno;
         if Err = EAGAIN or else Err = EWOULDBLOCK then
            Would_Block := True;
            OK          := True;
         end if;
      end if;
   end Write_Non_Blocking;

   procedure Close_FD (FD : in out FD_Type) is
      RC : int;
   begin
      if FD >= 0 then
         RC := C_Close (FD);
         pragma Unreferenced (RC);
         FD := Invalid_FD;
      end if;
   end Close_FD;

   function Current_Monotonic_Seconds return Interfaces.Integer_64 is
      Raw : constant Integer_64 := C_Monotonic_Sec;
   begin
      if Raw < 0 then
         return 0;
      end if;
      return Raw;
   end Current_Monotonic_Seconds;

   function Current_Monotonic_Ms return Interfaces.Unsigned_64 is
   begin
      return C_Monotonic_Ms;
   end Current_Monotonic_Ms;

end HTTP_Client_Sync.POSIX;
