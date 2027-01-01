--  Non-blocking PostgreSQL socket driver wrapping PG_Pooler.Pool,
--  PG_Wire.Session, and PG_Wire.Auth over Unix domain sockets and TCP.
--  Strictly isolated at the I/O boundary (SPARK_Mode => Off).

with Ada.Real_Time;
with Interfaces;
with DNS_Resolver.Types;
with DNS_Resolver.Client;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Health;
with PG_Wire.Types;
with PG_Pooler.Transaction;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.DNS_Coordinator;
with HTTP2_Webserver.PG_Logic;
with HTTP2_Webserver.PG_Core;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.PG_Driver
  with SPARK_Mode => Off
is
   subtype Query_Tag_Type is HTTP2_Webserver.PG_Core.Query_Tag_Type;

   type Completed_Reply is record
      HTTP_Conn      : Positive                            := 1;
      Stream_ID      : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Query_Tag      : Query_Tag_Type                      := 0;
      Head_Only      : Boolean                             := False;
      Service_Error  : Boolean                             := False;
      In_Transaction : Boolean                             := False;
      Tx_Failed      : Boolean                             := False;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_503_Service_Unavailable;
      Error_Code     : String (1 .. 32)                    := [others => ' '];
      Error_Len      : Natural                             := 0;
      Resp_Buf       : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes)    := [others => 0];
      Resp_Len       : Natural                             := 0;
   end record;

   subtype Completed_Reply_Meta is
     HTTP2_Webserver.PG_Core.Completed_Reply_Meta;

   subtype DB_Resp_Buffer is HTTP2_Webserver.PG_Core.DB_Resp_Buffer;

   type Completed_Reply_Access is access constant Completed_Reply_Meta;
   type PG_Bytes_Access is access constant DB_Resp_Buffer;

   type Driver_State is limited private;
   type Driver_Access is access Driver_State;

   procedure Initialize
     (Drv : out Driver_Access;
      Cfg : HTTP2_Webserver.Config.Runtime_Config);

   --  Override the DNS nameserver loaded from /etc/resolv.conf (for tests).
   procedure Set_DNS_Server
     (Drv        : Driver_Access;
      Nameserver : DNS_Resolver.Types.IPv4_Address;
      Port       : Positive := 53);

   --  Override full nameserver list and search domains (for tests).
   procedure Set_DNS_Config
     (Drv            : Driver_Access;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List);

   function Is_Enabled (Drv : Driver_Access) return Boolean;

   function Readiness
     (Drv           : Driver_Access;
      Shutting_Down : Boolean;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return HTTP2_Router.Health.Readiness_State;

   function In_Flight_Count (Drv : Driver_Access) return Natural;

   procedure Submit_Query
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Wire_Req   : PG_Wire.Types.Octet_Array;
      Req_Len    : Natural;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0);

   procedure Submit_Tx_Begin
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0;
      Tx_Opts    : PG_Pooler.Transaction.Tx_Options :=
        PG_Pooler.Transaction.Default_Tx_Options);

   procedure Submit_Tx_Query
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Wire_Req   : PG_Wire.Types.Octet_Array;
      Req_Len    : Natural;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0);

   procedure Submit_Tx_Commit
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0);

   procedure Submit_Tx_Rollback
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0);

   procedure Abort_Tx_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID);

   procedure Cancel_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID);

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive);

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply);

   --  Zero-copy peek + consume for the server event loop hot path.
   procedure Peek_Completed_Reply
     (Drv      : Driver_Access;
      Found    : out Boolean;
      Reply    : out Completed_Reply_Access;
      Resp_Buf : out PG_Bytes_Access);

   procedure Consume_Completed_Reply (Drv : Driver_Access);

   procedure Append_Poll_FDs
     (Drv     : Driver_Access;
      FDs     : in out POSIX.Poll_FD_Array;
      Count   : in out Natural;
      Map_Idx : in out HTTP2.Types.Octet_Array;
      First   : out Natural;
      Last    : out Natural);

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array);

   procedure Maintain_Connections (Drv : Driver_Access);

   procedure Check_Timeouts (Drv : Driver_Access);

   procedure Begin_Shutdown (Drv : Driver_Access);

   procedure Shutdown_And_Close_All (Drv : Driver_Access);

   function Next_Reconnect_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer;

private
   subtype Backend_Slot_State is
     HTTP2_Webserver.PG_Logic.Backend_Slot_State;
   use all type HTTP2_Webserver.PG_Logic.Backend_Slot_State;

   subtype Cancel_Slot_State is
     HTTP2_Webserver.PG_Logic.Cancel_Slot_State;
   use all type HTTP2_Webserver.PG_Logic.Cancel_Slot_State;

   Max_PG_Buf : constant Positive := HTTP2_Webserver.PG_Core.Max_PG_Buf;

   PG_DNS_UDP_Map_Base : constant Positive := 100;
   PG_DNS_TCP_A_Tag    : constant Positive := 110;
   PG_DNS_TCP_AAAA_Tag : constant Positive := 111;
   PG_Cancel_Map_Base  : constant Positive := 120;

   type Cancel_Slot is record
      State       : Cancel_Slot_State := Cancel_Unused;
      FD          : POSIX.FD_Type     := POSIX.Invalid_FD;
      Packet      : HTTP2_Webserver.PG_Logic.Cancel_Packet_Buffer :=
        [others => 0];
      Packet_Len  : Natural           := 0;
      Sent        : Natural           := 0;
      Deadline_Ms : Interfaces.Unsigned_64 := 0;
   end record;

   type Cancel_Array is
     array (HTTP2_Webserver.PG_Core.Backend_Index) of Cancel_Slot;

   type DNS_TCP_FD_Array is
     array (DNS_Resolver.Types.Query_Type) of POSIX.FD_Type;

   type DNS_UDP_FD_Array is
     array (HTTP2_Webserver.DNS_Local.Nameserver_Index) of POSIX.FD_Type;

   type Backend_IO_Slot is record
      FD           : POSIX.FD_Type      := POSIX.Invalid_FD;
      Addr_Idx     : Positive           := 1;
      Reconnect_At : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
   end record;

   type Backend_IO_Array is
     array (HTTP2_Webserver.PG_Core.Backend_Index) of Backend_IO_Slot;

   type Driver_State is limited record
      Cfg            : HTTP2_Webserver.Config.Runtime_Config;
      Enabled        : Boolean := False;
      Shutting_Down  : Boolean := False;
      Core           : HTTP2_Webserver.PG_Core.PG_Core_State;
      Backend_IO     : Backend_IO_Array;
      Cancels        : Cancel_Array;
      PG_Addrs       : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      PG_Addrs_Exp_S : Interfaces.Integer_64 := 0;
      DNS_State      : DNS_Resolver.Client.Resolver_State;
      DNS_NS_List    : HTTP2_Webserver.DNS_Local.Nameserver_List :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver_List;
      DNS_Search     : HTTP2_Webserver.DNS_Local.Search_Domain_List :=
        HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List;
      DNS_UDP_FDs    : DNS_UDP_FD_Array := [others => POSIX.Invalid_FD];
      DNS_TCP_FDs    : DNS_TCP_FD_Array := [others => POSIX.Invalid_FD];
      DNS_Next_ID    : Interfaces.Unsigned_16 := 16#2000#;
      DNS_Job        : HTTP2_Webserver.DNS_Coordinator.DNS_Job_Core;
   end record;
end HTTP2_Webserver.PG_Driver;
