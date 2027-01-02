--  SPARK Gold non-blocking dual-stack outbound HTTP/1.1 & HTTP/2 socket
--  driver integrated into HTTP2_Webserver's single-threaded poll(2) event
--  loop, with monotonic TTL_Cache DNS caching, non-blocking RFC 1035 DNS,
--  TLS_Client (ALPN) support, and HTTP/2 connection multiplexing over the
--  SPARK-contracted HTTP2_Webserver.POSIX and TLS_Client.Shim boundaries.

with Interfaces;
with DNS_Resolver.Types;
with DNS_Resolver.Client;
with HTTP2.Types;
with HTTP_Client.Types;
with HTTP_Client.Session;
with TLS_Client.Types;
with TLS_Client.Shim;
with TLS_Client.Session;
with TTL_Cache.Table;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.DNS_Coordinator;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.HTTP_Client_Logic;
with HTTP2_Webserver.H2_Pool_Machine;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_64;

   subtype Request_Tag_Type is
     HTTP2_Webserver.H2_Pool_Machine.Request_Tag_Type;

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

   subtype Completed_HTTP_Reply_Meta is
     HTTP2_Webserver.H2_Pool_Machine.Completed_HTTP_Reply_Meta;

   subtype Outbound_Body_Buffer is
     HTTP2_Webserver.H2_Pool_Machine.Outbound_Body_Buffer;

   type Driver_State is limited private;
   type Driver_Access is access Driver_State;

   function Driver_Valid (Drv : access constant Driver_State) return Boolean
     with Ghost;

   function Has_Completed_Reply_Bytes
     (Drv : access constant Driver_State) return Boolean;

   procedure Initialize
     (Drv             : out Driver_Access;
      DNS_TTL_Seconds : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S)
     with Global => (In_Out => POSIX.OS_Runtime),
          Post   => Driver_Valid (Drv);

   --  Override the DNS nameserver loaded from /etc/resolv.conf (for tests).
   procedure Set_DNS_Server
     (Drv        : Driver_Access;
      Nameserver : DNS_Resolver.Types.IPv4_Address;
      Port       : Positive := 53)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   --  Override full nameserver list and search domains (for tests).
   procedure Set_DNS_Config
     (Drv            : Driver_Access;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => HTTP2_Webserver.DNS_Local.Search_Domains_Valid
                      (Search_Domains)
                    and then (Drv = null or else Driver_Valid (Drv)),
          Post   => Drv = null or else Driver_Valid (Drv);

   function In_Flight_Count
     (Drv : access constant Driver_State) return Natural
     with Global => null;

   function DNS_Cache_Count
     (Drv : access constant Driver_State) return Natural
     with Global => null;

   function H2_Pool_Active_Count
     (Drv : access constant Driver_State) return Natural
     with Global => null;

   function H2_Pool_Reuse_Count
     (Drv : access constant Driver_State) return Natural
     with Global => null;

   function Idle_Pool_Count
     (Drv : access constant Driver_State) return Natural
     with Global => null;

   procedure Submit_Request
     (Drv               : Driver_Access;
      HTTP_Conn         : Positive;
      Stream_ID         : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag       : Request_Tag_Type;
      Head_Only         : Boolean;
      Req               : HTTP_Client.Types.Request_Spec;
      Req_Body          : HTTP2.Types.Octet_Array;
      Req_Body_Len      : Natural;
      Proto_Pref        : HTTP2_Webserver.Workflow.Outbound_Protocol_Pref :=
        HTTP2_Webserver.Workflow.Prefer_Auto_ALPN;
      Timeout_Ms        : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      CA_File           : String := "";
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context :=
        HTTP2_Webserver.Traceparent.Empty_Trace_Context;
      Accepted          : out Boolean;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate :=
        HTTP2_Webserver.Traceparent.Empty_Tracestate)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => (Drv = null or else Driver_Valid (Drv))
                    and then Req_Body_Len <= Req_Body'Length,
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Cancel_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply)
     with Global => null,
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   --  Zero-copy SPARK 2022 observer peek + consume for the server hot path.
   procedure Peek_Completed_Reply_Meta
     (Drv       : access constant Driver_State;
      Found     : out Boolean;
      Reply     : out Completed_HTTP_Reply_Meta;
      Has_Bytes : out Boolean)
     with Global => null,
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => (if Has_Bytes then
                       Found and then Has_Completed_Reply_Bytes (Drv));

   function Peek_Completed_Reply_Bytes
     (Drv : access constant Driver_State)
      return access constant Outbound_Body_Buffer
     with Global => null,
          Pre    => Drv /= null;

   procedure Consume_Completed_Reply (Drv : Driver_Access)
     with Global => null,
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Append_Poll_FDs
     (Drv     : access constant Driver_State;
      FDs     : in out POSIX.Poll_FD_Array;
      Count   : in out Natural;
      Map_Idx : in out HTTP2.Types.Octet_Array;
      First   : out Natural;
      Last    : out Natural)
     with Global => null,
          Pre    => (Drv = null or else Driver_Valid (Drv))
                    and then Count <= FDs'Length
                    and then FDs'Length = Map_Idx'Length
                    and then Count < Natural'Last,
          Post   => Count <= FDs'Length
                    and then First = Count'Old + 1
                    and then Last = Count;

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => (Drv = null or else Driver_Valid (Drv))
                    and then FDs'Length = Map'Length
                    and then (Last < First
                              or else (First >= 1
                                       and then Last <= FDs'Length)),
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Check_Timeouts (Drv : Driver_Access)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   function Next_Timeout_Ms
     (Drv        : access constant Driver_State;
      Default_Ms : Integer) return Integer
     with Volatile_Function,
          Global => (Input => POSIX.Monotonic_Clock),
          Pre    => Drv = null or else Driver_Valid (Drv);

   procedure Shutdown_And_Close_All (Drv : Driver_Access)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Drv = null or else Driver_Valid (Drv),
          Post   => Drv = null or else Driver_Valid (Drv);

   procedure Free (Drv : in out Driver_Access)
     with Global => null,
          Post   => Drv = null;

private
   package DNS_Cache_Table is new TTL_Cache.Table
     (Value_Type  => HTTP2_Webserver.POSIX.DNS_Address_List,
      Empty_Value => HTTP2_Webserver.POSIX.Empty_DNS_List,
      Max_Entries => HTTP2_Webserver.Config.Max_Outbound_DNS_Entries);

   subtype Slot_State is HTTP2_Webserver.HTTP_Client_Logic.Outbound_Slot_State;
   use all type HTTP2_Webserver.HTTP_Client_Logic.Outbound_Slot_State;

   Max_Slots             : constant Positive :=
     HTTP2_Webserver.H2_Pool_Machine.Max_Slots;
   Max_Body_Pool_Slots   : constant Positive :=
     HTTP2_Webserver.H2_Pool_Machine.Max_Body_Pool_Slots;
   Max_Reply_Cap         : constant Positive :=
     HTTP2_Webserver.H2_Pool_Machine.Max_Reply_Cap;
   Max_CA_Len            : constant Positive :=
     HTTP2_Webserver.H2_Pool_Machine.Max_CA_Len;
   Max_Idle_Pool         : constant Positive := 8;
   Max_H2_Pool           : constant Positive :=
     HTTP2_Webserver.H2_Pool_Machine.Max_H2_Pool;
   H2_Map_Base           : constant Positive := 128;
   DNS_TCP_A_Map_Base    : constant Positive := 160;
   DNS_TCP_AAAA_Map_Base : constant Positive := 180;
   DNS_UDP_Map_Base      : constant Positive := 240;
   Idle_TTL_S            : constant Interfaces.Integer_64 :=
     HTTP2_Webserver.H2_Pool_Machine.Idle_TTL_S;

   subtype Slot_Index is Positive range 1 .. Max_Slots;
   subtype H2_Pool_Index is HTTP2_Webserver.H2_Pool_Machine.H2_Pool_Index;
   subtype Body_Pool_Index is
     HTTP2_Webserver.H2_Pool_Machine.Body_Pool_Index;
   subtype Body_Pool_Slot_ID is
     HTTP2_Webserver.H2_Pool_Machine.Body_Pool_Slot_ID;
   subtype Body_Pool_Array is
     HTTP2_Webserver.H2_Pool_Machine.Body_Pool_Array;
   subtype Queued_HTTP_Reply is
     HTTP2_Webserver.H2_Pool_Machine.Queued_HTTP_Reply;
   subtype CA_Len_Type is HTTP2_Webserver.H2_Pool_Machine.CA_Len_Type;
   subtype Outbound_Body_Len_Type is
     HTTP2_Webserver.H2_Pool_Machine.Outbound_Body_Len_Type;
   subtype Tx_Len_Type is
     Natural range 0 .. HTTP_Client.Session.Min_Out_Buffer_Size;
   subtype Addr_Cursor_Type is
     Positive range 1 .. POSIX.Max_DNS_Endpoints + 1;

   type DNS_TCP_FD_Array is
     array (DNS_Resolver.Types.Query_Type) of POSIX.FD_Type;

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
      CA_Len    : CA_Len_Type                    := 0;
      Last_Used : Interfaces.Integer_64          := 0;
   end record;

   type Idle_Conn_Array is array (1 .. Max_Idle_Pool) of Idle_Conn_Entry;

   subtype H2_Conn_State is HTTP2_Webserver.HTTP_Client_Logic.H2_Conn_State;
   use all type HTTP2_Webserver.HTTP_Client_Logic.H2_Conn_State;

   type H2_Conn_Slot is record
      Core           : HTTP2_Webserver.H2_Pool_Machine.H2_Conn_Core;
      Addrs          : HTTP2_Webserver.POSIX.DNS_Address_List :=
        HTTP2_Webserver.POSIX.Empty_DNS_List;
      Addr_Idx       : Addr_Cursor_Type               := 1;
      FD             : POSIX.FD_Type                  := POSIX.Invalid_FD;
      TLS_Sess       : TLS_Client.Session.Client_Session;
      TLS_Want_Read  : Boolean                        := False;
      TLS_Want_Write : Boolean                        := False;
   end record;

   type H2_Conn_Array is array (H2_Pool_Index) of H2_Conn_Slot;

   type Outbound_Slot is record
      State            : Slot_State := Slot_Unused;
      HTTP_Conn        : Positive := 1;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Request_Tag      : Request_Tag_Type := 0;
      Head_Only        : Boolean := False;
      Addrs            : HTTP2_Webserver.POSIX.DNS_Address_List :=
        HTTP2_Webserver.POSIX.Empty_DNS_List;
      Addr_Idx         : Addr_Cursor_Type := 1;
      FD               : POSIX.FD_Type := POSIX.Invalid_FD;
      Use_TLS          : Boolean := False;
      TLS_Sess         : TLS_Client.Session.Client_Session;
      TLS_Want_Read    : Boolean := False;
      TLS_Want_Write   : Boolean := False;
      Req              : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Req_Body_Idx     : Body_Pool_Index := 0;
      Req_Body_Len     : Outbound_Body_Len_Type := 0;
      Proto_Pref       : HTTP2_Webserver.Workflow.Outbound_Protocol_Pref :=
        HTTP2_Webserver.Workflow.Prefer_Auto_ALPN;
      CA_File          : String (1 .. Max_CA_Len) := [others => ' '];
      CA_Len           : CA_Len_Type := 0;
      Exch             : HTTP_Client.Session.Client_Exchange;
      Tx_Buf           : HTTP2.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size) := [others => 0];
      Tx_Len           : Tx_Len_Type := 0;
      Tx_Sent          : Tx_Len_Type := 0;
      Resp_Body_Idx    : Body_Pool_Index := 0;
      Resp_Body_Len    : Outbound_Body_Len_Type := 0;
      Actual_Proto     : HTTP_Client.Types.Protocol_Version :=
        HTTP_Client.Types.Proto_HTTP_1_1;
      Reused_Idle_Conn : Boolean := False;
      Deadline_Ms      : Interfaces.Unsigned_64 :=
        Interfaces.Unsigned_64'Last;
      Timeout_Ms       : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      Use_H2_After_DNS : Boolean := False;
      DNS_Job          : HTTP2_Webserver.DNS_Coordinator.DNS_Job_Core;
      DNS_TCP_FDs      : DNS_TCP_FD_Array := [others => POSIX.Invalid_FD];
   end record;

   type Outbound_Slot_Array is array (Slot_Index) of Outbound_Slot;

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
      Reply_Q      : HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_State;
   end record;

   use type TLS_Client.Types.Session_State;

   function Idle_Entry_Valid (E : Idle_Conn_Entry) return Boolean is
     (TLS_Client.Session.Valid_Session (E.TLS_Sess)
      and then (if E.Occupied and then E.Use_TLS then
                  TLS_Client.Session.State (E.TLS_Sess) =
                    TLS_Client.Types.State_Established))
     with Ghost;

   function H2_Slot_Valid (H : H2_Conn_Slot) return Boolean is
     (HTTP2_Webserver.H2_Pool_Machine.Core_Well_Formed (H.Core)
      and then TLS_Client.Session.Valid_Session (H.TLS_Sess)
      and then (if H.Core.State = H2C_TLS_Handshaking then H.Core.Use_TLS)
      and then (if not H.Core.Use_TLS then
                  TLS_Client.Session.State (H.TLS_Sess) =
                    TLS_Client.Types.State_Closed
                elsif H.Core.State = H2C_TLS_Handshaking then
                  TLS_Client.Session.State (H.TLS_Sess) =
                    TLS_Client.Types.State_Handshaking
                elsif H.Core.State in H2C_Open | H2C_Draining then
                  TLS_Client.Session.State (H.TLS_Sess) =
                    TLS_Client.Types.State_Established
                else
                  TLS_Client.Session.State (H.TLS_Sess) =
                    TLS_Client.Types.State_Closed))
     with Ghost;

   function Outbound_Slot_Valid (S : Outbound_Slot) return Boolean is
     (S.Tx_Sent <= S.Tx_Len
      and then TLS_Client.Session.Valid_Session (S.TLS_Sess)
      and then HTTP_Client.Session.Exchange_Valid (S.Exch)
      and then (if S.State = Slot_TLS_Handshaking then S.Use_TLS)
      and then (if not S.Use_TLS then
                  TLS_Client.Session.State (S.TLS_Sess) =
                    TLS_Client.Types.State_Closed
                elsif S.State = Slot_TLS_Handshaking then
                  TLS_Client.Session.State (S.TLS_Sess) =
                    TLS_Client.Types.State_Handshaking
                elsif S.State = Slot_Exchanging then
                  TLS_Client.Session.State (S.TLS_Sess) =
                    TLS_Client.Types.State_Established
                else
                  TLS_Client.Session.State (S.TLS_Sess) =
                    TLS_Client.Types.State_Closed))
     with Ghost;

   function State_Valid (S : Driver_State) return Boolean is
     (DNS_Cache_Table.Table_Invariant (S.DNS_Cache)
      and then DNS_Resolver.Client.Slots_Well_Formed (S.DNS_State)
      and then HTTP2_Webserver.DNS_Local.Search_Domains_Valid (S.DNS_Search)
      and then HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_Valid (S.Reply_Q)
      and then (for all I in S.Idle_Pool'Range =>
                  Idle_Entry_Valid (S.Idle_Pool (I)))
      and then (for all I in S.H2_Pool'Range =>
                  H2_Slot_Valid (S.H2_Pool (I)))
      and then (for all I in S.Slots'Range =>
                  Outbound_Slot_Valid (S.Slots (I))))
     with Ghost;

   function State_Valid_Except_Slot
     (S    : Driver_State;
      Skip : Slot_Index) return Boolean is
     (DNS_Cache_Table.Table_Invariant (S.DNS_Cache)
      and then DNS_Resolver.Client.Slots_Well_Formed (S.DNS_State)
      and then HTTP2_Webserver.DNS_Local.Search_Domains_Valid (S.DNS_Search)
      and then HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_Valid (S.Reply_Q)
      and then (for all I in S.Idle_Pool'Range =>
                  Idle_Entry_Valid (S.Idle_Pool (I)))
      and then (for all I in S.H2_Pool'Range =>
                  H2_Slot_Valid (S.H2_Pool (I)))
      and then (for all I in S.Slots'Range =>
                  (if I /= Skip then Outbound_Slot_Valid (S.Slots (I))))
      and then S.Slots (Skip).Tx_Sent <= S.Slots (Skip).Tx_Len
      and then TLS_Client.Session.Valid_Session (S.Slots (Skip).TLS_Sess)
      and then HTTP_Client.Session.Exchange_Valid (S.Slots (Skip).Exch))
     with Ghost;

   function State_Valid_Except_H2
     (S    : Driver_State;
      Skip : H2_Pool_Index) return Boolean is
     (DNS_Cache_Table.Table_Invariant (S.DNS_Cache)
      and then DNS_Resolver.Client.Slots_Well_Formed (S.DNS_State)
      and then HTTP2_Webserver.DNS_Local.Search_Domains_Valid (S.DNS_Search)
      and then HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_Valid (S.Reply_Q)
      and then (for all I in S.Idle_Pool'Range =>
                  Idle_Entry_Valid (S.Idle_Pool (I)))
      and then (for all I in S.H2_Pool'Range =>
                  (if I /= Skip then H2_Slot_Valid (S.H2_Pool (I))))
      and then HTTP2_Webserver.H2_Pool_Machine.Core_Well_Formed
                 (S.H2_Pool (Skip).Core)
      and then TLS_Client.Session.Valid_Session (S.H2_Pool (Skip).TLS_Sess)
      and then (for all I in S.Slots'Range =>
                  Outbound_Slot_Valid (S.Slots (I))))
     with Ghost;

   function Driver_Valid (Drv : access constant Driver_State) return Boolean is
     (Drv /= null and then State_Valid (Drv.all));

   function Has_Completed_Reply_Bytes
     (Drv : access constant Driver_State) return Boolean is
     (Drv /= null
      and then Drv.Reply_Q.Count > 0
      and then Drv.Reply_Q.Head in 1 .. Max_Reply_Cap
      and then Drv.Reply_Q.Replies (Drv.Reply_Q.Head).Resp_Body_Idx > 0);

end HTTP2_Webserver.HTTP_Client_Driver;
