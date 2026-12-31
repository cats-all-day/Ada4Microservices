--  Implementation of HTTP2_Webserver.HTTP_Client_Driver (SPARK_Mode => Off).

with Interfaces.C;
with HTTP2.Frames;
with HTTP2.HPACK;
with HTTP2.Fields;
with HTTP2.Settings;
with PG_Wire.Types;
with TTL_Cache.Types;

package body HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP_Client.Types;
   use HTTP2_Webserver.Workflow;
   use type DNS_Resolver.Types.Address_Kind;
   use type DNS_Resolver.Types.Query_Type;
   use type DNS_Resolver.Client.Start_Status;
   use type DNS_Resolver.Client.Resolver_Action;
   use type DNS_Resolver.Client.Failure_Reason;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Connection.Event_Kind;
   use type TLS_Client.Types.Status_Code;
   use type TLS_Client.Types.Session_State;
   use type TLS_Client.Types.Negotiated_ALPN;
   use type TTL_Cache.Types.Lookup_Status;
   use type POSIX.FD_Type;

   function To_ALPN (P : Outbound_Protocol_Pref)
     return TLS_Client.Types.ALPN_Preference;
   function Same_Host_Port_TLS
     (H1      : Bounded_Host;
      P1      : Port_Number;
      TLS1    : Boolean;
      CA1     : String;
      CA1_Len : Natural;
      H2      : Bounded_Host;
      P2      : Port_Number;
      TLS2    : Boolean;
      CA2     : String;
      CA2_Len : Natural) return Boolean;
   procedure Invalidate_DNS
     (Drv  : Driver_Access;
      Host : Bounded_Host);
   procedure Close_Idle_Entry (E : in out Idle_Conn_Entry);
   procedure Pop_Idle_Conn
     (Drv      : Driver_Access;
      Host     : Bounded_Host;
      Port     : Port_Number;
      Use_TLS  : Boolean;
      CA_File  : String;
      CA_Len   : Natural;
      FD       : out POSIX.FD_Type;
      TLS_Sess : out TLS_Client.Session.Client_Session;
      Found    : out Boolean);
   procedure Park_Idle_Conn
     (Drv      : Driver_Access;
      FD       : in out POSIX.FD_Type;
      Use_TLS  : in out Boolean;
      TLS_Sess : in out TLS_Client.Session.Client_Session;
      Host     : Bounded_Host;
      Port     : Port_Number;
      CA_File  : String;
      CA_Len   : Natural);
   Empty_Body_Buf : constant HTTP2.Types.Octet_Array (1 .. 0) :=
     [others => 0];

   procedure Alloc_Body_Buf
     (Drv : Driver_Access;
      Idx : out Body_Pool_Index);
   procedure Free_Body_Buf
     (Drv : Driver_Access;
      Idx : in out Body_Pool_Index);
   procedure Close_Slot
     (Drv : Driver_Access;
      S   : in out Outbound_Slot);
   procedure Enqueue_Error_Reply_Direct
     (Drv         : Driver_Access;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : Client_Status);
   procedure Release_Slot_DNS
     (Drv : Driver_Access;
      S   : in out Outbound_Slot);
   procedure Ensure_DNS_UDP_Socket
     (Drv    : Driver_Access;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK     : out Boolean);
   procedure Start_Slot_DNS_Attempt
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Started  : out Boolean);
   procedure Begin_Slot_DNS_TCP
     (Drv       : Driver_Access;
      Slot_Idx  : Positive;
      QT        : DNS_Resolver.Types.Query_Type;
      Frame     : DNS_Resolver.Types.Octet_Array;
      Frame_Len : Natural);
   procedure Evaluate_Slot_DNS
     (Drv      : Driver_Access;
      Slot_Idx : Positive);
   procedure Step_DNS_UDP
     (Drv    : Driver_Access;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index);
   procedure Step_DNS_TCP
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      QT       : DNS_Resolver.Types.Query_Type;
      Rev      : Interfaces.C.short);
   procedure Complete_Slot_Error
     (Drv       : Driver_Access;
      Slot_Idx  : Positive;
      Timed_Out : Boolean;
      Err       : Client_Status);
   procedure Complete_Slot_Success
     (Drv      : Driver_Access;
      Slot_Idx : Positive);
   procedure Begin_Protocol_Exchange
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Proto    : Protocol_Version);
   procedure Drive_TLS_Handshake
     (Drv      : Driver_Access;
      Slot_Idx : Positive);
   procedure Start_Connected_Slot
     (Drv      : Driver_Access;
      Slot_Idx : Positive);
   procedure Try_Connect_Next_Endpoint
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Started  : out Boolean);
   procedure Try_Flush_Tx
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Failed   : out Boolean);
   procedure Drive_Exchange_Read
     (Drv      : Driver_Access;
      Slot_Idx : Positive);

   --  Persistent multiplexed HTTP/2 connection pool helpers.
   function H2_Active_Stream_Count (H : H2_Conn_Slot) return Natural;
   procedure H2_Close_Conn_Transport
     (Drv : Driver_Access;
      H   : in out H2_Conn_Slot);
   procedure H2_Complete_Stream_Error
     (Drv       : Driver_Access;
      H_Idx     : Positive;
      S_Idx     : Positive;
      Timed_Out : Boolean;
      Err       : Client_Status);
   procedure H2_Complete_Stream_Success
     (Drv   : Driver_Access;
      H_Idx : Positive;
      S_Idx : Positive);
   procedure H2_Drain_Conn_Outbound
     (H  : in out H2_Conn_Slot;
      OK : out Boolean);
   procedure H2_Fail_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Err   : Client_Status);
   procedure H2_Try_Flush_Tx
     (Drv    : Driver_Access;
      H_Idx  : Positive;
      Failed : out Boolean);
   procedure H2_Queue_Stream_Request
     (Drv   : Driver_Access;
      H_Idx : Positive;
      S_Idx : Positive;
      OK    : out Boolean);
   procedure H2_Enter_Open
     (Drv   : Driver_Access;
      H_Idx : Positive);
   procedure H2_Drive_TLS_Handshake
     (Drv   : Driver_Access;
      H_Idx : Positive);
   procedure H2_Start_Connected
     (Drv   : Driver_Access;
      H_Idx : Positive);
   procedure H2_Try_Connect_Next
     (Drv     : Driver_Access;
      H_Idx   : Positive;
      Started : out Boolean);
   procedure H2_Drive_Read
     (Drv   : Driver_Access;
      H_Idx : Positive);
   procedure H2_Step_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Rev   : Interfaces.C.short);
   procedure H2_Submit_To_Pool
     (Drv          : Driver_Access;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Addrs        : POSIX.DNS_Address_List;
      Req          : Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Natural;
      Req_Body_Idx : in out Body_Pool_Index;
      Timeout_Ms   : Positive;
      CA_File      : String;
      Accepted     : out Boolean);

   function To_ALPN (P : Outbound_Protocol_Pref)
     return TLS_Client.Types.ALPN_Preference
   is
   begin
      case P is
         when Prefer_Auto_ALPN => return TLS_Client.Types.ALPN_H2_Or_HTTP1_1;
         when Force_HTTP_1_1   => return TLS_Client.Types.ALPN_HTTP1_1;
         when Force_HTTP_2     => return TLS_Client.Types.ALPN_H2;
      end case;
   end To_ALPN;

   function Same_Host_Port_TLS
     (H1      : Bounded_Host;
      P1      : Port_Number;
      TLS1    : Boolean;
      CA1     : String;
      CA1_Len : Natural;
      H2      : Bounded_Host;
      P2      : Port_Number;
      TLS2    : Boolean;
      CA2     : String;
      CA2_Len : Natural) return Boolean
   is
   begin
      if P1 /= P2 or else TLS1 /= TLS2 or else H1.Length /= H2.Length then
         return False;
      end if;
      if H1.Data (1 .. H1.Length) /= H2.Data (1 .. H2.Length) then
         return False;
      end if;
      if TLS1 then
         if CA1_Len /= CA2_Len then
            return False;
         end if;
         if CA1_Len > 0
           and then CA1 (CA1'First .. CA1'First + CA1_Len - 1) /=
                      CA2 (CA2'First .. CA2'First + CA2_Len - 1)
         then
            return False;
         end if;
      end if;
      return True;
   end Same_Host_Port_TLS;

   procedure Invalidate_DNS
     (Drv  : Driver_Access;
      Host : Bounded_Host)
   is
      DNS_Key : TTL_Cache.Types.Cache_Key;
      Key_OK  : Boolean;
      Removed : Boolean;
   begin
      if Drv = null or else not Is_Valid_Host (Host) then
         return;
      end if;
      TTL_Cache.Types.Make_Key_From_String
        (Unbracket_Host (Host), DNS_Key, Key_OK);
      if Key_OK then
         DNS_Cache_Table.Delete (Drv.DNS_Cache, DNS_Key, Removed);
         pragma Unreferenced (Removed);
      end if;
   end Invalidate_DNS;

   procedure Close_Idle_Entry (E : in out Idle_Conn_Entry) is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if E.Use_TLS
        and then TLS_Client.Session.State (E.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (E.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      POSIX.Close_FD (E.FD);
      E.Occupied := False;
      E.Use_TLS  := False;
      E.CA_Len   := 0;
   end Close_Idle_Entry;

   procedure Pop_Idle_Conn
     (Drv      : Driver_Access;
      Host     : Bounded_Host;
      Port     : Port_Number;
      Use_TLS  : Boolean;
      CA_File  : String;
      CA_Len   : Natural;
      FD       : out POSIX.FD_Type;
      TLS_Sess : out TLS_Client.Session.Client_Session;
      Found    : out Boolean)
   is
      Now_S : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
   begin
      FD    := POSIX.Invalid_FD;
      TLS_Client.Session.Init_Session (TLS_Sess);
      Found := False;
      if Drv = null then
         return;
      end if;
      for I in Drv.Idle_Pool'Range loop
         declare
            E : Idle_Conn_Entry renames Drv.Idle_Pool (I);
         begin
            if E.Occupied then
               if Now_S - E.Last_Used > Idle_TTL_S then
                  Close_Idle_Entry (E);
               elsif not Found
                 and then Same_Host_Port_TLS
                            (E.Host, E.Port, E.Use_TLS,
                             E.CA_File, E.CA_Len,
                             Host, Port, Use_TLS, CA_File, CA_Len)
               then
                  FD         := E.FD;
                  E.FD       := POSIX.Invalid_FD;
                  if E.Use_TLS then
                     TLS_Sess := E.TLS_Sess;
                     TLS_Client.Session.Init_Session (E.TLS_Sess);
                  end if;
                  E.Use_TLS  := False;
                  E.Occupied := False;
                  Found      := True;
               end if;
            end if;
         end;
      end loop;
   end Pop_Idle_Conn;

   procedure Park_Idle_Conn
     (Drv      : Driver_Access;
      FD       : in out POSIX.FD_Type;
      Use_TLS  : in out Boolean;
      TLS_Sess : in out TLS_Client.Session.Client_Session;
      Host     : Bounded_Host;
      Port     : Port_Number;
      CA_File  : String;
      CA_Len   : Natural)
   is
      Now_S    : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      Slot_Idx : Positive := Drv.Idle_Pool'First;
      Oldest   : Integer_64 := Integer_64'Last;
      Has_Free : Boolean := False;
   begin
      if Drv = null or else FD = POSIX.Invalid_FD then
         return;
      end if;
      for I in Drv.Idle_Pool'Range loop
         if not Drv.Idle_Pool (I).Occupied then
            Slot_Idx := I;
            Has_Free := True;
            exit;
         elsif Drv.Idle_Pool (I).Last_Used < Oldest then
            Oldest   := Drv.Idle_Pool (I).Last_Used;
            Slot_Idx := I;
         end if;
      end loop;
      if not Has_Free and then Drv.Idle_Pool (Slot_Idx).Occupied then
         Close_Idle_Entry (Drv.Idle_Pool (Slot_Idx));
      end if;
      Drv.Idle_Pool (Slot_Idx).Occupied  := True;
      Drv.Idle_Pool (Slot_Idx).FD        := FD;
      Drv.Idle_Pool (Slot_Idx).Use_TLS   := Use_TLS;
      if Use_TLS then
         Drv.Idle_Pool (Slot_Idx).TLS_Sess := TLS_Sess;
         TLS_Client.Session.Init_Session (TLS_Sess);
      else
         TLS_Client.Session.Init_Session (Drv.Idle_Pool (Slot_Idx).TLS_Sess);
      end if;
      Drv.Idle_Pool (Slot_Idx).Host      := Host;
      Drv.Idle_Pool (Slot_Idx).Port      := Port;
      Drv.Idle_Pool (Slot_Idx).CA_File   := [others => ' '];
      Drv.Idle_Pool (Slot_Idx).CA_Len    := CA_Len;
      if CA_Len > 0 then
         Drv.Idle_Pool (Slot_Idx).CA_File (1 .. CA_Len) :=
           CA_File (CA_File'First .. CA_File'First + CA_Len - 1);
      end if;
      Drv.Idle_Pool (Slot_Idx).Last_Used := Now_S;
      FD      := POSIX.Invalid_FD;
      Use_TLS := False;
   end Park_Idle_Conn;

   procedure Alloc_Body_Buf
     (Drv : Driver_Access;
      Idx : out Body_Pool_Index)
   is
   begin
      Idx := 0;
      if Drv = null then
         return;
      end if;
      for I in Body_Pool_Slot_ID loop
         if not Drv.Body_Pool (I).In_Use then
            Drv.Body_Pool (I).In_Use := True;
            Idx := I;
            return;
         end if;
      end loop;
   end Alloc_Body_Buf;

   procedure Free_Body_Buf
     (Drv : Driver_Access;
      Idx : in out Body_Pool_Index)
   is
   begin
      if Drv /= null and then Idx > 0 then
         Drv.Body_Pool (Idx).In_Use := False;
      end if;
      Idx := 0;
   end Free_Body_Buf;

   procedure Close_Slot
     (Drv : Driver_Access;
      S   : in out Outbound_Slot)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if S.Use_TLS
        and then TLS_Client.Session.State (S.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (S.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      POSIX.Close_FD (S.FD);
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (S.DNS_Sub (QT).TCP_FD);
         S.DNS_Sub (QT).State          := Sub_Idle;
         S.DNS_Sub (QT).TCP_Connecting := False;
         S.DNS_Sub (QT).TCP_Len        := 0;
         S.DNS_Sub (QT).TCP_Sent       := 0;
      end loop;
      Free_Body_Buf (Drv, S.Req_Body_Idx);
      Free_Body_Buf (Drv, S.Resp_Body_Idx);
      S.State            := Slot_Unused;
      S.Use_TLS          := False;
      S.TLS_Want_Read    := False;
      S.TLS_Want_Write   := False;
      S.Tx_Len           := 0;
      S.Tx_Sent          := 0;
      S.Req_Body_Len     := 0;
      S.Resp_Body_Len    := 0;
      S.Actual_Proto     := Proto_HTTP_1_1;
      S.Reused_Idle_Conn := False;
      S.Use_H2_After_DNS := False;
      S.DNS_Cands        := DNS_Local.Empty_Candidate_List;
      S.DNS_Cand_Idx     := 1;
      S.DNS_NS_Idx       := 1;
      S.Addrs            := POSIX.Empty_DNS_List;
      S.Addr_Idx         := 1;
   end Close_Slot;

   procedure Release_Slot_DNS
     (Drv : Driver_Access;
      S   : in out Outbound_Slot)
   is
   begin
      for QT in DNS_Resolver.Types.Query_Type loop
         if Drv /= null and then S.DNS_Sub (QT).State = Sub_In_Flight then
            DNS_Resolver.Client.Release_Slot
              (Drv.DNS_State, S.DNS_Sub (QT).Handle);
         end if;
         POSIX.Close_FD (S.DNS_Sub (QT).TCP_FD);
         S.DNS_Sub (QT).State          := Sub_Idle;
         S.DNS_Sub (QT).TCP_Connecting := False;
         S.DNS_Sub (QT).TCP_Len        := 0;
         S.DNS_Sub (QT).TCP_Sent       := 0;
         S.DNS_Sub (QT).Fail_Reason    := DNS_Resolver.Client.Fail_None;
         S.DNS_Sub (QT).Fail_RCode     := 0;
      end loop;
   end Release_Slot_DNS;

   procedure Ensure_DNS_UDP_Socket
     (Drv    : Driver_Access;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK     : out Boolean)
   is
   begin
      OK := False;
      if Drv = null then
         return;
      end if;
      if Drv.DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      end if;
      if NS_Idx > Drv.DNS_NS_List.Count then
         return;
      end if;
      if Drv.DNS_UDP_FDs (NS_Idx) /= POSIX.Invalid_FD then
         OK := True;
         return;
      end if;
      POSIX.Open_UDP_Endpoint_Non_Blocking
        (Drv.DNS_NS_List.Items (NS_Idx), Drv.DNS_UDP_FDs (NS_Idx), OK);
   end Ensure_DNS_UDP_Socket;

   procedure Start_Slot_DNS_Attempt
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Started  : out Boolean)
   is
      S      : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Now_Ms : constant DNS_Resolver.Types.Timestamp_Ms :=
        POSIX.Current_Monotonic_Ms;
      UDP_OK : Boolean;
      Q_Buf  : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
      Q_Len  : Natural;
      Q_H    : DNS_Resolver.Client.Slot_Index;
      Q_Stat : DNS_Resolver.Client.Start_Status;
      S_OK   : Boolean;
      Any_OK : Boolean := False;
   begin
      Started := False;
      Release_Slot_DNS (Drv, S);

      if Drv.DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      end if;
      if Drv.DNS_NS_List.Count = 0
        or else S.DNS_Cand_Idx > S.DNS_Cands.Count
      then
         return;
      end if;

      --  Skip any nameserver whose UDP socket cannot be opened (e.g. IPv6 NS
      --  in an IPv4-only container).
      loop
         Ensure_DNS_UDP_Socket (Drv, S.DNS_NS_Idx, UDP_OK);
         exit when UDP_OK;
         if S.DNS_NS_Idx >= Drv.DNS_NS_List.Count then
            return;
         end if;
         S.DNS_NS_Idx := S.DNS_NS_Idx + 1;
      end loop;

      declare
         Cand_Buf : DNS_Resolver.Types.Hostname_Buffer renames
           S.DNS_Cands.Items (S.DNS_Cand_Idx);
         Cand_Str : constant String := Cand_Buf.Data (1 .. Cand_Buf.Length);
      begin
         for QT in DNS_Resolver.Types.Query_Type loop
            Q_Stat := DNS_Resolver.Client.Start_Duplicate_ID;
            for Try in 1 .. 32 loop
               Drv.DNS_Next_ID := Drv.DNS_Next_ID + 1;
               DNS_Resolver.Client.Start_Query
                 (State      => Drv.DNS_State,
                  ID         => Drv.DNS_Next_ID,
                  Hostname   => Cand_Str,
                  QType      => QT,
                  Now_Ms     => Now_Ms,
                  Handle     => Q_H,
                  Out_Packet => Q_Buf,
                  Out_Len    => Q_Len,
                  Status     => Q_Stat);
               exit when Q_Stat /= DNS_Resolver.Client.Start_Duplicate_ID;
            end loop;

            if Q_Stat = DNS_Resolver.Client.Start_OK then
               POSIX.Send_UDP_Non_Blocking
                 (Drv.DNS_UDP_FDs (S.DNS_NS_Idx), Q_Buf, Q_Len, S_OK);
               if S_OK then
                  S.DNS_Sub (QT).State          := Sub_In_Flight;
                  S.DNS_Sub (QT).Handle         := Q_H;
                  S.DNS_Sub (QT).TCP_FD         := POSIX.Invalid_FD;
                  S.DNS_Sub (QT).TCP_Connecting := False;
                  S.DNS_Sub (QT).TCP_Len        := 0;
                  S.DNS_Sub (QT).TCP_Sent       := 0;
                  S.DNS_Sub (QT).Fail_Reason    :=
                    DNS_Resolver.Client.Fail_None;
                  S.DNS_Sub (QT).Fail_RCode     := 0;
                  Any_OK                        := True;
               else
                  DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Q_H);
                  S.DNS_Sub (QT).State       := Sub_Failed;
                  S.DNS_Sub (QT).Fail_Reason :=
                    DNS_Resolver.Client.Fail_Timeout;
               end if;
            else
               S.DNS_Sub (QT).State       := Sub_Failed;
               S.DNS_Sub (QT).Fail_Reason :=
                 DNS_Resolver.Client.Fail_Timeout;
            end if;
         end loop;
      end;

      Started := Any_OK;
   end Start_Slot_DNS_Attempt;

   procedure Begin_Slot_DNS_TCP
     (Drv       : Driver_Access;
      Slot_Idx  : Positive;
      QT        : DNS_Resolver.Types.Query_Type;
      Frame     : DNS_Resolver.Types.Octet_Array;
      Frame_Len : Natural)
   is
      S       : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Sub     : DNS_Sub_Query renames S.DNS_Sub (QT);
      NS_Ep   : POSIX.Resolved_Endpoint := POSIX.Empty_Endpoint;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      POSIX.Close_FD (Sub.TCP_FD);
      Sub.TCP_Connecting := False;
      Sub.TCP_Len        := 0;
      Sub.TCP_Sent       := 0;

      if S.DNS_NS_Idx > Drv.DNS_NS_List.Count
        or else Frame_Len = 0
        or else Frame_Len > Sub.TCP_Buf'Length
      then
         DNS_Resolver.Client.On_TCP_Error (Drv.DNS_State, Sub.Handle);
         DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Sub.Handle);
         Sub.State       := Sub_Failed;
         Sub.Fail_Reason := DNS_Resolver.Client.Fail_TCP_Error;
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      declare
         NS : DNS_Local.Nameserver_Entry renames
           Drv.DNS_NS_List.Items (S.DNS_NS_Idx);
      begin
         if NS.Is_IPv6 then
            NS_Ep.Family := POSIX.Family_IPv6;
            for B in 1 .. 16 loop
               NS_Ep.Addr (B) := NS.IPv6 (B);
            end loop;
         else
            NS_Ep.Family := POSIX.Family_IPv4;
            for B in 1 .. 4 loop
               NS_Ep.Addr (B) := NS.IPv4 (B);
            end loop;
         end if;

         POSIX.Connect_Endpoint_Non_Blocking
           (NS_Ep, NS.Port, Sub.TCP_FD, In_Prog, Conn_OK);
      end;

      if not Conn_OK then
         DNS_Resolver.Client.On_TCP_Error (Drv.DNS_State, Sub.Handle);
         DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Sub.Handle);
         Sub.State       := Sub_Failed;
         Sub.Fail_Reason := DNS_Resolver.Client.Fail_TCP_Error;
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      for I in 1 .. Frame_Len loop
         Sub.TCP_Buf (I) := Frame (Frame'First + I - 1);
      end loop;
      Sub.TCP_Len        := Frame_Len;
      Sub.TCP_Sent       := 0;
      Sub.TCP_Connecting := In_Prog;
   end Begin_Slot_DNS_TCP;

   function Is_Failover_Error (Sub : DNS_Sub_Query) return Boolean;

   function Is_Failover_Error (Sub : DNS_Sub_Query) return Boolean is
   begin
      if Sub.State /= Sub_Failed then
         return False;
      end if;
      case Sub.Fail_Reason is
         when DNS_Resolver.Client.Fail_Timeout
            | DNS_Resolver.Client.Fail_TCP_Error
            | DNS_Resolver.Client.Fail_Malformed_Response =>
            return True;
         when DNS_Resolver.Client.Fail_RCode_Error =>
            --  SERVFAIL (2), NOTIMP (4), REFUSED (5) warrant NS failover.
            return Sub.Fail_RCode in 2 | 4 | 5;
         when others =>
            return False;
      end case;
   end Is_Failover_Error;

   procedure Evaluate_Slot_DNS
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S       : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Merged  : DNS_Local.Merged_Endpoint_List;
      Addrs   : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Ep      : POSIX.Resolved_Endpoint;
      DNS_Key : TTL_Cache.Types.Cache_Key;
      Key_OK  : Boolean;
      Now_Sec : Integer_64;
      TTL_Sec : Integer_64;
      Started : Boolean;
      Use_H2  : constant Boolean := S.Use_H2_After_DNS;
   begin
      if S.State /= Slot_Resolving_DNS then
         return;
      end if;

      --  Wait until both parallel A and AAAA sub-queries have settled.
      for QT in DNS_Resolver.Types.Query_Type loop
         if S.DNS_Sub (QT).State = Sub_In_Flight then
            return;
         end if;
      end loop;

      DNS_Local.Merge_Happy_Eyeballs
        (V6_Resp => S.DNS_Sub (DNS_Resolver.Types.Query_AAAA).Resp,
         Has_V6  =>
           (S.DNS_Sub (DNS_Resolver.Types.Query_AAAA).State = Sub_Done),
         V4_Resp => S.DNS_Sub (DNS_Resolver.Types.Query_A).Resp,
         Has_V4  =>
           (S.DNS_Sub (DNS_Resolver.Types.Query_A).State = Sub_Done),
         Merged  => Merged);

      if Merged.Count > 0 then
         for I in 1 .. Merged.Count loop
            exit when Addrs.Count = POSIX.Max_DNS_Endpoints;
            Ep := POSIX.Empty_Endpoint;
            if Merged.Items (I).Kind = DNS_Resolver.Types.Addr_IPv6 then
               Ep.Family := POSIX.Family_IPv6;
               for B in 1 .. 16 loop
                  Ep.Addr (B) := Merged.Items (I).IPv6 (B);
               end loop;
            else
               Ep.Family := POSIX.Family_IPv4;
               for B in 1 .. 4 loop
                  Ep.Addr (B) := Merged.Items (I).IPv4 (B);
               end loop;
            end if;
            Addrs.Count := Addrs.Count + 1;
            Addrs.Items (Addrs.Count) := Ep;
         end loop;

         Release_Slot_DNS (Drv, S);

         --  Cache resolved endpoints under the original requested host.
         if not Merged.Has_Min_TTL or else Merged.Min_TTL > 0 then
            declare
               Host_Str : constant String := Unbracket_Host (S.Req.Host);
               P_Stat   : TTL_Cache.Types.Put_Status;
            begin
               Now_Sec := POSIX.Current_Monotonic_Seconds;
               TTL_Cache.Types.Make_Key_From_String
                 (Host_Str, DNS_Key, Key_OK);
               if Key_OK then
                  TTL_Sec := Integer_64 (Drv.DNS_TTL_S);
                  if Merged.Has_Min_TTL
                    and then Integer_64 (Merged.Min_TTL) < TTL_Sec
                  then
                     TTL_Sec := Integer_64 (Merged.Min_TTL);
                  end if;
                  DNS_Cache_Table.Put
                    (Drv.DNS_Cache, DNS_Key, Addrs, Now_Sec, TTL_Sec, P_Stat);
                  pragma Unreferenced (P_Stat);
               end if;
            end;
         end if;

         if Use_H2 then
            declare
               HTTP_Conn   : constant Positive := S.HTTP_Conn;
               Stream_ID   : constant HTTP2.Types.Non_Zero_Stream_ID :=
                 S.Stream_ID;
               Request_Tag : constant Request_Tag_Type := S.Request_Tag;
               Head_Only   : constant Boolean := S.Head_Only;
               Req_Copy    : constant Request_Spec := S.Req;
               Body_Len    : constant Natural := S.Req_Body_Len;
               Body_Idx    : Body_Pool_Index := S.Req_Body_Idx;
               CA_Len      : constant Natural := S.CA_Len;
               CA_Copy     : String (1 .. CA_Len);
               Timeout_Ms  : constant Positive := S.Timeout_Ms;
               H2_Acc      : Boolean;
            begin
               for I in 1 .. CA_Len loop
                  CA_Copy (I) := S.CA_File (I);
               end loop;
               S.Req_Body_Idx := 0;
               Close_Slot (Drv, S);
               H2_Submit_To_Pool
                 (Drv          => Drv,
                  HTTP_Conn    => HTTP_Conn,
                  Stream_ID    => Stream_ID,
                  Request_Tag  => Request_Tag,
                  Head_Only    => Head_Only,
                  Addrs        => Addrs,
                  Req          => Req_Copy,
                  Req_Body     => Empty_Body_Buf,
                  Req_Body_Len => Body_Len,
                  Req_Body_Idx => Body_Idx,
                  Timeout_Ms   => Timeout_Ms,
                  CA_File      => CA_Copy,
                  Accepted     => H2_Acc);
               if not H2_Acc then
                  Free_Body_Buf (Drv, Body_Idx);
                  Enqueue_Error_Reply_Direct
                    (Drv, HTTP_Conn, Stream_ID, Request_Tag, Head_Only,
                     False, Status_Protocol_Error);
               end if;
            end;
            return;
         end if;

         S.Addrs    := Addrs;
         S.Addr_Idx := 1;
         Try_Connect_Next_Endpoint (Drv, Slot_Idx, Started);
         if not Started then
            Invalidate_DNS (Drv, S.Req.Host);
            Complete_Slot_Error (Drv, Slot_Idx, False, Status_Protocol_Error);
         end if;
         return;
      end if;

      --  Zero addresses: check multi-nameserver failover first.
      if S.DNS_NS_Idx < Drv.DNS_NS_List.Count
        and then (Is_Failover_Error (S.DNS_Sub (DNS_Resolver.Types.Query_A))
                  or else Is_Failover_Error
                            (S.DNS_Sub (DNS_Resolver.Types.Query_AAAA)))
      then
         S.DNS_NS_Idx := S.DNS_NS_Idx + 1;
         Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
         if Started then
            return;
         end if;
      end if;

      --  Next, advance through /etc/resolv.conf search-domain candidates.
      if S.DNS_Cand_Idx < S.DNS_Cands.Count then
         S.DNS_Cand_Idx := S.DNS_Cand_Idx + 1;
         S.DNS_NS_Idx   := 1;
         Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
         if Started then
            return;
         end if;
      end if;

      declare
         Was_Timeout : constant Boolean :=
           (S.DNS_Sub (DNS_Resolver.Types.Query_A).Fail_Reason =
              DNS_Resolver.Client.Fail_Timeout
            and then S.DNS_Sub (DNS_Resolver.Types.Query_AAAA).Fail_Reason =
              DNS_Resolver.Client.Fail_Timeout);
      begin
         Release_Slot_DNS (Drv, S);
         Complete_Slot_Error
           (Drv, Slot_Idx, Was_Timeout, Status_Protocol_Error);
      end;
   end Evaluate_Slot_DNS;

   procedure Step_DNS_UDP
     (Drv    : Driver_Access;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index)
   is
      Dgram      : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
      Got        : Natural;
      WBlock     : Boolean;
      IO_OK      : Boolean;
      Now_Ms     : DNS_Resolver.Types.Timestamp_Ms;
      Matched    : Boolean;
      M_Handle   : DNS_Resolver.Client.Slot_Index;
      Act        : DNS_Resolver.Client.Resolver_Action;
      TCP_Frame  : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size);
      TCP_Len    : Natural;
      Target_Idx : Natural;
      Target_QT  : DNS_Resolver.Types.Query_Type :=
        DNS_Resolver.Types.Query_A;
   begin
      if Drv = null
        or else Drv.DNS_UDP_FDs (NS_Idx) = POSIX.Invalid_FD
      then
         return;
      end if;

      for Round in 1 .. 32 loop
         POSIX.Recv_UDP_Non_Blocking
           (Drv.DNS_UDP_FDs (NS_Idx), Dgram, Got, WBlock, IO_OK);
         exit when not IO_OK or else WBlock or else Got = 0;

         Now_Ms := POSIX.Current_Monotonic_Ms;
         DNS_Resolver.Client.On_UDP_Datagram
           (State         => Drv.DNS_State,
            Datagram      => Dgram (1 .. Got),
            Now_Ms        => Now_Ms,
            Matched       => Matched,
            Handle        => M_Handle,
            Action        => Act,
            Out_TCP_Frame => TCP_Frame,
            Out_TCP_Len   => TCP_Len);

         if Matched then
            Target_Idx := 0;
            Outer_Find :
            for I in Drv.Slots'Range loop
               if Drv.Slots (I).State = Slot_Resolving_DNS then
                  for QT in DNS_Resolver.Types.Query_Type loop
                     if Drv.Slots (I).DNS_Sub (QT).State = Sub_In_Flight
                       and then Drv.Slots (I).DNS_Sub (QT).Handle = M_Handle
                     then
                        Target_Idx := I;
                        Target_QT  := QT;
                        exit Outer_Find;
                     end if;
                  end loop;
               end if;
            end loop Outer_Find;

            if Target_Idx = 0 then
               DNS_Resolver.Client.Release_Slot (Drv.DNS_State, M_Handle);
            else
               declare
                  Sub : DNS_Sub_Query renames
                    Drv.Slots (Target_Idx).DNS_Sub (Target_QT);
               begin
                  case Act is
                     when DNS_Resolver.Client.Action_Query_Complete =>
                        DNS_Resolver.Client.Get_Result
                          (Drv.DNS_State, M_Handle, Sub.Resp);
                        DNS_Resolver.Client.Release_Slot
                          (Drv.DNS_State, M_Handle);
                        Sub.State := Sub_Done;
                        Evaluate_Slot_DNS (Drv, Target_Idx);
                     when DNS_Resolver.Client.Action_Start_TCP =>
                        Begin_Slot_DNS_TCP
                          (Drv, Target_Idx, Target_QT, TCP_Frame, TCP_Len);
                     when DNS_Resolver.Client.Action_Query_Failed =>
                        DNS_Resolver.Client.Get_Failure
                          (Drv.DNS_State, M_Handle,
                           Sub.Fail_Reason, Sub.Fail_RCode);
                        DNS_Resolver.Client.Release_Slot
                          (Drv.DNS_State, M_Handle);
                        Sub.State := Sub_Failed;
                        Evaluate_Slot_DNS (Drv, Target_Idx);
                     when others =>
                        null;
                  end case;
               end;
            end if;
         end if;
      end loop;
   end Step_DNS_UDP;

   procedure Step_DNS_TCP
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      QT       : DNS_Resolver.Types.Query_Type;
      Rev      : Interfaces.C.short)
   is
      S        : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Sub      : DNS_Sub_Query renames S.DNS_Sub (QT);
      Conn_OK  : Boolean;
      Sent     : Natural;
      Got      : Natural;
      EOF_F    : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
      Rx_Buf   : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size);
      Consumed : Natural;
      Act      : DNS_Resolver.Client.Resolver_Action;

      procedure Fail_Sub_TCP;
      procedure Fail_Sub_TCP is
      begin
         DNS_Resolver.Client.On_TCP_Error (Drv.DNS_State, Sub.Handle);
         DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Sub.Handle);
         POSIX.Close_FD (Sub.TCP_FD);
         Sub.State          := Sub_Failed;
         Sub.TCP_Connecting := False;
         Sub.TCP_Len        := 0;
         Sub.TCP_Sent       := 0;
         Sub.Fail_Reason    := DNS_Resolver.Client.Fail_TCP_Error;
         Sub.Fail_RCode     := 0;
         Evaluate_Slot_DNS (Drv, Slot_Idx);
      end Fail_Sub_TCP;
   begin
      if S.State /= Slot_Resolving_DNS
        or else Sub.State /= Sub_In_Flight
        or else Sub.TCP_FD = POSIX.Invalid_FD
      then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL)
        or else POSIX.Event_Set (Rev, POSIX.POLLERR)
      then
         Fail_Sub_TCP;
         return;
      end if;

      if Sub.TCP_Connecting then
         POSIX.Check_Connect_Complete (Sub.TCP_FD, Conn_OK);
         if not Conn_OK then
            Fail_Sub_TCP;
            return;
         end if;
         Sub.TCP_Connecting := False;
      end if;

      if Sub.TCP_Sent < Sub.TCP_Len then
         POSIX.Write_DNS_Non_Blocking
           (Sub.TCP_FD,
            Sub.TCP_Buf (Sub.TCP_Sent + 1 .. Sub.TCP_Len),
            Sub.TCP_Len - Sub.TCP_Sent,
            Sent, WBlock, IO_OK);
         if not IO_OK then
            Fail_Sub_TCP;
            return;
         end if;
         Sub.TCP_Sent := Sub.TCP_Sent + Sent;
         if Sub.TCP_Sent < Sub.TCP_Len then
            return;
         end if;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLIN)
        or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
      then
         POSIX.Read_DNS_Non_Blocking
           (Sub.TCP_FD, Rx_Buf, Got, EOF_F, WBlock, IO_OK);
         if not IO_OK or else (EOF_F and then Got = 0) then
            Fail_Sub_TCP;
            return;
         end if;

         if Got > 0 then
            DNS_Resolver.Client.On_TCP_Data
              (Drv.DNS_State, Sub.Handle, Rx_Buf (1 .. Got), Consumed, Act);
            pragma Unreferenced (Consumed);
            case Act is
               when DNS_Resolver.Client.Action_Query_Complete =>
                  DNS_Resolver.Client.Get_Result
                    (Drv.DNS_State, Sub.Handle, Sub.Resp);
                  DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Sub.Handle);
                  POSIX.Close_FD (Sub.TCP_FD);
                  Sub.State := Sub_Done;
                  Evaluate_Slot_DNS (Drv, Slot_Idx);
               when DNS_Resolver.Client.Action_Query_Failed =>
                  DNS_Resolver.Client.Get_Failure
                    (Drv.DNS_State, Sub.Handle,
                     Sub.Fail_Reason, Sub.Fail_RCode);
                  DNS_Resolver.Client.Release_Slot (Drv.DNS_State, Sub.Handle);
                  POSIX.Close_FD (Sub.TCP_FD);
                  Sub.State := Sub_Failed;
                  Evaluate_Slot_DNS (Drv, Slot_Idx);
               when others =>
                  null;
            end case;
         end if;
      end if;
   end Step_DNS_TCP;

   procedure Copy_Field_List_Compact
     (Src : HTTP2.HPACK.Field_List;
      Dst : out HTTP2.HPACK.Field_List);
   procedure Copy_Field_List_Compact
     (Src : HTTP2.HPACK.Field_List;
      Dst : out HTTP2.HPACK.Field_List)
   is
   begin
      Dst.Count     := Src.Count;
      Dst.Arena_Len := Src.Arena_Len;
      for I in 1 .. Src.Count loop
         Dst.Spans (I) := Src.Spans (I);
      end loop;
      for I in 1 .. Src.Arena_Len loop
         Dst.Arena (I) := Src.Arena (I);
      end loop;
   end Copy_Field_List_Compact;

   procedure Enqueue_Error_Reply_Direct
     (Drv         : Driver_Access;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : Client_Status)
   is
      Tail : Positive;
   begin
      if Drv.Reply_Count >= Max_Reply_Cap then
         return;
      end if;
      Tail := ((Drv.Reply_Head - 1 + Drv.Reply_Count) mod Max_Reply_Cap) + 1;
      declare
         R : Completed_HTTP_Reply_Meta renames Drv.Replies (Tail).Meta;
      begin
         Drv.Replies (Tail).Resp_Body_Idx  := 0;
         R.HTTP_Conn                       := HTTP_Conn;
         R.Stream_ID                       := Stream_ID;
         R.Request_Tag                     := Request_Tag;
         R.Head_Only                       := Head_Only;
         R.Outcome.Succeeded               := False;
         R.Outcome.Timed_Out               := Timed_Out;
         R.Outcome.Client_Err              := Err;
         R.Outcome.Resp_Head.Status_Code   := 200;
         R.Outcome.Resp_Head.Headers.Count := 0;
         R.Outcome.Resp_Head.Headers.Arena_Len := 0;
         R.Outcome.Resp_Head.Has_Content_Length := False;
         R.Outcome.Resp_Head.Content_Length     := 0;
         R.Outcome.Resp_Head.Is_Chunked         := False;
         R.Outcome.Resp_Head.Connection_Close   := False;
         R.Resp_Body_Len                   := 0;
      end;
      Drv.Reply_Count := Drv.Reply_Count + 1;
   end Enqueue_Error_Reply_Direct;

   procedure Enqueue_Success_Reply_Direct
     (Drv           : Driver_Access;
      HTTP_Conn     : Positive;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Resp_Head     : Response_Head;
      Resp_Body_Idx : in out Body_Pool_Index;
      Body_Len      : Natural);

   procedure Enqueue_Success_Reply_Direct
     (Drv           : Driver_Access;
      HTTP_Conn     : Positive;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Resp_Head     : Response_Head;
      Resp_Body_Idx : in out Body_Pool_Index;
      Body_Len      : Natural)
   is
      Tail : Positive;
   begin
      if Drv.Reply_Count >= Max_Reply_Cap then
         Free_Body_Buf (Drv, Resp_Body_Idx);
         return;
      end if;
      Tail := ((Drv.Reply_Head - 1 + Drv.Reply_Count) mod Max_Reply_Cap) + 1;
      declare
         R : Completed_HTTP_Reply_Meta renames Drv.Replies (Tail).Meta;
      begin
         R.HTTP_Conn                            := HTTP_Conn;
         R.Stream_ID                            := Stream_ID;
         R.Request_Tag                          := Request_Tag;
         R.Head_Only                            := Head_Only;
         R.Outcome.Succeeded                    := True;
         R.Outcome.Timed_Out                    := False;
         R.Outcome.Client_Err                   := Status_OK;
         R.Outcome.Resp_Head.Status_Code        := Resp_Head.Status_Code;
         Copy_Field_List_Compact
           (Resp_Head.Headers, R.Outcome.Resp_Head.Headers);
         R.Outcome.Resp_Head.Has_Content_Length :=
           Resp_Head.Has_Content_Length;
         R.Outcome.Resp_Head.Content_Length     := Resp_Head.Content_Length;
         R.Outcome.Resp_Head.Is_Chunked         := Resp_Head.Is_Chunked;
         R.Outcome.Resp_Head.Connection_Close   := Resp_Head.Connection_Close;
         R.Resp_Body_Len                        := Body_Len;
         if Body_Len > 0 and then Resp_Body_Idx > 0 then
            Drv.Replies (Tail).Resp_Body_Idx := Resp_Body_Idx;
            Resp_Body_Idx                    := 0;
         else
            Drv.Replies (Tail).Resp_Body_Idx := 0;
            Free_Body_Buf (Drv, Resp_Body_Idx);
         end if;
      end;
      Drv.Reply_Count := Drv.Reply_Count + 1;
   end Enqueue_Success_Reply_Direct;

   procedure Complete_Slot_Error
     (Drv       : Driver_Access;
      Slot_Idx  : Positive;
      Timed_Out : Boolean;
      Err       : Client_Status)
   is
      S           : Outbound_Slot renames Drv.Slots (Slot_Idx);
      H_Conn      : constant Positive := S.HTTP_Conn;
      SID         : constant HTTP2.Types.Non_Zero_Stream_ID := S.Stream_ID;
      R_Tag       : constant Request_Tag_Type := S.Request_Tag;
      H_Only      : constant Boolean := S.Head_Only;
   begin
      Close_Slot (Drv, S);
      Enqueue_Error_Reply_Direct
        (Drv, H_Conn, SID, R_Tag, H_Only, Timed_Out, Err);
   end Complete_Slot_Error;

   procedure Complete_Slot_Success
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S         : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Resp_Head : constant Response_Head :=
        HTTP_Client.Session.Get_Response_Head (S.Exch);
   begin
      Enqueue_Success_Reply_Direct
        (Drv, S.HTTP_Conn, S.Stream_ID, S.Request_Tag, S.Head_Only,
         Resp_Head, S.Resp_Body_Idx, S.Resp_Body_Len);
      if S.Actual_Proto = Proto_HTTP_1_1
        and then not Resp_Head.Connection_Close
        and then S.FD /= POSIX.Invalid_FD
      then
         Park_Idle_Conn
           (Drv, S.FD, S.Use_TLS, S.TLS_Sess,
            S.Req.Host, S.Req.Port, S.CA_File, S.CA_Len);
      end if;
      Close_Slot (Drv, S);
   end Complete_Slot_Success;

   procedure Begin_Protocol_Exchange
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Proto    : Protocol_Version)
   is
      S      : Outbound_Slot renames Drv.Slots (Slot_Idx);
      St     : Client_Status;
      Failed : Boolean;
   begin
      S.Actual_Proto := Proto;
      HTTP_Client.Session.Initialize (S.Exch, Proto, St);
      if St /= Status_OK then
         Complete_Slot_Error (Drv, Slot_Idx, False, St);
         return;
      end if;

      if S.Req_Body_Len > 0 and then S.Req_Body_Idx > 0 then
         HTTP_Client.Session.Begin_Request
           (Exch     => S.Exch,
            Req      => S.Req,
            Req_Body => Drv.Body_Pool (S.Req_Body_Idx).Data
                          (1 .. S.Req_Body_Len),
            Out_Buf  => S.Tx_Buf,
            Out_Len  => S.Tx_Len,
            Status   => St);
      else
         HTTP_Client.Session.Begin_Request
           (Exch     => S.Exch,
            Req      => S.Req,
            Req_Body => Empty_Body_Buf (1 .. 0),
            Out_Buf  => S.Tx_Buf,
            Out_Len  => S.Tx_Len,
            Status   => St);
      end if;
      if St /= Status_OK then
         Complete_Slot_Error (Drv, Slot_Idx, False, St);
         return;
      end if;

      S.Tx_Sent       := 0;
      S.Resp_Body_Len := 0;
      S.State         := Slot_Exchanging;
      Try_Flush_Tx (Drv, Slot_Idx, Failed);
      pragma Unreferenced (Failed);
   end Begin_Protocol_Exchange;

   procedure Drive_TLS_Handshake
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S        : Outbound_Slot renames Drv.Slots (Slot_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
      Neg_ALPN : TLS_Client.Types.Negotiated_ALPN;
      Proto    : Protocol_Version;
   begin
      TLS_Client.Session.Handshake (S.TLS_Sess, TLS_Stat);
      if TLS_Stat = TLS_Client.Types.Status_OK then
         S.TLS_Want_Read  := False;
         S.TLS_Want_Write := False;
         TLS_Client.Session.Get_Negotiated_ALPN
           (S.TLS_Sess, Neg_ALPN, TLS_Stat);
         if TLS_Stat = TLS_Client.Types.Status_OK
           and then Neg_ALPN = TLS_Client.Types.Negotiated_H2
         then
            Proto := Proto_HTTP_2;
         elsif S.Proto_Pref = Force_HTTP_2 then
            Proto := Proto_HTTP_2;
         else
            Proto := Proto_HTTP_1_1;
         end if;
         Begin_Protocol_Exchange (Drv, Slot_Idx, Proto);
      elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
         S.TLS_Want_Read  := True;
         S.TLS_Want_Write := False;
      elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
         S.TLS_Want_Read  := False;
         S.TLS_Want_Write := True;
      else
         Complete_Slot_Error (Drv, Slot_Idx, False, Status_Protocol_Error);
      end if;
   end Drive_TLS_Handshake;

   procedure Start_Connected_Slot
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S        : Outbound_Slot renames Drv.Slots (Slot_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      if S.Use_TLS then
         declare
            Host_Str : constant String := Unbracket_Host (S.Req.Host);
         begin
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str) then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Invalid_Request);
               return;
            end if;
            TLS_Client.Session.Open
              (S           => S.TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD (S.FD),
               Server_Name => Host_Str,
               CA_File     => S.CA_File (1 .. S.CA_Len),
               Status      => TLS_Stat,
               ALPN        => To_ALPN (S.Proto_Pref));
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            end if;
            S.State := Slot_TLS_Handshaking;
            Drive_TLS_Handshake (Drv, Slot_Idx);
         end;
      else
         Begin_Protocol_Exchange
           (Drv, Slot_Idx,
            (if S.Proto_Pref = Force_HTTP_2 then Proto_HTTP_2
             else Proto_HTTP_1_1));
      end if;
   end Start_Connected_Slot;

   procedure Try_Connect_Next_Endpoint
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Started  : out Boolean)
   is
      S       : Outbound_Slot renames Drv.Slots (Slot_Idx);
      FD      : POSIX.FD_Type;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      Started := False;
      while S.Addr_Idx <= S.Addrs.Count loop
         POSIX.Connect_Endpoint_Non_Blocking
           (S.Addrs.Items (S.Addr_Idx), S.Req.Port, FD, In_Prog, Conn_OK);
         if Conn_OK then
            S.FD := FD;
            if In_Prog then
               S.State := Slot_Connecting;
            else
               Start_Connected_Slot (Drv, Slot_Idx);
            end if;
            Started := True;
            return;
         end if;
         S.Addr_Idx := S.Addr_Idx + 1;
      end loop;
   end Try_Connect_Next_Endpoint;

   procedure Retry_Stale_Idle_Slot
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Retried  : out Boolean);

   procedure Retry_Stale_Idle_Slot
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Retried  : out Boolean)
   is
      S        : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Close_St : TLS_Client.Types.Status_Code;
   begin
      Retried := False;
      if not S.Reused_Idle_Conn or else S.Resp_Body_Len > 0 then
         return;
      end if;
      if S.Use_TLS
        and then TLS_Client.Session.State (S.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (S.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      TLS_Client.Session.Init_Session (S.TLS_Sess);
      POSIX.Close_FD (S.FD);
      S.Reused_Idle_Conn := False;
      S.Tx_Len           := 0;
      S.Tx_Sent          := 0;
      Try_Connect_Next_Endpoint (Drv, Slot_Idx, Retried);
      if not Retried then
         Invalidate_DNS (Drv, S.Req.Host);
      end if;
   end Retry_Stale_Idle_Slot;

   procedure Try_Flush_Tx
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      Failed   : out Boolean)
   is
      S         : Outbound_Slot renames Drv.Slots (Slot_Idx);
      TLS_Tx    : TLS_Client.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size);
      TLS_Stat  : TLS_Client.Types.Status_Code;
      Sent      : Natural;
      WBlock    : Boolean;
      IO_OK     : Boolean;
      Rem_Bytes : Natural;
      Retried   : Boolean;
   begin
      Failed := False;
      while S.Tx_Sent < S.Tx_Len loop
         Rem_Bytes := S.Tx_Len - S.Tx_Sent;
         if S.Use_TLS then
            for I in 1 .. Rem_Bytes loop
               TLS_Tx (I) := S.Tx_Buf (S.Tx_Sent + I);
            end loop;
            TLS_Client.Session.Write
              (S.TLS_Sess, TLS_Tx (1 .. Rem_Bytes), Sent, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               S.Tx_Sent        := S.Tx_Sent + Sent;
               S.TLS_Want_Read  := False;
               S.TLS_Want_Write := False;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
               S.TLS_Want_Read  := True;
               S.TLS_Want_Write := False;
               return;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
               S.TLS_Want_Read  := False;
               S.TLS_Want_Write := True;
               return;
            else
               Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
               if Retried then
                  return;
               end if;
               Failed := True;
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            end if;
         else
            POSIX.Write_Non_Blocking
              (S.FD, S.Tx_Buf (S.Tx_Sent + 1 .. S.Tx_Len),
               Rem_Bytes, Sent, WBlock, IO_OK);
            if not IO_OK then
               Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
               if Retried then
                  return;
               end if;
               Failed := True;
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            elsif WBlock or else Sent = 0 then
               return;
            else
               S.Tx_Sent := S.Tx_Sent + Sent;
            end if;
         end if;
      end loop;

      S.Tx_Len  := 0;
      S.Tx_Sent := 0;
   end Try_Flush_Tx;

   procedure Drive_Exchange_Read
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S        : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Rx_Buf   : HTTP2.Types.Octet_Array (1 .. 16_384);
      TLS_Rx   : TLS_Client.Types.Octet_Array (1 .. 16_384);
      Ctrl_Buf : HTTP2.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size);
      Ctrl_Len : Natural;
      TLS_Stat : TLS_Client.Types.Status_Code;
      N_Read   : Natural;
      EOF_Flag : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
      St       : Client_Status;
      Failed   : Boolean;
      Retried  : Boolean;
   begin
      loop
         exit when S.State /= Slot_Exchanging;

         if S.Use_TLS then
            TLS_Client.Session.Read (S.TLS_Sess, TLS_Rx, N_Read, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               for I in 1 .. N_Read loop
                  Rx_Buf (I) := TLS_Rx (I);
               end loop;
               EOF_Flag         := False;
               WBlock           := False;
               S.TLS_Want_Read  := False;
               S.TLS_Want_Write := False;
            elsif TLS_Stat = TLS_Client.Types.Status_EOF then
               N_Read   := 0;
               EOF_Flag := True;
               WBlock   := False;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
               S.TLS_Want_Read  := True;
               S.TLS_Want_Write := False;
               return;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
               S.TLS_Want_Read  := False;
               S.TLS_Want_Write := True;
               return;
            else
               Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
               if Retried then
                  return;
               end if;
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            end if;
         else
            POSIX.Read_Non_Blocking
              (S.FD, Rx_Buf, N_Read, EOF_Flag, WBlock, IO_OK);
            if not IO_OK then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            end if;
         end if;

         exit when WBlock;

         if EOF_Flag then
            Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
            if Retried then
               return;
            end if;
            HTTP_Client.Session.Feed_EOF (S.Exch, St);
            if St = Status_OK then
               Complete_Slot_Success (Drv, Slot_Idx);
            else
               Complete_Slot_Error (Drv, Slot_Idx, False, St);
            end if;
            return;
         elsif N_Read > 0 then
            if S.Resp_Body_Idx = 0 then
               Alloc_Body_Buf (Drv, S.Resp_Body_Idx);
               if S.Resp_Body_Idx = 0 then
                  Complete_Slot_Error
                    (Drv, Slot_Idx, False, Status_Buffer_Too_Small);
                  return;
               end if;
            end if;
            HTTP_Client.Session.Feed_Response
              (Exch     => S.Exch,
               Input    => Rx_Buf (1 .. N_Read),
               Body_Buf => Drv.Body_Pool (S.Resp_Body_Idx).Data,
               Body_Len => S.Resp_Body_Len,
               Out_Buf  => Ctrl_Buf,
               Out_Len  => Ctrl_Len,
               Status   => St);

            if Ctrl_Len > 0 then
               if S.Tx_Len - S.Tx_Sent + Ctrl_Len <= S.Tx_Buf'Length then
                  declare
                     Rem_Tx : constant Natural := S.Tx_Len - S.Tx_Sent;
                  begin
                     if S.Tx_Sent > 0 then
                        for I in 1 .. Rem_Tx loop
                           S.Tx_Buf (I) := S.Tx_Buf (S.Tx_Sent + I);
                        end loop;
                        S.Tx_Len  := Rem_Tx;
                        S.Tx_Sent := 0;
                     end if;
                     for I in 1 .. Ctrl_Len loop
                        S.Tx_Buf (S.Tx_Len + I) := Ctrl_Buf (I);
                     end loop;
                     S.Tx_Len := S.Tx_Len + Ctrl_Len;
                  end;
                  Try_Flush_Tx (Drv, Slot_Idx, Failed);
                  if Failed then
                     return;
                  end if;
               end if;
            end if;

            if St = Status_OK then
               Complete_Slot_Success (Drv, Slot_Idx);
               return;
            elsif St /= Status_Need_More_Data then
               Complete_Slot_Error (Drv, Slot_Idx, False, St);
               return;
            end if;
         else
            exit;
         end if;
      end loop;
   end Drive_Exchange_Read;

   --  ========================================================================
   --  Persistent Multiplexed HTTP/2 (h2c & TLS) Connection Pool
   --  ========================================================================

   function To_Lower_Byte (B : HTTP2.Types.Octet) return HTTP2.Types.Octet is
     (if B in 65 .. 90 then B + 32 else B);

   function Format_Authority_Str (Req : Request_Spec) return String;

   function Format_Authority_Str (Req : Request_Spec) return String is
      Host_S : constant String := Req.Host.Data (1 .. Req.Host.Length);
   begin
      if Req.Port = Default_Port (Req.Scheme) then
         return Host_S;
      else
         declare
            P_Img : constant String := Port_Number'Image (Req.Port);
         begin
            return Host_S & ":" & P_Img (P_Img'First + 1 .. P_Img'Last);
         end;
      end if;
   end Format_Authority_Str;

   function H2_Active_Stream_Count (H : H2_Conn_Slot) return Natural is
      Cnt : Natural := 0;
   begin
      for I in H.Streams'Range loop
         if H.Streams (I).Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end H2_Active_Stream_Count;

   procedure H2_Close_Conn_Transport
     (Drv : Driver_Access;
      H   : in out H2_Conn_Slot)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if H.Use_TLS
        and then TLS_Client.Session.State (H.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (H.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      TLS_Client.Session.Init_Session (H.TLS_Sess);
      POSIX.Close_FD (H.FD);
      H.State          := H2C_Unused;
      H.Use_TLS        := False;
      H.TLS_Want_Read  := False;
      H.TLS_Want_Write := False;
      H.Rx_Len         := 0;
      H.Tx_Len         := 0;
      H.Tx_Sent        := 0;
      H.Next_Stream_ID := 1;
      H.CA_Len         := 0;
      H.Addrs          := POSIX.Empty_DNS_List;
      H.Addr_Idx       := 1;
      for I in H.Streams'Range loop
         Free_Body_Buf (Drv, H.Streams (I).Req_Body_Idx);
         Free_Body_Buf (Drv, H.Streams (I).Resp_Body_Idx);
         H.Streams (I).Active := False;
         H.Streams (I).Queued := False;
      end loop;
   end H2_Close_Conn_Transport;

   procedure H2_Complete_Stream_Error
     (Drv       : Driver_Access;
      H_Idx     : Positive;
      S_Idx     : Positive;
      Timed_Out : Boolean;
      Err       : Client_Status)
   is
      H      : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      St     : H2_Stream_Entry renames H.Streams (S_Idx);
      H_Conn : constant Positive := St.HTTP_Conn;
      SID    : constant HTTP2.Types.Non_Zero_Stream_ID := St.Req_Stream_ID;
      R_Tag  : constant Request_Tag_Type := St.Request_Tag;
      H_Only : constant Boolean := St.Head_Only;
   begin
      Free_Body_Buf (Drv, St.Req_Body_Idx);
      Free_Body_Buf (Drv, St.Resp_Body_Idx);
      St.Active   := False;
      St.Queued   := False;
      H.Last_Used := POSIX.Current_Monotonic_Seconds;
      Enqueue_Error_Reply_Direct
        (Drv, H_Conn, SID, R_Tag, H_Only, Timed_Out, Err);
      if H.State = H2C_Draining and then H2_Active_Stream_Count (H) = 0 then
         H2_Close_Conn_Transport (Drv, H);
      end if;
   end H2_Complete_Stream_Error;

   procedure H2_Complete_Stream_Success
     (Drv   : Driver_Access;
      H_Idx : Positive;
      S_Idx : Positive)
   is
      H  : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      St : H2_Stream_Entry renames H.Streams (S_Idx);
   begin
      Enqueue_Success_Reply_Direct
        (Drv, St.HTTP_Conn, St.Req_Stream_ID, St.Request_Tag, St.Head_Only,
         St.Resp_Head, St.Resp_Body_Idx, St.Resp_Body_Len);
      Free_Body_Buf (Drv, St.Req_Body_Idx);
      Free_Body_Buf (Drv, St.Resp_Body_Idx);
      St.Active   := False;
      St.Queued   := False;
      H.Last_Used := POSIX.Current_Monotonic_Seconds;
      if H.State = H2C_Draining and then H2_Active_Stream_Count (H) = 0 then
         H2_Close_Conn_Transport (Drv, H);
      end if;
   end H2_Complete_Stream_Success;

   procedure H2_Drain_Conn_Outbound
     (H  : in out H2_Conn_Slot;
      OK : out Boolean)
   is
      Tmp    : HTTP2.Types.Octet_Array
        (1 .. HTTP2.Connection.Max_Outbound_Buffer_Size);
      Tmp_L  : Natural;
      Rem_Tx : Natural;
   begin
      HTTP2.Connection.Drain_Outbound (H.Conn, Tmp, Tmp_L);
      if Tmp_L = 0 then
         OK := True;
         return;
      end if;
      Rem_Tx := H.Tx_Len - H.Tx_Sent;
      if H.Tx_Sent > 0 then
         for I in 1 .. Rem_Tx loop
            H.Tx_Buf (I) := H.Tx_Buf (H.Tx_Sent + I);
         end loop;
         H.Tx_Len  := Rem_Tx;
         H.Tx_Sent := 0;
      end if;
      if Tmp_L > H.Tx_Buf'Length - H.Tx_Len then
         OK := False;
         return;
      end if;
      for I in 1 .. Tmp_L loop
         H.Tx_Buf (H.Tx_Len + I) := Tmp (I);
      end loop;
      H.Tx_Len := H.Tx_Len + Tmp_L;
      OK       := True;
   end H2_Drain_Conn_Outbound;

   procedure H2_Fail_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Err   : Client_Status)
   is
      H : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
   begin
      for I in H.Streams'Range loop
         if H.Streams (I).Active then
            declare
               St     : H2_Stream_Entry renames H.Streams (I);
               H_Conn : constant Positive := St.HTTP_Conn;
               SID    : constant HTTP2.Types.Non_Zero_Stream_ID :=
                 St.Req_Stream_ID;
               R_Tag  : constant Request_Tag_Type := St.Request_Tag;
               H_Only : constant Boolean := St.Head_Only;
            begin
               St.Active := False;
               St.Queued := False;
               Enqueue_Error_Reply_Direct
                 (Drv, H_Conn, SID, R_Tag, H_Only, False, Err);
            end;
         end if;
      end loop;
      Invalidate_DNS (Drv, H.Host);
      H2_Close_Conn_Transport (Drv, H);
   end H2_Fail_Conn;

   procedure H2_Try_Flush_Tx
     (Drv    : Driver_Access;
      H_Idx  : Positive;
      Failed : out Boolean)
   is
      H         : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      TLS_Tx    : TLS_Client.Types.Octet_Array (1 .. 65_536);
      TLS_Stat  : TLS_Client.Types.Status_Code;
      Sent      : Natural;
      WBlock    : Boolean;
      IO_OK     : Boolean;
      Rem_Bytes : Natural;
   begin
      Failed := False;
      while H.Tx_Sent < H.Tx_Len loop
         Rem_Bytes := H.Tx_Len - H.Tx_Sent;
         if H.Use_TLS then
            for I in 1 .. Rem_Bytes loop
               TLS_Tx (I) := H.Tx_Buf (H.Tx_Sent + I);
            end loop;
            TLS_Client.Session.Write
              (H.TLS_Sess, TLS_Tx (1 .. Rem_Bytes), Sent, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               H.Tx_Sent        := H.Tx_Sent + Sent;
               H.TLS_Want_Read  := False;
               H.TLS_Want_Write := False;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
               H.TLS_Want_Read  := True;
               H.TLS_Want_Write := False;
               return;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
               H.TLS_Want_Read  := False;
               H.TLS_Want_Write := True;
               return;
            else
               Failed := True;
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
         else
            POSIX.Write_Non_Blocking
              (H.FD, H.Tx_Buf (H.Tx_Sent + 1 .. H.Tx_Len),
               Rem_Bytes, Sent, WBlock, IO_OK);
            if not IO_OK then
               Failed := True;
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            elsif WBlock or else Sent = 0 then
               return;
            else
               H.Tx_Sent := H.Tx_Sent + Sent;
            end if;
         end if;
      end loop;
      H.Tx_Len  := 0;
      H.Tx_Sent := 0;
   end H2_Try_Flush_Tx;

   procedure H2_Queue_Stream_Request
     (Drv   : Driver_Access;
      H_Idx : Positive;
      S_Idx : Positive;
      OK    : out Boolean)
   is
      H         : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      St        : H2_Stream_Entry renames H.Streams (S_Idx);
      H2_Fields : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Auth_Str  : constant String := Format_Authority_Str (St.Req);
      H2_Stat   : HTTP2.Types.Protocol_Status;
      End_Hdr   : constant Boolean := (St.Req_Body_Len = 0);
      Drain_OK  : Boolean;
      Failed    : Boolean;
   begin
      OK := False;
      if H.Next_Stream_ID > HTTP2.Types.Stream_ID'Last - 2 then
         H.State := H2C_Draining;
         return;
      end if;

      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":method", Method_String (St.Req.Method));
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":scheme", Scheme_String (St.Req.Scheme));
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":authority", Auth_Str);
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":path",
         St.Req.Target.Data (1 .. St.Req.Target.Length));

      for I in 1 .. St.Req.Headers.Count loop
         declare
            Src    : constant HTTP2.HPACK.Field_Line :=
              HTTP2.HPACK.Get_Field_Line (St.Req.Headers, I);
            Dst    : HTTP2.HPACK.Field_Line := HTTP2.HPACK.Empty_Field;
            Add_OK : Boolean;
         begin
            if Src.Name_Len > 0 then
               for K in 1 .. Src.Name_Len loop
                  Dst.Name (K) := To_Lower_Byte (Src.Name (K));
               end loop;
               Dst.Name_Len := Src.Name_Len;
               for K in 1 .. Src.Value_Len loop
                  Dst.Value (K) := Src.Value (K);
               end loop;
               Dst.Value_Len := Src.Value_Len;

               if not Equal_Ignore_Case
                        (Dst.Name (1 .. Dst.Name_Len), "host")
                 and then not HTTP2.Fields.Is_Forbidden_Connection_Header
                                (Dst.Name (1 .. Dst.Name_Len),
                                 Dst.Value (1 .. Dst.Value_Len))
               then
                  HTTP2.HPACK.Try_Append_Field_Line (H2_Fields, Dst, Add_OK);
                  if not Add_OK then
                     H2_Complete_Stream_Error
                       (Drv, H_Idx, S_Idx, False, Status_Header_Too_Large);
                     return;
                  end if;
               end if;
            end if;
         end;
      end loop;

      St.H2_Stream := H.Next_Stream_ID;
      H.Next_Stream_ID := H.Next_Stream_ID + 2;

      HTTP2.Connection.Queue_Request_Headers
        (Conn        => H.Conn,
         Stream      => St.H2_Stream,
         Fields      => H2_Fields,
         End_Stream  => End_Hdr,
         Use_Huffman => True,
         Status      => H2_Stat);
      if not HTTP2.Types.Is_OK (H2_Stat) then
         H2_Complete_Stream_Error
           (Drv, H_Idx, S_Idx, False, Status_Protocol_Error);
         return;
      end if;

      if St.Req_Body_Len > 0 and then St.Req_Body_Idx > 0 then
         HTTP2.Connection.Queue_Data
           (Conn       => H.Conn,
            Stream     => St.H2_Stream,
            Data       => Drv.Body_Pool (St.Req_Body_Idx).Data
                            (1 .. St.Req_Body_Len),
            End_Stream => True,
            Status     => H2_Stat);
         Free_Body_Buf (Drv, St.Req_Body_Idx);
         if not HTTP2.Types.Is_OK (H2_Stat) then
            H2_Complete_Stream_Error
              (Drv, H_Idx, S_Idx, False, Status_Protocol_Error);
            return;
         end if;
      end if;

      St.Queued   := False;
      H.Last_Used := POSIX.Current_Monotonic_Seconds;
      H2_Drain_Conn_Outbound (H, Drain_OK);
      if not Drain_OK then
         H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
         return;
      end if;
      H2_Try_Flush_Tx (Drv, H_Idx, Failed);
      OK := not Failed;
   end H2_Queue_Stream_Request;

   procedure H2_Enter_Open
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Entries  : constant HTTP2.Settings.Setting_Entry_Array (1 .. 1) :=
        [1 => (ID => HTTP2.Types.Settings_Enable_Push, Value => 0)];
      H2_Stat  : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
      Queue_OK : Boolean;
      Failed   : Boolean;
   begin
      HTTP2.Connection.Initialize_With_Settings
        (H.Conn, HTTP2.Types.Client, Entries, H2_Stat);
      if not HTTP2.Types.Is_OK (H2_Stat) then
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
         return;
      end if;

      H.State          := H2C_Open;
      H.Next_Stream_ID := 1;
      H.Rx_Len         := 0;
      H.Tx_Len         := 0;
      H.Tx_Sent        := 0;
      H.Last_Used      := POSIX.Current_Monotonic_Seconds;

      H2_Drain_Conn_Outbound (H, Drain_OK);
      if not Drain_OK then
         H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
         return;
      end if;

      for I in H.Streams'Range loop
         exit when H.State /= H2C_Open;
         if H.Streams (I).Active and then H.Streams (I).Queued then
            H2_Queue_Stream_Request (Drv, H_Idx, I, Queue_OK);
            exit when not Queue_OK;
         end if;
      end loop;

      if H.State = H2C_Open and then H.Tx_Sent < H.Tx_Len then
         H2_Try_Flush_Tx (Drv, H_Idx, Failed);
         if Failed then
            return;
         end if;
      end if;
   end H2_Enter_Open;

   procedure H2_Drive_TLS_Handshake
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      TLS_Client.Session.Handshake (H.TLS_Sess, TLS_Stat);
      if TLS_Stat = TLS_Client.Types.Status_OK then
         H.TLS_Want_Read  := False;
         H.TLS_Want_Write := False;
         H2_Enter_Open (Drv, H_Idx);
      elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
         H.TLS_Want_Read  := True;
         H.TLS_Want_Write := False;
      elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
         H.TLS_Want_Read  := False;
         H.TLS_Want_Write := True;
      else
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
      end if;
   end H2_Drive_TLS_Handshake;

   procedure H2_Start_Connected
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      if H.Use_TLS then
         declare
            Host_Str : constant String := Unbracket_Host (H.Host);
         begin
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str) then
               H2_Fail_Conn (Drv, H_Idx, Status_Invalid_Request);
               return;
            end if;
            TLS_Client.Session.Open
              (S           => H.TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD (H.FD),
               Server_Name => Host_Str,
               CA_File     => H.CA_File (1 .. H.CA_Len),
               Status      => TLS_Stat,
               ALPN        => TLS_Client.Types.ALPN_H2);
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
            H.State := H2C_TLS_Handshaking;
            H2_Drive_TLS_Handshake (Drv, H_Idx);
         end;
      else
         H2_Enter_Open (Drv, H_Idx);
      end if;
   end H2_Start_Connected;

   procedure H2_Try_Connect_Next
     (Drv     : Driver_Access;
      H_Idx   : Positive;
      Started : out Boolean)
   is
      H       : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      FD      : POSIX.FD_Type;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      Started := False;
      while H.Addr_Idx <= H.Addrs.Count loop
         POSIX.Connect_Endpoint_Non_Blocking
           (H.Addrs.Items (H.Addr_Idx), H.Port, FD, In_Prog, Conn_OK);
         if Conn_OK then
            H.FD := FD;
            if In_Prog then
               H.State := H2C_Connecting;
            else
               H2_Start_Connected (Drv, H_Idx);
            end if;
            Started := True;
            return;
         end if;
         H.Addr_Idx := H.Addr_Idx + 1;
      end loop;
   end H2_Try_Connect_Next;

   procedure H2_Find_Stream
     (H     : H2_Conn_Slot;
      SID   : HTTP2.Types.Stream_ID;
      Found : out Boolean;
      S_Idx : out Positive);

   procedure H2_Find_Stream
     (H     : H2_Conn_Slot;
      SID   : HTTP2.Types.Stream_ID;
      Found : out Boolean;
      S_Idx : out Positive)
   is
   begin
      for I in H.Streams'Range loop
         if H.Streams (I).Active
           and then not H.Streams (I).Queued
           and then H.Streams (I).H2_Stream = SID
         then
            Found := True;
            S_Idx := I;
            return;
         end if;
      end loop;
      Found := False;
      S_Idx := 1;
   end H2_Find_Stream;

   procedure H2_Process_Frames
     (Drv   : Driver_Access;
      H_Idx : Positive);

   procedure H2_Process_Frames
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Pos      : Natural := 0;
      Hdr      : HTTP2.Frames.Frame_Header;
      Evt      : HTTP2.Connection.Inbound_Event;
      Pay_Len  : Natural;
      S_Found  : Boolean;
      S_Idx    : Positive;
      WU_Stat  : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
      Failed   : Boolean;
   begin
      while H.State in H2C_Open | H2C_Draining
        and then H.Rx_Len - Pos >= HTTP2.Types.Frame_Header_Size
      loop
         Hdr := HTTP2.Frames.Decode_Header
           (H.Rx_Buf (Pos + 1 .. Pos + HTTP2.Types.Frame_Header_Size));
         Pay_Len := Natural (Hdr.Length);
         exit when H.Rx_Len - Pos < HTTP2.Types.Frame_Header_Size + Pay_Len;

         declare
            P_First : constant Positive :=
              Pos + HTTP2.Types.Frame_Header_Size + 1;
            P_Last  : constant Natural := P_First + Pay_Len - 1;
         begin
            HTTP2.Connection.Process_Frame
              (H.Conn, Hdr, H.Rx_Buf (P_First .. P_Last), Evt);
            Pos := Pos + HTTP2.Types.Frame_Header_Size + Pay_Len;

            case Evt.Kind is
               when HTTP2.Connection.Event_None
                  | HTTP2.Connection.Event_Settings_Received
                  | HTTP2.Connection.Event_Settings_Ack
                  | HTTP2.Connection.Event_Ping_Received
                  | HTTP2.Connection.Event_Ping_Ack
                  | HTTP2.Connection.Event_Window_Update_Received =>
                  null;

               when HTTP2.Connection.Event_Headers_Received =>
                  H2_Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     declare
                        St   : H2_Stream_Entry renames H.Streams (S_Idx);
                        Info : HTTP2.Fields.Validated_Response_Info;
                        V_St : HTTP2.Types.Protocol_Status;
                     begin
                        if not St.Got_Headers then
                           HTTP2.Fields.Validate_Response_Headers
                             (Evt.Fields, Evt.End_Stream,
                              St.H2_Stream, Info, V_St);
                           if not HTTP2.Types.Is_OK (V_St) then
                              H2_Complete_Stream_Error
                                (Drv, H_Idx, S_Idx, False,
                                 Status_Invalid_Response);
                           elsif Info.Is_Informational then
                              St.Interim_Count := St.Interim_Count + 1;
                              if St.Interim_Count > 8 then
                                 H2_Complete_Stream_Error
                                   (Drv, H_Idx, S_Idx, False,
                                    Status_Too_Many_Interim);
                              end if;
                           else
                              St.Got_Headers := True;
                              St.Resp_Head   := Empty_Response_Head;
                              St.Resp_Head.Status_Code := Info.Status_Code;
                              St.Resp_Head.Has_Content_Length :=
                                Info.Has_Content_Length;
                              St.Resp_Head.Content_Length :=
                                Info.Content_Length;
                              for I in 1 .. Evt.Fields.Count loop
                                 declare
                                    Nm : constant HTTP2.Types.Octet_Array :=
                                      HTTP2.HPACK.Field_Name (Evt.Fields, I);
                                    Vl : constant HTTP2.Types.Octet_Array :=
                                      HTTP2.HPACK.Field_Value (Evt.Fields, I);
                                    Add_OK : Boolean;
                                 begin
                                    if Nm'Length > 0
                                      and then Nm (Nm'First) /=
                                                 Character'Pos (':')
                                    then
                                       HTTP2.HPACK.Try_Append_Field
                                         (St.Resp_Head.Headers, Nm, Vl,
                                          Add_OK);
                                       pragma Unreferenced (Add_OK);
                                    end if;
                                 end;
                              end loop;
                              if Evt.End_Stream then
                                 H2_Complete_Stream_Success
                                   (Drv, H_Idx, S_Idx);
                              end if;
                           end if;
                        elsif Evt.End_Stream then
                           H2_Complete_Stream_Success (Drv, H_Idx, S_Idx);
                        end if;
                     end;
                  end if;

               when HTTP2.Connection.Event_Data_Received =>
                  if Pay_Len > 0 then
                     HTTP2.Connection.Queue_Window_Update
                       (H.Conn, HTTP2.Types.Connection_Stream_ID,
                        HTTP2.Types.Window_Increment (Pay_Len), WU_Stat);
                     if not HTTP2.Types.Is_OK (WU_Stat) then
                        null;
                     end if;
                  end if;
                  H2_Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     declare
                        St    : H2_Stream_Entry renames H.Streams (S_Idx);
                        D_Len : constant Natural := Natural (Evt.Data_Length);
                        D_Off : constant Natural := Natural (Evt.Data_Offset);
                     begin
                        if D_Len > 0 then
                           if St.Resp_Body_Idx = 0 then
                              Alloc_Body_Buf (Drv, St.Resp_Body_Idx);
                           end if;
                           if St.Resp_Body_Idx = 0 then
                              H2_Complete_Stream_Error
                                (Drv, H_Idx, S_Idx, False,
                                 Status_Buffer_Too_Small);
                           elsif D_Len >
                             HTTP2_Webserver.Config
                               .Max_Outbound_HTTP_Body_Bytes
                               - St.Resp_Body_Len
                           then
                              H2_Complete_Stream_Error
                                (Drv, H_Idx, S_Idx, False,
                                 Status_Body_Too_Large);
                           else
                              for I in 0 .. D_Len - 1 loop
                                 Drv.Body_Pool (St.Resp_Body_Idx).Data
                                   (St.Resp_Body_Len + 1 + I) :=
                                   H.Rx_Buf (P_First + D_Off + I);
                              end loop;
                              St.Resp_Body_Len := St.Resp_Body_Len + D_Len;
                           end if;
                        end if;
                        if St.Active then
                           if not Evt.End_Stream and then Pay_Len > 0 then
                              HTTP2.Connection.Queue_Window_Update
                                (H.Conn, St.H2_Stream,
                                 HTTP2.Types.Window_Increment (Pay_Len),
                                 WU_Stat);
                              if not HTTP2.Types.Is_OK (WU_Stat) then
                                 null;
                              end if;
                           end if;
                           if Evt.End_Stream then
                              H2_Complete_Stream_Success (Drv, H_Idx, S_Idx);
                           end if;
                        end if;
                     end;
                  end if;

               when HTTP2.Connection.Event_RST_Stream_Received =>
                  H2_Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     H2_Complete_Stream_Error
                       (Drv, H_Idx, S_Idx, False, Status_Stream_Reset);
                  end if;

               when HTTP2.Connection.Event_Stream_Error =>
                  H2_Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     H2_Complete_Stream_Error
                       (Drv, H_Idx, S_Idx, False, Status_Protocol_Error);
                  end if;

               when HTTP2.Connection.Event_GoAway_Received =>
                  H.State := H2C_Draining;
                  for I in H.Streams'Range loop
                     if H.Streams (I).Active
                       and then (H.Streams (I).Queued
                                 or else H.Streams (I).H2_Stream >
                                           Evt.Last_Stream)
                     then
                        H2_Complete_Stream_Error
                          (Drv, H_Idx, I, False, Status_GoAway);
                     end if;
                  end loop;
                  if H2_Active_Stream_Count (H) = 0 then
                     Invalidate_DNS (Drv, H.Host);
                     H2_Close_Conn_Transport (Drv, H);
                     return;
                  end if;

               when HTTP2.Connection.Event_Connection_Error
                  | HTTP2.Connection.Event_Push_Promise_Received =>
                  H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
                  return;
            end case;
         end;
      end loop;

      if H.State in H2C_Open | H2C_Draining then
         if Pos > 0 then
            declare
               Rem_Rx : constant Natural := H.Rx_Len - Pos;
            begin
               for I in 1 .. Rem_Rx loop
                  H.Rx_Buf (I) := H.Rx_Buf (Pos + I);
               end loop;
               H.Rx_Len := Rem_Rx;
            end;
         end if;

         H2_Drain_Conn_Outbound (H, Drain_OK);
         if not Drain_OK then
            H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
            return;
         end if;
         if H.Tx_Sent < H.Tx_Len then
            H2_Try_Flush_Tx (Drv, H_Idx, Failed);
            if Failed then
               return;
            end if;
         end if;
      end if;
   end H2_Process_Frames;

   procedure H2_Drive_Read
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Rx_Tmp   : HTTP2.Types.Octet_Array (1 .. 16_384);
      TLS_Rx   : TLS_Client.Types.Octet_Array (1 .. 16_384);
      TLS_Stat : TLS_Client.Types.Status_Code;
      N_Read   : Natural;
      EOF_Flag : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
   begin
      loop
         exit when H.State not in H2C_Open | H2C_Draining;
         if H.Use_TLS then
            TLS_Client.Session.Read (H.TLS_Sess, TLS_Rx, N_Read, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               for I in 1 .. N_Read loop
                  Rx_Tmp (I) := TLS_Rx (I);
               end loop;
               EOF_Flag         := False;
               WBlock           := False;
               H.TLS_Want_Read  := False;
               H.TLS_Want_Write := False;
            elsif TLS_Stat = TLS_Client.Types.Status_EOF then
               N_Read   := 0;
               EOF_Flag := True;
               WBlock   := False;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
               H.TLS_Want_Read  := True;
               H.TLS_Want_Write := False;
               return;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
               H.TLS_Want_Read  := False;
               H.TLS_Want_Write := True;
               return;
            else
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
         else
            POSIX.Read_Non_Blocking
              (H.FD, Rx_Tmp, N_Read, EOF_Flag, WBlock, IO_OK);
            if not IO_OK then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
         end if;

         exit when WBlock;

         if EOF_Flag then
            Invalidate_DNS (Drv, H.Host);
            if H2_Active_Stream_Count (H) = 0 then
               H2_Close_Conn_Transport (Drv, H);
            else
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
            end if;
            return;
         elsif N_Read > 0 then
            if N_Read > H.Rx_Buf'Length - H.Rx_Len then
               H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
               return;
            end if;
            for I in 1 .. N_Read loop
               H.Rx_Buf (H.Rx_Len + I) := Rx_Tmp (I);
            end loop;
            H.Rx_Len := H.Rx_Len + N_Read;
            H2_Process_Frames (Drv, H_Idx);
         else
            exit;
         end if;
      end loop;
   end H2_Drive_Read;

   procedure H2_Step_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Rev   : Interfaces.C.short)
   is
      H       : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Conn_OK : Boolean;
      Started : Boolean;
      Failed  : Boolean;
   begin
      if H.State = H2C_Unused then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
         return;
      end if;

      case H.State is
         when H2C_Connecting =>
            POSIX.Check_Connect_Complete (H.FD, Conn_OK);
            if Conn_OK then
               H2_Start_Connected (Drv, H_Idx);
            else
               POSIX.Close_FD (H.FD);
               H.Addr_Idx := H.Addr_Idx + 1;
               H2_Try_Connect_Next (Drv, H_Idx, Started);
               if not Started then
                  Invalidate_DNS (Drv, H.Host);
                  H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               end if;
            end if;

         when H2C_TLS_Handshaking =>
            H2_Drive_TLS_Handshake (Drv, H_Idx);

         when H2C_Open | H2C_Draining =>
            if H.Tx_Sent < H.Tx_Len
              and then (POSIX.Event_Set (Rev, POSIX.POLLOUT)
                        or else H.TLS_Want_Read)
            then
               H2_Try_Flush_Tx (Drv, H_Idx, Failed);
            else
               Failed := False;
            end if;

            if not Failed
              and then H.State in H2C_Open | H2C_Draining
              and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                        or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
                        or else POSIX.Event_Set (Rev, POSIX.POLLERR)
                        or else H.TLS_Want_Write)
            then
               H2_Drive_Read (Drv, H_Idx);
            end if;

         when H2C_Unused =>
            null;
      end case;
   end H2_Step_Conn;

   procedure H2_Submit_To_Pool
     (Drv          : Driver_Access;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Addrs        : POSIX.DNS_Address_List;
      Req          : Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Natural;
      Req_Body_Idx : in out Body_Pool_Index;
      Timeout_Ms   : Positive;
      CA_File      : String;
      Accepted     : out Boolean)
   is
      Use_TLS   : constant Boolean := (Req.Scheme = Scheme_HTTPS);
      H_Idx     : Natural := 0;
      S_Idx     : Natural := 0;
      Reused    : Boolean := False;
      Free_H    : Natural := 0;
      Evict_H   : Natural := 0;
      Oldest    : Integer_64 := Integer_64'Last;
      Started   : Boolean;
      Queue_OK  : Boolean;
      Own_Idx   : Body_Pool_Index := 0;
   begin
      Accepted := False;

      --  1. Try to reuse/multiplex on an existing H2 connection to same peer.
      for I in Drv.H2_Pool'Range loop
         declare
            H : H2_Conn_Slot renames Drv.H2_Pool (I);
         begin
            if H.State = H2C_Unused then
               if Free_H = 0 then
                  Free_H := I;
               end if;
            elsif H.State in H2C_Connecting | H2C_TLS_Handshaking | H2C_Open
              and then Same_Host_Port_TLS
                         (H.Host, H.Port, H.Use_TLS, H.CA_File, H.CA_Len,
                          Req.Host, Req.Port, Use_TLS, CA_File, CA_File'Length)
              and then H.Next_Stream_ID < HTTP2.Types.Stream_ID'Last - 4
            then
               for J in H.Streams'Range loop
                  if not H.Streams (J).Active then
                     H_Idx  := I;
                     S_Idx  := J;
                     Reused := True;
                     exit;
                  end if;
               end loop;
               exit when H_Idx /= 0;
            elsif H.State = H2C_Open
              and then H2_Active_Stream_Count (H) = 0
              and then H.Last_Used < Oldest
            then
               Oldest  := H.Last_Used;
               Evict_H := I;
            end if;
         end;
      end loop;

      if H_Idx = 0 then
         if Free_H /= 0 then
            H_Idx := Free_H;
         elsif Evict_H /= 0 then
            H2_Close_Conn_Transport (Drv, Drv.H2_Pool (Evict_H));
            H_Idx := Evict_H;
         else
            return;
         end if;
         S_Idx := 1;
      end if;

      if Req_Body_Len > 0 then
         if Req_Body_Idx > 0 then
            Own_Idx      := Req_Body_Idx;
            Req_Body_Idx := 0;
         else
            Alloc_Body_Buf (Drv, Own_Idx);
            if Own_Idx = 0 then
               return;
            end if;
            for I in 1 .. Req_Body_Len loop
               Drv.Body_Pool (Own_Idx).Data (I) :=
                 Req_Body (Req_Body'First + I - 1);
            end loop;
         end if;
      end if;

      declare
         H  : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
         St : H2_Stream_Entry renames H.Streams (S_Idx);
      begin
         St.Active        := True;
         St.Queued        := True;
         St.H2_Stream     := 1;
         St.HTTP_Conn     := HTTP_Conn;
         St.Req_Stream_ID := Stream_ID;
         St.Request_Tag   := Request_Tag;
         St.Head_Only     := Head_Only;
         St.Reused_Conn   := Reused;
         St.Got_Headers   := False;
         St.Interim_Count := 0;
         St.Req           := Req;
         St.Req_Body_Idx  := Own_Idx;
         St.Req_Body_Len  := Req_Body_Len;
         St.Resp_Head     := Empty_Response_Head;
         St.Resp_Body_Idx := 0;
         St.Resp_Body_Len := 0;
         St.Deadline      := Clock + Milliseconds (Timeout_Ms);

         if Reused then
            Drv.H2_Reuse_Cnt := Drv.H2_Reuse_Cnt + 1;
            if H.State = H2C_Open then
               H2_Queue_Stream_Request (Drv, H_Idx, S_Idx, Queue_OK);
               if not Queue_OK then
                  --  Connection may have gone stale; reply already enqueued
                  --  or fall through as accepted so caller receives outcome.
                  Accepted := True;
                  return;
               end if;
            end if;
            Accepted := True;
            return;
         end if;

         H.Host           := Req.Host;
         H.Port           := Req.Port;
         H.Use_TLS        := Use_TLS;
         H.CA_File        := [others => ' '];
         H.CA_Len         := CA_File'Length;
         if CA_File'Length > 0 then
            H.CA_File (1 .. CA_File'Length) := CA_File;
         end if;
         H.Addrs          := Addrs;
         H.Addr_Idx       := 1;
         H.FD             := POSIX.Invalid_FD;
         H.TLS_Want_Read  := False;
         H.TLS_Want_Write := False;
         H.Rx_Len         := 0;
         H.Tx_Len         := 0;
         H.Tx_Sent        := 0;
         H.Next_Stream_ID := 1;
         H.Last_Used      := POSIX.Current_Monotonic_Seconds;
         TLS_Client.Session.Init_Session (H.TLS_Sess);

         H2_Try_Connect_Next (Drv, H_Idx, Started);
         if not Started then
            Invalidate_DNS (Drv, H.Host);
            H2_Close_Conn_Transport (Drv, H);
            return;
         end if;
      end;

      Accepted := True;
   end H2_Submit_To_Pool;

   --  ========================================================================
   --  Public Driver Lifecycle
   --  ========================================================================

   procedure Initialize
     (Drv             : out Driver_Access;
      DNS_TTL_Seconds : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S)
   is
      DNS_Cfg  : constant DNS_Resolver.Client.Resolver_Config :=
        (UDP_Timeout_Ms    => 750,
         TCP_Timeout_Ms    => 3_000,
         Max_UDP_Retries   => 1,
         Recursion_Desired => True);
      Seed_Buf : PG_Wire.Types.Octet_Array (1 .. 2) := [others => 0];
      Rand_OK  : Boolean;
   begin
      Drv := new Driver_State;
      Drv.DNS_TTL_S := DNS_TTL_Seconds;
      DNS_Cache_Table.Initialize (Drv.DNS_Cache);
      DNS_Resolver.Client.Initialize (Drv.DNS_State, DNS_Cfg);
      Drv.DNS_UDP_FDs := [others => POSIX.Invalid_FD];
      POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      POSIX.Read_Random_Bytes (Seed_Buf, Rand_OK);
      if Rand_OK then
         Drv.DNS_Next_ID :=
           Shift_Left (Unsigned_16 (Seed_Buf (1)), 8)
           or Unsigned_16 (Seed_Buf (2));
      else
         Drv.DNS_Next_ID := 16#1000#;
      end if;
      for I in Body_Pool_Slot_ID loop
         Drv.Body_Pool (I).In_Use := False;
      end loop;
      for I in Drv.Slots'Range loop
         TLS_Client.Session.Init_Session (Drv.Slots (I).TLS_Sess);
         Drv.Slots (I).State         := Slot_Unused;
         Drv.Slots (I).FD            := POSIX.Invalid_FD;
         Drv.Slots (I).Req_Body_Idx  := 0;
         Drv.Slots (I).Resp_Body_Idx := 0;
         for QT in DNS_Resolver.Types.Query_Type loop
            Drv.Slots (I).DNS_Sub (QT).State  := Sub_Idle;
            Drv.Slots (I).DNS_Sub (QT).TCP_FD := POSIX.Invalid_FD;
         end loop;
      end loop;
      for I in Drv.Idle_Pool'Range loop
         TLS_Client.Session.Init_Session (Drv.Idle_Pool (I).TLS_Sess);
         Drv.Idle_Pool (I).Occupied := False;
         Drv.Idle_Pool (I).Use_TLS  := False;
         Drv.Idle_Pool (I).FD       := POSIX.Invalid_FD;
      end loop;
      for I in Drv.H2_Pool'Range loop
         TLS_Client.Session.Init_Session (Drv.H2_Pool (I).TLS_Sess);
         Drv.H2_Pool (I).State := H2C_Unused;
         Drv.H2_Pool (I).FD    := POSIX.Invalid_FD;
         for J in Drv.H2_Pool (I).Streams'Range loop
            Drv.H2_Pool (I).Streams (J).Req_Body_Idx  := 0;
            Drv.H2_Pool (I).Streams (J).Resp_Body_Idx := 0;
         end loop;
      end loop;
      Drv.H2_Reuse_Cnt := 0;
      Drv.Reply_Head   := 1;
      Drv.Reply_Count  := 0;
   end Initialize;

   procedure Set_DNS_Server
     (Drv        : Driver_Access;
      Nameserver : DNS_Resolver.Types.IPv4_Address;
      Port       : Positive := 53)
   is
      NS_List : DNS_Local.Nameserver_List := DNS_Local.Empty_Nameserver_List;
      NS      : DNS_Local.Nameserver_Entry := DNS_Local.Empty_Nameserver;
   begin
      if Drv = null or else Port > 65_535 then
         return;
      end if;
      NS.Is_IPv6 := False;
      NS.IPv4    := Nameserver;
      NS.Port    := Port;
      DNS_Local.Append_Nameserver (NS_List, NS);
      Set_DNS_Config (Drv, NS_List, DNS_Local.Empty_Search_Domain_List);
   end Set_DNS_Server;

   procedure Set_DNS_Config
     (Drv            : Driver_Access;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List)
   is
   begin
      if Drv = null then
         return;
      end if;
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      Drv.DNS_NS_List := Nameservers;
      Drv.DNS_Search  := Search_Domains;
   end Set_DNS_Config;

   function In_Flight_Count (Drv : Driver_Access) return Natural is
      Count : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused then
            Count := Count + 1;
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         if Drv.H2_Pool (I).State /= H2C_Unused then
            Count := Count + H2_Active_Stream_Count (Drv.H2_Pool (I));
         end if;
      end loop;
      return Count;
   end In_Flight_Count;

   function DNS_Cache_Count (Drv : Driver_Access) return Natural is
   begin
      if Drv = null then
         return 0;
      end if;
      return DNS_Cache_Table.Active_Count (Drv.DNS_Cache);
   end DNS_Cache_Count;

   function H2_Pool_Active_Count (Drv : Driver_Access) return Natural is
      Cnt : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.H2_Pool'Range loop
         if Drv.H2_Pool (I).State /= H2C_Unused then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end H2_Pool_Active_Count;

   function H2_Pool_Reuse_Count (Drv : Driver_Access) return Natural is
   begin
      if Drv = null then
         return 0;
      end if;
      return Drv.H2_Reuse_Cnt;
   end H2_Pool_Reuse_Count;

   function Idle_Pool_Count (Drv : Driver_Access) return Natural is
      Cnt : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.Idle_Pool'Range loop
         if Drv.Idle_Pool (I).Occupied then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Idle_Pool_Count;

   procedure Submit_Request
     (Drv          : Driver_Access;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Req          : HTTP_Client.Types.Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Natural;
      Proto_Pref   : Outbound_Protocol_Pref := Prefer_Auto_ALPN;
      Timeout_Ms   : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      CA_File      : String := "";
      Parent_Trace : HTTP2_Webserver.Traceparent.Trace_Context :=
        HTTP2_Webserver.Traceparent.Empty_Trace_Context;
      Accepted     : out Boolean)
   is
      Out_Req   : Request_Spec := Req;
      Free_Idx  : Natural := 0;
      DNS_Key   : TTL_Cache.Types.Cache_Key;
      Key_OK    : Boolean;
      Now_Sec   : Integer_64;
      Addrs     : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Look_Stat : TTL_Cache.Types.Lookup_Status;
      Res_OK    : Boolean;
      Started   : Boolean;
      Use_H2    : Boolean := (Proto_Pref = Force_HTTP_2);
   begin
      Accepted := False;
      if Drv = null
        or else not Is_Valid_Request (Out_Req)
        or else Req_Body_Len > Req_Body'Length
        or else Req_Body_Len >
          HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
        or else Out_Req.Body_Len /= Req_Body_Len
        or else CA_File'Length > Max_CA_Len
      then
         return;
      end if;

      --  Propagate W3C traceparent with a freshly generated span-id from
      --  /dev/urandom while preserving trace-id and trace-flags.
      if Traceparent.Is_Valid_Context (Parent_Trace)
        and then not Has_Header (Out_Req.Headers, "traceparent")
      then
         declare
            Rand_Raw    : PG_Wire.Types.Octet_Array
              (1 .. Traceparent.Span_ID_Bytes_Len) := [others => 0];
            Span_Bytes  : Traceparent.Span_ID_Bytes := [others => 0];
            Rand_OK     : Boolean;
            Child_Trace : Traceparent.Trace_Context;
            Inj_OK      : Boolean;
         begin
            POSIX.Read_Random_Bytes (Rand_Raw, Rand_OK);
            if Rand_OK then
               for I in 1 .. Traceparent.Span_ID_Bytes_Len loop
                  Span_Bytes (I) := HTTP2.Types.Octet (Rand_Raw (I));
               end loop;
               Traceparent.Make_Child (Parent_Trace, Span_Bytes, Child_Trace);
               Traceparent.Inject_Header (Out_Req, Child_Trace, Inj_OK);
               pragma Unreferenced (Inj_OK);
            end if;
         end;
      end if;

      --  Also route HTTPS Prefer_Auto_ALPN onto an already-open H2 TLS conn.
      if not Use_H2
        and then Req.Scheme = Scheme_HTTPS
        and then Proto_Pref = Prefer_Auto_ALPN
      then
         for I in Drv.H2_Pool'Range loop
            if Drv.H2_Pool (I).State = H2C_Open
              and then Same_Host_Port_TLS
                         (Drv.H2_Pool (I).Host, Drv.H2_Pool (I).Port,
                          Drv.H2_Pool (I).Use_TLS,
                          Drv.H2_Pool (I).CA_File, Drv.H2_Pool (I).CA_Len,
                          Req.Host, Req.Port, True, CA_File, CA_File'Length)
            then
               Use_H2 := True;
               exit;
            end if;
         end loop;
      end if;

      --  Dual-stack DNS lookup via monotonic TTL_Cache, then local literals /
      --  /etc/hosts, then non-blocking RFC 1035 DNS_Resolver.
      declare
         Host_Str : constant String := Unbracket_Host (Req.Host);
      begin
         Now_Sec := POSIX.Current_Monotonic_Seconds;
         TTL_Cache.Types.Make_Key_From_String (Host_Str, DNS_Key, Key_OK);
         if Key_OK then
            DNS_Cache_Table.Get
              (Drv.DNS_Cache, DNS_Key, Now_Sec, Addrs, Look_Stat);
         else
            Look_Stat := TTL_Cache.Types.Lookup_Miss_Not_Found;
         end if;

         if Look_Stat /= TTL_Cache.Types.Lookup_Hit or else Addrs.Count = 0
         then
            POSIX.Resolve_Host (Host_Str, Addrs, Res_OK);
            if Res_OK and then Addrs.Count > 0 then
               if Key_OK then
                  declare
                     Put_Stat : TTL_Cache.Types.Put_Status;
                  begin
                     DNS_Cache_Table.Put
                       (Drv.DNS_Cache, DNS_Key, Addrs,
                        Now_Sec, Integer_64 (Drv.DNS_TTL_S), Put_Stat);
                     pragma Unreferenced (Put_Stat);
                  end;
               end if;
            else
               --  Launch non-blocking parallel A+AAAA DNS lookup with
               --  multi-nameserver failover and /etc/resolv.conf search list.
               for I in Drv.Slots'Range loop
                  if Drv.Slots (I).State = Slot_Unused then
                     Free_Idx := I;
                     exit;
                  end if;
               end loop;
               if Free_Idx = 0 then
                  return;
               end if;

               declare
                  Cands     : DNS_Local.Candidate_Name_List;
                  Body_Idx  : Body_Pool_Index := 0;
                  DNS_Start : Boolean;
                  S         : Outbound_Slot renames Drv.Slots (Free_Idx);
               begin
                  if Drv.DNS_NS_List.Count = 0 then
                     POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
                  end if;
                  if Host_Str'Length > DNS_Resolver.Types.Max_Hostname_Length
                  then
                     return;
                  end if;
                  DNS_Local.Build_Search_Candidates
                    (Host_Str, Drv.DNS_Search, Cands);
                  if Cands.Count = 0 or else Drv.DNS_NS_List.Count = 0 then
                     return;
                  end if;

                  if Req_Body_Len > 0 then
                     Alloc_Body_Buf (Drv, Body_Idx);
                     if Body_Idx = 0 then
                        return;
                     end if;
                     for I in 1 .. Req_Body_Len loop
                        Drv.Body_Pool (Body_Idx).Data (I) :=
                          Req_Body (Req_Body'First + I - 1);
                     end loop;
                  end if;

                  S.State            := Slot_Resolving_DNS;
                  S.HTTP_Conn        := HTTP_Conn;
                  S.Stream_ID        := Stream_ID;
                  S.Request_Tag      := Request_Tag;
                  S.Head_Only        := Head_Only;
                  S.Addrs            := POSIX.Empty_DNS_List;
                  S.Addr_Idx         := 1;
                  S.FD               := POSIX.Invalid_FD;
                  S.Use_TLS          := (Req.Scheme = Scheme_HTTPS);
                  S.TLS_Want_Read    := False;
                  S.TLS_Want_Write   := False;
                  S.Req              := Out_Req;
                  S.Req_Body_Idx     := Body_Idx;
                  S.Req_Body_Len     := Req_Body_Len;
                  S.Resp_Body_Idx    := 0;
                  S.Resp_Body_Len    := 0;
                  S.Proto_Pref       := Proto_Pref;
                  S.CA_File          := [others => ' '];
                  S.CA_Len           := CA_File'Length;
                  if CA_File'Length > 0 then
                     S.CA_File (1 .. CA_File'Length) := CA_File;
                  end if;
                  S.Deadline         := Clock + Milliseconds (Timeout_Ms);
                  S.Timeout_Ms       := Timeout_Ms;
                  S.Reused_Idle_Conn := False;
                  S.Use_H2_After_DNS := Use_H2;
                  S.DNS_Cands        := Cands;
                  S.DNS_Cand_Idx     := 1;
                  S.DNS_NS_Idx       := 1;
                  TLS_Client.Session.Init_Session (S.TLS_Sess);

                  Start_Slot_DNS_Attempt (Drv, Free_Idx, DNS_Start);
                  if not DNS_Start then
                     Close_Slot (Drv, S);
                     return;
                  end if;
                  Accepted := True;
                  return;
               end;
            end if;
         end if;
      end;

      if Use_H2 then
         declare
            No_Idx : Body_Pool_Index := 0;
         begin
            H2_Submit_To_Pool
              (Drv          => Drv,
               HTTP_Conn    => HTTP_Conn,
               Stream_ID    => Stream_ID,
               Request_Tag  => Request_Tag,
               Head_Only    => Head_Only,
               Addrs        => Addrs,
               Req          => Out_Req,
               Req_Body     => Req_Body,
               Req_Body_Len => Req_Body_Len,
               Req_Body_Idx => No_Idx,
               Timeout_Ms   => Timeout_Ms,
               CA_File      => CA_File,
               Accepted     => Accepted);
         end;
         return;
      end if;

      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State = Slot_Unused then
            Free_Idx := I;
            exit;
         end if;
      end loop;
      if Free_Idx = 0 then
         return;
      end if;

      declare
         S        : Outbound_Slot renames Drv.Slots (Free_Idx);
         Body_Idx : Body_Pool_Index := 0;
      begin
         if Req_Body_Len > 0 then
            Alloc_Body_Buf (Drv, Body_Idx);
            if Body_Idx = 0 then
               return;
            end if;
            for I in 1 .. Req_Body_Len loop
               Drv.Body_Pool (Body_Idx).Data (I) :=
                 Req_Body (Req_Body'First + I - 1);
            end loop;
         end if;

         S.HTTP_Conn      := HTTP_Conn;
         S.Stream_ID      := Stream_ID;
         S.Request_Tag    := Request_Tag;
         S.Head_Only      := Head_Only;
         S.Addrs          := Addrs;
         S.Addr_Idx       := 1;
         S.FD             := POSIX.Invalid_FD;
         S.Use_TLS        := (Req.Scheme = Scheme_HTTPS);
         S.TLS_Want_Read  := False;
         S.TLS_Want_Write := False;
         S.Req            := Out_Req;
         S.Req_Body_Idx   := Body_Idx;
         S.Req_Body_Len   := Req_Body_Len;
         S.Resp_Body_Idx  := 0;
         S.Resp_Body_Len  := 0;
         S.Proto_Pref     := Proto_Pref;
         S.CA_File        := [others => ' '];
         S.CA_Len         := CA_File'Length;
         if CA_File'Length > 0 then
            S.CA_File (1 .. CA_File'Length) := CA_File;
         end if;
         S.Deadline         := Clock + Milliseconds (Timeout_Ms);
         S.Reused_Idle_Conn := False;
         TLS_Client.Session.Init_Session (S.TLS_Sess);

         --  Try persistent HTTP/1.1 keep-alive pool (both cleartext and TLS).
         declare
            Idle_FD    : POSIX.FD_Type;
            Idle_TLS   : TLS_Client.Session.Client_Session;
            Found_Idle : Boolean;
         begin
            Pop_Idle_Conn
              (Drv, S.Req.Host, S.Req.Port, S.Use_TLS,
               S.CA_File, S.CA_Len, Idle_FD, Idle_TLS, Found_Idle);
            if Found_Idle then
               S.FD := Idle_FD;
               if S.Use_TLS then
                  S.TLS_Sess := Idle_TLS;
               end if;
               S.Reused_Idle_Conn := True;
               Begin_Protocol_Exchange (Drv, Free_Idx, Proto_HTTP_1_1);
               Accepted := True;
               return;
            end if;
         end;

         Try_Connect_Next_Endpoint (Drv, Free_Idx, Started);
         if not Started then
            Invalidate_DNS (Drv, S.Req.Host);
            Close_Slot (Drv, S);
            return;
         end if;
      end;

      Accepted := True;
   end Submit_Request;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
      RST_Stat : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).HTTP_Conn = HTTP_Conn
         then
            Release_Slot_DNS (Drv, Drv.Slots (I));
            Close_Slot (Drv, Drv.Slots (I));
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         if Drv.H2_Pool (I).State /= H2C_Unused then
            for J in Drv.H2_Pool (I).Streams'Range loop
               if Drv.H2_Pool (I).Streams (J).Active
                 and then Drv.H2_Pool (I).Streams (J).HTTP_Conn = HTTP_Conn
               then
                  if Drv.H2_Pool (I).State in H2C_Open | H2C_Draining
                    and then not Drv.H2_Pool (I).Streams (J).Queued
                  then
                     HTTP2.Connection.Queue_RST_Stream
                       (Drv.H2_Pool (I).Conn,
                        Drv.H2_Pool (I).Streams (J).H2_Stream,
                        HTTP2.Types.Err_Cancel, RST_Stat);
                     H2_Drain_Conn_Outbound (Drv.H2_Pool (I), Drain_OK);
                     if not HTTP2.Types.Is_OK (RST_Stat)
                       or else not Drain_OK
                     then
                        null;
                     end if;
                  end if;
                  Free_Body_Buf
                    (Drv, Drv.H2_Pool (I).Streams (J).Req_Body_Idx);
                  Free_Body_Buf
                    (Drv, Drv.H2_Pool (I).Streams (J).Resp_Body_Idx);
                  Drv.H2_Pool (I).Streams (J).Active := False;
                  Drv.H2_Pool (I).Streams (J).Queued := False;
               end if;
            end loop;
         end if;
      end loop;
   end Cancel_For_HTTP_Connection;

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply)
   is
   begin
      Found := False;
      if Drv = null or else Drv.Reply_Count = 0 then
         return;
      end if;
      declare
         Q : Queued_HTTP_Reply renames Drv.Replies (Drv.Reply_Head);
      begin
         Reply.HTTP_Conn     := Q.Meta.HTTP_Conn;
         Reply.Stream_ID     := Q.Meta.Stream_ID;
         Reply.Request_Tag   := Q.Meta.Request_Tag;
         Reply.Head_Only     := Q.Meta.Head_Only;
         Reply.Outcome       := Q.Meta.Outcome;
         Reply.Resp_Body_Len := Q.Meta.Resp_Body_Len;
         if Q.Meta.Resp_Body_Len > 0 and then Q.Resp_Body_Idx > 0 then
            for I in 1 .. Q.Meta.Resp_Body_Len loop
               Reply.Resp_Body (I) :=
                 Drv.Body_Pool (Q.Resp_Body_Idx).Data (I);
            end loop;
         end if;
         Free_Body_Buf (Drv, Q.Resp_Body_Idx);
      end;
      Drv.Reply_Head  := (Drv.Reply_Head mod Max_Reply_Cap) + 1;
      Drv.Reply_Count := Drv.Reply_Count - 1;
      Found           := True;
   end Take_Completed_Reply;

   procedure Peek_Completed_Reply
     (Drv      : Driver_Access;
      Found    : out Boolean;
      Reply    : out Completed_HTTP_Reply_Access;
      Body_Buf : out Body_Bytes_Access)
   is
   begin
      if Drv = null or else Drv.Reply_Count = 0 then
         Found    := False;
         Reply    := null;
         Body_Buf := null;
         return;
      end if;
      declare
         Q : Queued_HTTP_Reply renames Drv.Replies (Drv.Reply_Head);
      begin
         Reply := Q.Meta'Access;
         if Q.Meta.Resp_Body_Len > 0 and then Q.Resp_Body_Idx > 0 then
            Body_Buf := Drv.Body_Pool (Q.Resp_Body_Idx).Data'Access;
         else
            Body_Buf := null;
         end if;
      end;
      Found := True;
   end Peek_Completed_Reply;

   procedure Consume_Completed_Reply (Drv : Driver_Access) is
   begin
      if Drv = null or else Drv.Reply_Count = 0 then
         return;
      end if;
      Free_Body_Buf (Drv, Drv.Replies (Drv.Reply_Head).Resp_Body_Idx);
      Drv.Reply_Head  := (Drv.Reply_Head mod Max_Reply_Cap) + 1;
      Drv.Reply_Count := Drv.Reply_Count - 1;
   end Consume_Completed_Reply;

   procedure Append_Poll_FDs
     (Drv     : Driver_Access;
      FDs     : in out POSIX.Poll_FD_Array;
      Count   : in out Natural;
      Map_Idx : in out HTTP2.Types.Octet_Array;
      First   : out Natural;
      Last    : out Natural)
   is
      use Interfaces.C;
      Mask : short;
   begin
      First := Count + 1;
      Last  := Count;
      if Drv = null then
         return;
      end if;

      if DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0 then
         for N in DNS_Local.Nameserver_Index loop
            if Drv.DNS_UDP_FDs (N) /= POSIX.Invalid_FD
              and then Count < FDs'Last
            then
               Count := Count + 1;
               FDs (Count) :=
                 (FD      => Drv.DNS_UDP_FDs (N),
                  Events  => POSIX.POLLIN,
                  Revents => 0);
               Map_Idx (Count) := HTTP2.Types.Octet (DNS_UDP_Map_Base + N);
               Last := Count;
            end if;
         end loop;
      end if;

      for I in Drv.Slots'Range loop
         declare
            S : Outbound_Slot renames Drv.Slots (I);
         begin
            if S.State = Slot_Resolving_DNS then
               for QT in DNS_Resolver.Types.Query_Type loop
                  declare
                     Sub : DNS_Sub_Query renames S.DNS_Sub (QT);
                     Tag : constant Positive :=
                       (if QT = DNS_Resolver.Types.Query_A
                        then DNS_TCP_A_Map_Base + I
                        else DNS_TCP_AAAA_Map_Base + I);
                  begin
                     if Sub.State = Sub_In_Flight
                       and then Sub.TCP_FD /= POSIX.Invalid_FD
                     then
                        if Sub.TCP_Connecting
                          or else Sub.TCP_Sent < Sub.TCP_Len
                        then
                           Mask := POSIX.POLLOUT;
                        else
                           Mask := POSIX.POLLIN;
                        end if;
                        if Count < FDs'Last then
                           Count := Count + 1;
                           FDs (Count) :=
                             (FD      => Sub.TCP_FD,
                              Events  => Mask,
                              Revents => 0);
                           Map_Idx (Count) := HTTP2.Types.Octet (Tag);
                           Last := Count;
                        end if;
                     end if;
                  end;
               end loop;
            elsif S.State /= Slot_Unused and then S.FD /= POSIX.Invalid_FD then
               case S.State is
                  when Slot_Connecting =>
                     Mask := POSIX.POLLOUT;
                  when Slot_TLS_Handshaking =>
                     if S.TLS_Want_Write then
                        Mask := POSIX.POLLOUT;
                     else
                        Mask := POSIX.POLLIN;
                     end if;
                  when Slot_Exchanging =>
                     if S.Tx_Sent < S.Tx_Len or else S.TLS_Want_Write then
                        Mask := short
                          (Unsigned_16 (POSIX.POLLIN)
                           or Unsigned_16 (POSIX.POLLOUT));
                     else
                        Mask := POSIX.POLLIN;
                     end if;
                  when Slot_Unused | Slot_Resolving_DNS =>
                     Mask := 0;
               end case;

               if Count < FDs'Last then
                  Count := Count + 1;
                  FDs (Count) := (FD => S.FD, Events => Mask, Revents => 0);
                  Map_Idx (Count) := HTTP2.Types.Octet (I);
                  Last := Count;
               end if;
            end if;
         end;
      end loop;

      for I in Drv.H2_Pool'Range loop
         declare
            H : H2_Conn_Slot renames Drv.H2_Pool (I);
         begin
            if H.State /= H2C_Unused and then H.FD /= POSIX.Invalid_FD then
               case H.State is
                  when H2C_Connecting =>
                     Mask := POSIX.POLLOUT;
                  when H2C_TLS_Handshaking =>
                     if H.TLS_Want_Write then
                        Mask := POSIX.POLLOUT;
                     else
                        Mask := POSIX.POLLIN;
                     end if;
                  when H2C_Open | H2C_Draining =>
                     if H.Tx_Sent < H.Tx_Len or else H.TLS_Want_Write then
                        Mask := short
                          (Unsigned_16 (POSIX.POLLIN)
                           or Unsigned_16 (POSIX.POLLOUT));
                     else
                        Mask := POSIX.POLLIN;
                     end if;
                  when H2C_Unused =>
                     Mask := 0;
               end case;

               if Count < FDs'Last then
                  Count := Count + 1;
                  FDs (Count) := (FD => H.FD, Events => Mask, Revents => 0);
                  Map_Idx (Count) := HTTP2.Types.Octet (H2_Map_Base + I);
                  Last := Count;
               end if;
            end if;
         end;
      end loop;
   end Append_Poll_FDs;

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
   is
      use type Interfaces.C.short;
      Raw_Idx  : Natural;
      Slot_Idx : Positive;
      Rev      : Interfaces.C.short;
      Conn_OK  : Boolean;
      Started  : Boolean;
      Failed   : Boolean;
   begin
      if Drv = null or else Last < First then
         return;
      end if;

      for P in First .. Last loop
         Rev := FDs (P).Revents;
         if Rev /= 0 then
            Raw_Idx := Natural (Map (P));
            if Raw_Idx > DNS_UDP_Map_Base
              and then Raw_Idx - DNS_UDP_Map_Base <=
                DNS_Local.Max_Nameservers
            then
               Step_DNS_UDP (Drv, Raw_Idx - DNS_UDP_Map_Base);
            elsif Raw_Idx > DNS_TCP_AAAA_Map_Base
              and then Raw_Idx - DNS_TCP_AAAA_Map_Base <= Max_Slots
            then
               Step_DNS_TCP
                 (Drv, Raw_Idx - DNS_TCP_AAAA_Map_Base,
                  DNS_Resolver.Types.Query_AAAA, Rev);
            elsif Raw_Idx > DNS_TCP_A_Map_Base
              and then Raw_Idx - DNS_TCP_A_Map_Base <= Max_Slots
            then
               Step_DNS_TCP
                 (Drv, Raw_Idx - DNS_TCP_A_Map_Base,
                  DNS_Resolver.Types.Query_A, Rev);
            elsif Raw_Idx > H2_Map_Base
              and then Raw_Idx - H2_Map_Base <= Max_H2_Pool
            then
               H2_Step_Conn (Drv, Raw_Idx - H2_Map_Base, Rev);
            elsif Raw_Idx in 1 .. Max_Slots then
               Slot_Idx := Raw_Idx;
               declare
                  S : Outbound_Slot renames Drv.Slots (Slot_Idx);
               begin
                  if S.State /= Slot_Unused then
                     if POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
                        Complete_Slot_Error
                          (Drv, Slot_Idx, False, Status_Protocol_Error);
                     else
                        case S.State is
                           when Slot_Connecting =>
                              POSIX.Check_Connect_Complete (S.FD, Conn_OK);
                              if Conn_OK then
                                 Start_Connected_Slot (Drv, Slot_Idx);
                              else
                                 POSIX.Close_FD (S.FD);
                                 S.Addr_Idx := S.Addr_Idx + 1;
                                 Try_Connect_Next_Endpoint
                                   (Drv, Slot_Idx, Started);
                                 if not Started then
                                    Invalidate_DNS (Drv, S.Req.Host);
                                    Complete_Slot_Error
                                      (Drv, Slot_Idx, False,
                                       Status_Protocol_Error);
                                 end if;
                              end if;

                           when Slot_TLS_Handshaking =>
                              Drive_TLS_Handshake (Drv, Slot_Idx);

                           when Slot_Exchanging =>
                              if S.Tx_Sent < S.Tx_Len
                                and then (POSIX.Event_Set (Rev, POSIX.POLLOUT)
                                          or else S.TLS_Want_Read)
                              then
                                 Try_Flush_Tx (Drv, Slot_Idx, Failed);
                              else
                                 Failed := False;
                              end if;

                              if not Failed and then S.State = Slot_Exchanging
                                and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                                          or else POSIX.Event_Set
                                                    (Rev, POSIX.POLLHUP)
                                          or else POSIX.Event_Set
                                                    (Rev, POSIX.POLLERR)
                                          or else S.TLS_Want_Write)
                              then
                                 Drive_Exchange_Read (Drv, Slot_Idx);
                              end if;

                           when Slot_Unused | Slot_Resolving_DNS =>
                              null;
                        end case;
                     end if;
                  end if;
               end;
            end if;
         end if;
      end loop;
   end Step;

   procedure Check_Timeouts (Drv : Driver_Access) is
      Now      : constant Time := Clock;
      Now_S    : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      RST_Stat : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
      Failed   : Boolean;
   begin
      if Drv = null then
         return;
      end if;

      --  Drive non-blocking DNS_Resolver retries and deadlines.
      if DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0 then
         declare
            Now_Ms  : constant DNS_Resolver.Types.Timestamp_Ms :=
              POSIX.Current_Monotonic_Ms;
            T_H     : DNS_Resolver.Client.Slot_Index;
            Act     : DNS_Resolver.Client.Resolver_Action;
            Retry_B : DNS_Resolver.Types.Octet_Array
              (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
            Retry_L : Natural;
            Hit_I   : Natural;
            Hit_QT  : DNS_Resolver.Types.Query_Type :=
              DNS_Resolver.Types.Query_A;
         begin
            for Step_N in 1 .. DNS_Resolver.Types.Max_Inflight_Queries loop
               DNS_Resolver.Client.On_Tick
                 (Drv.DNS_State, Now_Ms, T_H, Act, Retry_B, Retry_L);
               exit when Act = DNS_Resolver.Client.Action_None;

               Hit_I := 0;
               Find_Tick :
               for I in Drv.Slots'Range loop
                  if Drv.Slots (I).State = Slot_Resolving_DNS then
                     for QT in DNS_Resolver.Types.Query_Type loop
                        if Drv.Slots (I).DNS_Sub (QT).State = Sub_In_Flight
                          and then Drv.Slots (I).DNS_Sub (QT).Handle = T_H
                        then
                           Hit_I  := I;
                           Hit_QT := QT;
                           exit Find_Tick;
                        end if;
                     end loop;
                  end if;
               end loop Find_Tick;

               if Hit_I = 0 then
                  if Act = DNS_Resolver.Client.Action_Query_Failed then
                     DNS_Resolver.Client.Release_Slot (Drv.DNS_State, T_H);
                  end if;
               elsif Act = DNS_Resolver.Client.Action_Send_UDP then
                  declare
                     NS_I : constant DNS_Local.Nameserver_Index :=
                       Drv.Slots (Hit_I).DNS_NS_Idx;
                     S_OK : Boolean;
                  begin
                     if Drv.DNS_UDP_FDs (NS_I) /= POSIX.Invalid_FD then
                        POSIX.Send_UDP_Non_Blocking
                          (Drv.DNS_UDP_FDs (NS_I), Retry_B, Retry_L, S_OK);
                        pragma Unreferenced (S_OK);
                     end if;
                  end;
               elsif Act = DNS_Resolver.Client.Action_Query_Failed then
                  declare
                     Sub : DNS_Sub_Query renames
                       Drv.Slots (Hit_I).DNS_Sub (Hit_QT);
                  begin
                     DNS_Resolver.Client.Release_Slot (Drv.DNS_State, T_H);
                     POSIX.Close_FD (Sub.TCP_FD);
                     Sub.State       := Sub_Failed;
                     Sub.Fail_Reason := DNS_Resolver.Client.Fail_Timeout;
                     Sub.Fail_RCode  := 0;
                     Evaluate_Slot_DNS (Drv, Hit_I);
                  end;
               end if;
            end loop;
         end;
      end if;

      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Now >= Drv.Slots (I).Deadline
         then
            if Drv.Slots (I).State = Slot_Connecting then
               Invalidate_DNS (Drv, Drv.Slots (I).Req.Host);
            elsif Drv.Slots (I).State = Slot_Resolving_DNS then
               Release_Slot_DNS (Drv, Drv.Slots (I));
            end if;
            Complete_Slot_Error (Drv, I, True, Status_Protocol_Error);
         end if;
      end loop;

      for I in Drv.H2_Pool'Range loop
         declare
            H            : H2_Conn_Slot renames Drv.H2_Pool (I);
            Conn_Expired : Boolean := False;
         begin
            if H.State /= H2C_Unused then
               for J in H.Streams'Range loop
                  if H.Streams (J).Active
                    and then Now >= H.Streams (J).Deadline
                  then
                     if H.State in H2C_Connecting | H2C_TLS_Handshaking then
                        Invalidate_DNS (Drv, H.Host);
                        Conn_Expired := True;
                     elsif H.State in H2C_Open | H2C_Draining
                       and then not H.Streams (J).Queued
                     then
                        HTTP2.Connection.Queue_RST_Stream
                          (H.Conn, H.Streams (J).H2_Stream,
                           HTTP2.Types.Err_Cancel, RST_Stat);
                        if HTTP2.Types.Is_OK (RST_Stat) then
                           H2_Drain_Conn_Outbound (H, Drain_OK);
                           if Drain_OK and then H.Tx_Sent < H.Tx_Len then
                              H2_Try_Flush_Tx (Drv, I, Failed);
                              if Failed then
                                 exit;
                              end if;
                           end if;
                        end if;
                     end if;
                     if H.State /= H2C_Unused and then H.Streams (J).Active
                     then
                        H2_Complete_Stream_Error
                          (Drv, I, J, True, Status_Protocol_Error);
                     end if;
                  end if;
               end loop;

               if Conn_Expired
                 and then H.State in H2C_Connecting | H2C_TLS_Handshaking
                 and then H2_Active_Stream_Count (H) = 0
               then
                  H2_Close_Conn_Transport (Drv, H);
               elsif H.State = H2C_Open
                 and then H2_Active_Stream_Count (H) = 0
                 and then Now_S - H.Last_Used > Idle_TTL_S
               then
                  H2_Close_Conn_Transport (Drv, H);
               end if;
            end if;
         end;
      end loop;
   end Check_Timeouts;

   procedure Shutdown_And_Close_All (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused then
            Release_Slot_DNS (Drv, Drv.Slots (I));
            Close_Slot (Drv, Drv.Slots (I));
         end if;
      end loop;
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      for I in Drv.Idle_Pool'Range loop
         if Drv.Idle_Pool (I).Occupied then
            Close_Idle_Entry (Drv.Idle_Pool (I));
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         if Drv.H2_Pool (I).State /= H2C_Unused then
            H2_Close_Conn_Transport (Drv, Drv.H2_Pool (I));
         end if;
      end loop;
      for I in Drv.Replies'Range loop
         Free_Body_Buf (Drv, Drv.Replies (I).Resp_Body_Idx);
      end loop;
      Drv.Reply_Count := 0;
   end Shutdown_And_Close_All;

end HTTP2_Webserver.HTTP_Client_Driver;
