--  Non-blocking dual-stack outbound HTTP/1.1 & HTTP/2 socket driver integrated
--  into HTTP2_Webserver's single-threaded poll(2) event loop, with monotonic
--  TTL_Cache DNS caching (bounded IPv4+IPv6 endpoint list) and TLS_Client
--  (ALPN) support. Strictly isolated at the I/O boundary (SPARK_Mode => Off).

with Ada.Real_Time;
with Interfaces;
with DNS_Resolver.Types;
with DNS_Resolver.Client;
with HTTP2.Types;
with HTTP2.Connection;
with HTTP_Client.Types;
with HTTP_Client.Session;
with TLS_Client.Types;
with TLS_Client.Session;
with TTL_Cache.Table;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => Off
is
   subtype Request_Tag_Type is Interfaces.Unsigned_32;

   type Completed_HTTP_Reply is record
      HTTP_Conn     : Positive                            := 1;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Request_Tag   : Request_Tag_Type                    := 0;
      Head_Only     : Boolean                             := False;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Resp_Body     : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes) :=
        [others => 0];
      Resp_Body_Len : Natural                             := 0;
   end record;

   type Completed_HTTP_Reply_Meta is record
      HTTP_Conn     : Positive                            := 1;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Request_Tag   : Request_Tag_Type                    := 0;
      Head_Only     : Boolean                             := False;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Resp_Body_Len : Natural                             := 0;
   end record;

   subtype Outbound_Body_Buffer is HTTP2.Types.Octet_Array
     (1 .. HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes);

   type Completed_HTTP_Reply_Access is
     access constant Completed_HTTP_Reply_Meta;
   type Body_Bytes_Access is access constant Outbound_Body_Buffer;

   type Driver_State is limited private;
   type Driver_Access is access Driver_State;

   procedure Initialize
     (Drv             : out Driver_Access;
      DNS_TTL_Seconds : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S);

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

   function In_Flight_Count (Drv : Driver_Access) return Natural;

   function DNS_Cache_Count (Drv : Driver_Access) return Natural;

   function H2_Pool_Active_Count (Drv : Driver_Access) return Natural;

   function H2_Pool_Reuse_Count (Drv : Driver_Access) return Natural;

   function Idle_Pool_Count (Drv : Driver_Access) return Natural;

   procedure Submit_Request
     (Drv          : Driver_Access;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Req          : HTTP_Client.Types.Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Natural;
      Proto_Pref   : HTTP2_Webserver.Workflow.Outbound_Protocol_Pref :=
        HTTP2_Webserver.Workflow.Prefer_Auto_ALPN;
      Timeout_Ms   : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      CA_File      : String := "";
      Parent_Trace : HTTP2_Webserver.Traceparent.Trace_Context :=
        HTTP2_Webserver.Traceparent.Empty_Trace_Context;
      Accepted     : out Boolean);

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive);

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply);

   --  Zero-copy peek + consume for the server event loop hot path.
   procedure Peek_Completed_Reply
     (Drv      : Driver_Access;
      Found    : out Boolean;
      Reply    : out Completed_HTTP_Reply_Access;
      Body_Buf : out Body_Bytes_Access);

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

   procedure Check_Timeouts (Drv : Driver_Access);

   procedure Shutdown_And_Close_All (Drv : Driver_Access);

private
   package DNS_Cache_Table is new TTL_Cache.Table
     (Value_Type  => HTTP2_Webserver.POSIX.DNS_Address_List,
      Empty_Value => HTTP2_Webserver.POSIX.Empty_DNS_List,
      Max_Entries => HTTP2_Webserver.Config.Max_Outbound_DNS_Entries);

   type Slot_State is
     (Slot_Unused,
      Slot_Resolving_DNS,
      Slot_Connecting,
      Slot_TLS_Handshaking,
      Slot_Exchanging);

   Max_Slots             : constant Positive :=
     HTTP2_Webserver.Config.Max_Outbound_HTTP_Requests;
   Max_Body_Pool_Slots   : constant Positive := Max_Slots + 8;
   Max_Reply_Cap         : constant Positive := Max_Slots * 4;
   Max_CA_Len            : constant Positive :=
     TLS_Client.Types.Max_CA_Path_Length;
   Max_Idle_Pool         : constant Positive := 8;
   Max_H2_Pool           : constant Positive := 8;
   Max_H2_Streams        : constant Positive := 8;
   H2_Map_Base           : constant Positive := 128;
   DNS_TCP_A_Map_Base    : constant Positive := 160;
   DNS_TCP_AAAA_Map_Base : constant Positive := 180;
   DNS_UDP_Map_Base      : constant Positive := 240;
   Idle_TTL_S            : constant Interfaces.Integer_64 := 30;

   subtype Body_Pool_Index is Natural range 0 .. Max_Body_Pool_Slots;
   subtype Body_Pool_Slot_ID is Positive range 1 .. Max_Body_Pool_Slots;

   type Body_Pool_Entry is record
      In_Use : Boolean := False;
      Data   : aliased Outbound_Body_Buffer := [others => 0];
   end record;

   type Body_Pool_Array is array (Body_Pool_Slot_ID) of Body_Pool_Entry;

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

   type Idle_Conn_Entry is record
      Occupied  : Boolean                        := False;
      FD        : POSIX.FD_Type                  := POSIX.Invalid_FD;
      Use_TLS   : Boolean                        := False;
      TLS_Sess  : TLS_Client.Session.Client_Session;
      Host      : HTTP_Client.Types.Bounded_Host :=
        HTTP_Client.Types.Empty_Host;
      Port      : HTTP_Client.Types.Port_Number  := 80;
      CA_File   : String (1 .. Max_CA_Len)       := [others => ' '];
      CA_Len    : Natural                        := 0;
      Last_Used : Interfaces.Integer_64          := 0;
   end record;

   type Idle_Conn_Array is array (1 .. Max_Idle_Pool) of Idle_Conn_Entry;

   type H2_Conn_State is
     (H2C_Unused,
      H2C_Connecting,
      H2C_TLS_Handshaking,
      H2C_Open,
      H2C_Draining);

   type H2_Stream_Entry is record
      Active        : Boolean                        := False;
      Queued        : Boolean                        := False;
      H2_Stream     : HTTP2.Types.Non_Zero_Stream_ID := 1;
      HTTP_Conn     : Positive                       := 1;
      Req_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Request_Tag   : Request_Tag_Type               := 0;
      Head_Only     : Boolean                        := False;
      Reused_Conn   : Boolean                        := False;
      Got_Headers   : Boolean                        := False;
      Interim_Count : Natural                        := 0;
      Req           : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Req_Body_Idx  : Body_Pool_Index                := 0;
      Req_Body_Len  : Natural                        := 0;
      Resp_Head     : HTTP_Client.Types.Response_Head :=
        HTTP_Client.Types.Empty_Response_Head;
      Resp_Body_Idx : Body_Pool_Index                := 0;
      Resp_Body_Len : Natural                        := 0;
      Deadline      : Ada.Real_Time.Time             :=
        Ada.Real_Time.Time_Last;
   end record;

   type H2_Stream_Array is array (1 .. Max_H2_Streams) of H2_Stream_Entry;

   type H2_Conn_Slot is record
      State          : H2_Conn_State                  := H2C_Unused;
      Host           : HTTP_Client.Types.Bounded_Host :=
        HTTP_Client.Types.Empty_Host;
      Port           : HTTP_Client.Types.Port_Number  := 80;
      Use_TLS        : Boolean                        := False;
      CA_File        : String (1 .. Max_CA_Len)       := [others => ' '];
      CA_Len         : Natural                        := 0;
      Addrs          : HTTP2_Webserver.POSIX.DNS_Address_List :=
        HTTP2_Webserver.POSIX.Empty_DNS_List;
      Addr_Idx       : Positive                       := 1;
      FD             : POSIX.FD_Type                  := POSIX.Invalid_FD;
      TLS_Sess       : TLS_Client.Session.Client_Session;
      TLS_Want_Read  : Boolean                        := False;
      TLS_Want_Write : Boolean                        := False;
      Conn           : HTTP2.Connection.Connection;
      Next_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Last_Used      : Interfaces.Integer_64          := 0;
      Rx_Buf         : HTTP2.Types.Octet_Array (1 .. 32_768) := [others => 0];
      Rx_Len         : Natural                        := 0;
      Tx_Buf         : HTTP2.Types.Octet_Array (1 .. 65_536) := [others => 0];
      Tx_Len         : Natural                        := 0;
      Tx_Sent        : Natural                        := 0;
      Streams        : H2_Stream_Array;
   end record;

   type H2_Conn_Array is array (1 .. Max_H2_Pool) of H2_Conn_Slot;

   type Outbound_Slot is record
      State          : Slot_State := Slot_Unused;
      HTTP_Conn      : Positive := 1;
      Stream_ID      : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Request_Tag    : Request_Tag_Type := 0;
      Head_Only      : Boolean := False;
      Addrs          : HTTP2_Webserver.POSIX.DNS_Address_List :=
        HTTP2_Webserver.POSIX.Empty_DNS_List;
      Addr_Idx       : Positive := 1;
      FD             : POSIX.FD_Type := POSIX.Invalid_FD;
      Use_TLS        : Boolean := False;
      TLS_Sess       : TLS_Client.Session.Client_Session;
      TLS_Want_Read  : Boolean := False;
      TLS_Want_Write : Boolean := False;
      Req              : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Req_Body_Idx     : Body_Pool_Index := 0;
      Req_Body_Len     : Natural := 0;
      Proto_Pref       : HTTP2_Webserver.Workflow.Outbound_Protocol_Pref :=
        HTTP2_Webserver.Workflow.Prefer_Auto_ALPN;
      CA_File          : String (1 .. Max_CA_Len) := [others => ' '];
      CA_Len           : Natural := 0;
      Exch             : HTTP_Client.Session.Client_Exchange;
      Tx_Buf           : HTTP2.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size) := [others => 0];
      Tx_Len           : Natural := 0;
      Tx_Sent          : Natural := 0;
      Resp_Body_Idx    : Body_Pool_Index := 0;
      Resp_Body_Len    : Natural := 0;
      Actual_Proto     : HTTP_Client.Types.Protocol_Version :=
        HTTP_Client.Types.Proto_HTTP_1_1;
      Reused_Idle_Conn : Boolean := False;
      Deadline         : Ada.Real_Time.Time := Ada.Real_Time.Time_Last;
      Timeout_Ms       : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      Use_H2_After_DNS : Boolean := False;
      DNS_Cands        : HTTP2_Webserver.DNS_Local.Candidate_Name_List :=
        HTTP2_Webserver.DNS_Local.Empty_Candidate_List;
      DNS_Cand_Idx     : HTTP2_Webserver.DNS_Local.Candidate_Index := 1;
      DNS_NS_Idx       : HTTP2_Webserver.DNS_Local.Nameserver_Index := 1;
      DNS_Sub          : DNS_Sub_Array;
   end record;

   type Queued_HTTP_Reply is record
      Meta          : aliased Completed_HTTP_Reply_Meta;
      Resp_Body_Idx : Body_Pool_Index := 0;
   end record;

   type Outbound_Slot_Array is array (1 .. Max_Slots) of Outbound_Slot;
   type Reply_Queue_Array is array (1 .. Max_Reply_Cap) of Queued_HTTP_Reply;

   type Driver_State is limited record
      DNS_TTL_S    : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S;
      DNS_Cache    : DNS_Cache_Table.Cache_Table;
      DNS_State    : DNS_Resolver.Client.Resolver_State;
      DNS_UDP_FDs  : DNS_UDP_FD_Array := [others => POSIX.Invalid_FD];
      DNS_NS_List  : HTTP2_Webserver.DNS_Local.Nameserver_List :=
        HTTP2_Webserver.DNS_Local.Empty_Nameserver_List;
      DNS_Search   : HTTP2_Webserver.DNS_Local.Search_Domain_List :=
        HTTP2_Webserver.DNS_Local.Empty_Search_Domain_List;
      DNS_Next_ID  : Interfaces.Unsigned_16 := 16#1000#;
      Body_Pool    : Body_Pool_Array;
      Slots        : Outbound_Slot_Array;
      Idle_Pool    : Idle_Conn_Array;
      H2_Pool      : H2_Conn_Array;
      H2_Reuse_Cnt : Natural  := 0;
      Replies      : Reply_Queue_Array;
      Reply_Head   : Positive := 1;
      Reply_Count  : Natural  := 0;
   end record;

end HTTP2_Webserver.HTTP_Client_Driver;
