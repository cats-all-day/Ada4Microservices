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
with PG_Wire.Auth;
with PG_Wire.Session;
with PG_Pooler.Types;
with PG_Pooler.Pool;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.PG_Driver
  with SPARK_Mode => Off
is
   subtype Query_Tag_Type is Interfaces.Unsigned_32;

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

   type Completed_Reply_Meta is record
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
      Resp_Len       : Natural                             := 0;
   end record;

   subtype DB_Resp_Buffer is PG_Wire.Types.Octet_Array
     (1 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes);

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
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean);

   procedure Submit_Tx_Begin
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Submit_Tx_Query
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean);

   procedure Submit_Tx_Commit
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Submit_Tx_Rollback
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Abort_Tx_For_Stream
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

   procedure Begin_Shutdown (Drv : Driver_Access);

   procedure Shutdown_And_Close_All (Drv : Driver_Access);

   function Next_Reconnect_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer;

private
   type Backend_Slot_State is
     (Slot_Disconnected,
      Slot_Resolving_DNS,
      Slot_Connecting,
      Slot_Authenticating,
      Slot_Ready);

   Max_PG_Buf             : constant := 32_768;
   Max_DB_Resp_Pool_Slots : constant Positive :=
     HTTP2_Webserver.Config.Max_PG_Servers + 4;
   Max_Reply_Cap          : constant :=
     HTTP2_Webserver.Config.Max_PG_Clients * 2;

   PG_DNS_UDP_Map_Base : constant Positive := 100;
   PG_DNS_TCP_A_Tag    : constant Positive := 110;
   PG_DNS_TCP_AAAA_Tag : constant Positive := 111;

   subtype DB_Resp_Pool_Index is Natural range 0 .. Max_DB_Resp_Pool_Slots;
   subtype DB_Resp_Pool_Slot_ID is Positive range 1 .. Max_DB_Resp_Pool_Slots;

   type DB_Resp_Pool_Entry is record
      In_Use : Boolean := False;
      Data   : aliased DB_Resp_Buffer := [others => 0];
   end record;

   type DB_Resp_Pool_Array is
     array (DB_Resp_Pool_Slot_ID) of DB_Resp_Pool_Entry;

   type DNS_Sub_State is (Sub_Idle, Sub_In_Flight, Sub_Done, Sub_Failed);

   type DNS_Sub_Query is record
      State          : DNS_Sub_State := Sub_Idle;
      Handle         : DNS_Resolver.Client.Slot_Index := 1;
      TCP_FD         : POSIX.FD_Type := POSIX.Invalid_FD;
      TCP_Connecting : Boolean := False;
      TCP_Buf        : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size) := [others => 0];
      TCP_Len        : Natural := 0;
      TCP_Sent       : Natural := 0;
      Resp           : DNS_Resolver.Types.Decoded_Response :=
        DNS_Resolver.Types.Empty_Response;
      Fail_Reason    : DNS_Resolver.Client.Failure_Reason :=
        DNS_Resolver.Client.Fail_None;
      Fail_RCode     : DNS_Resolver.Types.RCode_Value := 0;
   end record;

   type DNS_Sub_Array is
     array (DNS_Resolver.Types.Query_Type) of DNS_Sub_Query;

   type DNS_UDP_FD_Array is
     array (HTTP2_Webserver.DNS_Local.Nameserver_Index) of POSIX.FD_Type;

   type Backend_Slot is record
      State        : Backend_Slot_State             := Slot_Disconnected;
      FD           : POSIX.FD_Type                  := POSIX.Invalid_FD;
      Addr_Idx     : Positive                       := 1;
      Reconnect_At : Ada.Real_Time.Time             :=
        Ada.Real_Time.Time_First;
      Wire_Sess    : PG_Wire.Session.Session_State;
      SCRAM        : PG_Wire.Auth.SCRAM_Client_State;
      Pool_Server  : PG_Pooler.Types.Server_Id      := 1;
      Registered   : Boolean                        := False;
      Rx_Buf       : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Rx_Len       : Natural                        := 0;
      Tx_Buf       : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Tx_Len       : Natural                        := 0;
   end record;

   type Backend_Array is
     array (1 .. HTTP2_Webserver.Config.Max_PG_Servers) of Backend_Slot;

   type Query_Slot is record
      Active        : Boolean                        := False;
      Orphaned      : Boolean                        := False;
      Registered    : Boolean                        := False;
      In_Tx         : Boolean                        := False;
      Waiting_Reply : Boolean                        := False;
      PG_Client     : PG_Pooler.Types.Client_Id      := 1;
      HTTP_Conn     : Positive                       := 1;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Query_Tag     : Query_Tag_Type                 := 0;
      Head_Only     : Boolean                        := False;
      Req_Buf       : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Query_Bytes) := [others => 0];
      Req_Len       : Natural                        := 0;
      Req_Offset    : Natural                        := 0;
      Resp_Pool_Idx : DB_Resp_Pool_Index             := 0;
      Resp_Len      : Natural                        := 0;
      Resp_Overflow : Boolean                        := False;
   end record;

   type Query_Array is
     array (1 .. HTTP2_Webserver.Config.Max_PG_Clients) of Query_Slot;

   type Queued_Reply is record
      Meta          : aliased Completed_Reply_Meta;
      Resp_Pool_Idx : DB_Resp_Pool_Index := 0;
   end record;

   type Reply_Array is array (1 .. Max_Reply_Cap) of Queued_Reply;

   type Driver_State is limited record
      Cfg             : HTTP2_Webserver.Config.Runtime_Config;
      Enabled         : Boolean := False;
      Shutting_Down   : Boolean := False;
      Pool            : PG_Pooler.Pool.Pool_State;
      Resp_Pool       : DB_Resp_Pool_Array;
      Backends        : Backend_Array;
      Queries         : Query_Array;
      Replies         : Reply_Array;
      Reply_Head      : Positive := 1;
      Reply_Tail      : Positive := 1;
      Reply_Count     : Natural := 0;
      PG_Addrs        : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      PG_Addrs_Exp_S  : Interfaces.Integer_64 := 0;
      DNS_State       : DNS_Resolver.Client.Resolver_State;
      DNS_NS_List     : HTTP2_Webserver.DNS_Local.Nameserver_List :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver_List;
      DNS_Search      : HTTP2_Webserver.DNS_Local.Search_Domain_List :=
        HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List;
      DNS_UDP_FDs     : DNS_UDP_FD_Array := [others => POSIX.Invalid_FD];
      DNS_Next_ID     : Interfaces.Unsigned_16 := 16#2000#;
      DNS_In_Flight   : Boolean := False;
      DNS_Cands       : HTTP2_Webserver.DNS_Local.Candidate_Name_List :=
        HTTP2_Webserver.DNS_Local.Empty_Candidate_List;
      DNS_Cand_Idx    : HTTP2_Webserver.DNS_Local.Candidate_Index := 1;
      DNS_NS_Idx      : HTTP2_Webserver.DNS_Local.Nameserver_Index := 1;
      DNS_Sub         : DNS_Sub_Array;
   end record;
end HTTP2_Webserver.PG_Driver;
