--  Implementation of HTTP2_Webserver.HTTP_Client_Driver (SPARK_Mode => Off).

with Interfaces.C;
with TLS_Client.Types;
with PG_Wire.Types;
with TTL_Cache.Types;
with HTTP2_Webserver.Server_Logic;

package body HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => Off
is
   use Interfaces;
   use HTTP_Client.Types;
   use HTTP2_Webserver.Workflow;
   use HTTP2_Webserver.HTTP_Client_Logic;
   use type DNS_Resolver.Types.Address_Kind;
   use type DNS_Resolver.Types.Query_Type;
   use type DNS_Resolver.Client.Resolver_Action;
   use type HTTP2.Types.Stream_ID;
   use type TLS_Client.Types.Status_Code;
   use type TLS_Client.Types.Session_State;
   use type TLS_Client.Types.Negotiated_ALPN;
   use type TTL_Cache.Types.Lookup_Status;
   use type POSIX.FD_Type;

   function To_Poll_Mask (I : Poll_Interest) return Interfaces.C.short;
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
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      QT       : DNS_Resolver.Types.Query_Type);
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

   --  Persistent multiplexed HTTP/2 connection pool I/O shell helpers.
   procedure H2_Close_Conn_Transport
     (Drv : Driver_Access;
      H   : in out H2_Conn_Slot);
   procedure H2_Fail_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Err   : Client_Status);
   procedure H2_Try_Flush_Tx
     (Drv    : Driver_Access;
      H_Idx  : Positive;
      Failed : out Boolean);
   procedure H2_Apply_Actions
     (Drv     : Driver_Access;
      H_Idx   : Positive;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : out Boolean);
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

   function To_Poll_Mask (I : Poll_Interest) return Interfaces.C.short is
      use Interfaces.C;
   begin
      case I is
         when Poll_None       => return 0;
         when Poll_Read       => return POSIX.POLLIN;
         when Poll_Write      => return POSIX.POLLOUT;
         when Poll_Read_Write =>
            return short (Unsigned_16 (POSIX.POLLIN)
                          or Unsigned_16 (POSIX.POLLOUT));
      end case;
   end To_Poll_Mask;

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
               if Is_Idle_Expired
                    (E.Occupied, Now_S, E.Last_Used, Idle_TTL_S)
               then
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
      if Drv = null then
         Idx := 0;
         return;
      end if;
      H2_Pool_Machine.Alloc_Body_Buf (Drv.Body_Pool, Idx);
   end Alloc_Body_Buf;

   procedure Free_Body_Buf
     (Drv : Driver_Access;
      Idx : in out Body_Pool_Index)
   is
   begin
      if Drv /= null then
         H2_Pool_Machine.Free_Body_Buf (Drv.Body_Pool, Idx);
      else
         Idx := 0;
      end if;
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
         POSIX.Close_FD (S.DNS_TCP_FDs (QT));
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
      S.DNS_Job.Active   := False;
      S.Addrs            := POSIX.Empty_DNS_List;
      S.Addr_Idx         := 1;
   end Close_Slot;

   procedure Release_Slot_DNS
     (Drv : Driver_Access;
      S   : in out Outbound_Slot)
   is
   begin
      if Drv /= null then
         DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, S.DNS_Job);
      end if;
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (S.DNS_TCP_FDs (QT));
      end loop;
      S.DNS_Job.Active := False;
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
      S         : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Now_Ms    : constant DNS_Resolver.Types.Timestamp_Ms :=
        POSIX.Current_Monotonic_Ms;
      UDP_OK    : Boolean;
      Packets   : DNS_Coordinator.UDP_Packet_Array;
      Lens      : DNS_Coordinator.Query_Len_Array;
      Prepared  : DNS_Coordinator.Query_Bool_Array;
      Any_Ready : Boolean;
      S_OK      : Boolean;
      Any_Sent  : Boolean := False;
   begin
      Started := False;
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (S.DNS_TCP_FDs (QT));
      end loop;

      if Drv.DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      end if;
      if Drv.DNS_NS_List.Count = 0
        or else S.DNS_Job.Cand_Idx > S.DNS_Job.Cands.Count
      then
         DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, S.DNS_Job);
         S.DNS_Job.Active := False;
         return;
      end if;

      --  Skip any nameserver whose UDP socket cannot be opened (e.g. IPv6 NS
      --  in an IPv4-only container).
      loop
         Ensure_DNS_UDP_Socket (Drv, S.DNS_Job.NS_Idx, UDP_OK);
         exit when UDP_OK;
         if S.DNS_Job.NS_Idx >= Drv.DNS_NS_List.Count then
            DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, S.DNS_Job);
            S.DNS_Job.Active := False;
            return;
         end if;
         S.DNS_Job.NS_Idx := S.DNS_Job.NS_Idx + 1;
      end loop;

      DNS_Coordinator.Prepare_UDP_Attempt
        (Resolver    => Drv.DNS_State,
         Job         => S.DNS_Job,
         Next_ID     => Drv.DNS_Next_ID,
         Now_Ms      => Now_Ms,
         Packets     => Packets,
         Packet_Lens => Lens,
         Prepared    => Prepared,
         Any_Ready   => Any_Ready);

      if Any_Ready then
         for QT in DNS_Resolver.Types.Query_Type loop
            if Prepared (QT) then
               POSIX.Send_UDP_Non_Blocking
                 (Drv.DNS_UDP_FDs (S.DNS_Job.NS_Idx),
                  Packets (QT), Lens (QT), S_OK);
               if S_OK then
                  Any_Sent := True;
               else
                  DNS_Coordinator.On_UDP_Send_Failed
                    (Drv.DNS_State, S.DNS_Job, QT);
               end if;
            end if;
         end loop;
      end if;

      S.DNS_Job.Active := Any_Sent;
      Started          := Any_Sent;
   end Start_Slot_DNS_Attempt;

   procedure Begin_Slot_DNS_TCP
     (Drv      : Driver_Access;
      Slot_Idx : Positive;
      QT       : DNS_Resolver.Types.Query_Type)
   is
      S       : Outbound_Slot renames Drv.Slots (Slot_Idx);
      NS_Ep   : POSIX.Resolved_Endpoint := POSIX.Empty_Endpoint;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      POSIX.Close_FD (S.DNS_TCP_FDs (QT));

      if S.DNS_Job.NS_Idx > Drv.DNS_NS_List.Count then
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, S.DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      declare
         NS : DNS_Local.Nameserver_Entry renames
           Drv.DNS_NS_List.Items (S.DNS_Job.NS_Idx);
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
           (NS_Ep, NS.Port, S.DNS_TCP_FDs (QT), In_Prog, Conn_OK);
      end;

      if not Conn_OK then
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, S.DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      S.DNS_Job.Subs (QT).TCP_Connecting := In_Prog;
   end Begin_Slot_DNS_TCP;

   procedure Evaluate_Slot_DNS
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S           : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Outcome     : DNS_Eval_Outcome;
      Merged      : DNS_Local.Merged_Endpoint_List;
      TTL_Sec     : Integer_64;
      Was_Timeout : Boolean;
      Addrs       : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Ep          : POSIX.Resolved_Endpoint;
      DNS_Key     : TTL_Cache.Types.Cache_Key;
      Key_OK      : Boolean;
      Now_Sec     : Integer_64;
      Started     : Boolean;
      Use_H2      : constant Boolean := S.Use_H2_After_DNS;
   begin
      if S.State /= Slot_Resolving_DNS then
         return;
      end if;

      DNS_Coordinator.Evaluate_Job
        (Resolver        => Drv.DNS_State,
         Job             => S.DNS_Job,
         NS_Count        => Drv.DNS_NS_List.Count,
         Default_TTL_S   => Drv.DNS_TTL_S,
         Outcome         => Outcome,
         Merged          => Merged,
         Effective_TTL_S => TTL_Sec,
         Was_Timeout     => Was_Timeout);

      case Outcome is
         when DNS_Wait =>
            return;

         when DNS_Resolved =>
            for QT in DNS_Resolver.Types.Query_Type loop
               POSIX.Close_FD (S.DNS_TCP_FDs (QT));
            end loop;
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
                     DNS_Cache_Table.Put
                       (Drv.DNS_Cache, DNS_Key, Addrs,
                        Now_Sec, TTL_Sec, P_Stat);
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
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
            end if;
            return;

         when DNS_Next_NS =>
            Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
            if Started then
               return;
            end if;
            if S.DNS_Job.Cand_Idx < S.DNS_Job.Cands.Count then
               S.DNS_Job.Cand_Idx := S.DNS_Job.Cand_Idx + 1;
               S.DNS_Job.NS_Idx   := 1;
               S.DNS_Job.Active   := True;
               Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
               if Started then
                  return;
               end if;
            end if;

         when DNS_Next_Candidate =>
            Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
            if Started then
               return;
            end if;

         when DNS_Exhausted =>
            null;
      end case;

      Release_Slot_DNS (Drv, S);
      Complete_Slot_Error
        (Drv, Slot_Idx, Was_Timeout, Status_Protocol_Error);
   end Evaluate_Slot_DNS;

   procedure Step_DNS_UDP
     (Drv    : Driver_Access;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index)
   is
      Dgram         : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
      Got           : Natural;
      WBlock        : Boolean;
      IO_OK         : Boolean;
      Now_Ms        : DNS_Resolver.Types.Timestamp_Ms;
      Matched       : Boolean;
      M_Handle      : DNS_Resolver.Client.Slot_Index;
      Act           : DNS_Resolver.Client.Resolver_Action;
      TCP_Frame     : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size);
      TCP_Len       : Natural;
      Target_Idx    : Natural;
      Target_QT     : DNS_Resolver.Types.Query_Type :=
        DNS_Resolver.Types.Query_A;
      Found_Sub     : Boolean;
      Need_Open_TCP : Boolean;
      Need_Eval     : Boolean;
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
            for I in Drv.Slots'Range loop
               if Drv.Slots (I).State = Slot_Resolving_DNS then
                  DNS_Coordinator.Find_Matching_Sub
                    (Drv.Slots (I).DNS_Job, M_Handle, Found_Sub, Target_QT);
                  if Found_Sub then
                     Target_Idx := I;
                     exit;
                  end if;
               end if;
            end loop;

            if Target_Idx = 0 then
               DNS_Resolver.Client.Release_Slot (Drv.DNS_State, M_Handle);
            else
               DNS_Coordinator.On_Sub_UDP_Action
                 (Resolver      => Drv.DNS_State,
                  Job           => Drv.Slots (Target_Idx).DNS_Job,
                  QT            => Target_QT,
                  Act           => Act,
                  TCP_Frame     => TCP_Frame,
                  TCP_Len       => TCP_Len,
                  Need_Open_TCP => Need_Open_TCP,
                  Need_Eval     => Need_Eval);
               if Need_Open_TCP then
                  Begin_Slot_DNS_TCP (Drv, Target_Idx, Target_QT);
               elsif Need_Eval then
                  Evaluate_Slot_DNS (Drv, Target_Idx);
               end if;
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
      use type DNS_Coordinator.DNS_Sub_State;
      S              : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Sub            : DNS_Coordinator.DNS_Sub_Core renames
        S.DNS_Job.Subs (QT);
      Conn_OK        : Boolean;
      Sent           : Natural;
      Got            : Natural;
      EOF_F          : Boolean;
      WBlock         : Boolean;
      IO_OK          : Boolean;
      Rx_Buf         : DNS_Resolver.Types.Octet_Array
        (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size);
      Need_Close_TCP : Boolean;
      Need_Eval      : Boolean;

      procedure Fail_Sub_TCP;
      procedure Fail_Sub_TCP is
      begin
         POSIX.Close_FD (S.DNS_TCP_FDs (QT));
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, S.DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
      end Fail_Sub_TCP;
   begin
      if S.State /= Slot_Resolving_DNS
        or else Sub.State /= DNS_Coordinator.Sub_In_Flight
        or else S.DNS_TCP_FDs (QT) = POSIX.Invalid_FD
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
         POSIX.Check_Connect_Complete (S.DNS_TCP_FDs (QT), Conn_OK);
         if not Conn_OK then
            Fail_Sub_TCP;
            return;
         end if;
         Sub.TCP_Connecting := False;
      end if;

      if Sub.TCP_Sent < Sub.TCP_Len then
         POSIX.Write_DNS_Non_Blocking
           (S.DNS_TCP_FDs (QT),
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
           (S.DNS_TCP_FDs (QT), Rx_Buf, Got, EOF_F, WBlock, IO_OK);
         if not IO_OK or else (EOF_F and then Got = 0) then
            Fail_Sub_TCP;
            return;
         end if;

         if Got > 0 then
            DNS_Coordinator.On_Sub_TCP_Data
              (Resolver       => Drv.DNS_State,
               Job            => S.DNS_Job,
               QT             => QT,
               Input          => Rx_Buf (1 .. Got),
               Need_Close_TCP => Need_Close_TCP,
               Need_Eval      => Need_Eval);
            if Need_Close_TCP then
               POSIX.Close_FD (S.DNS_TCP_FDs (QT));
            end if;
            if Need_Eval then
               Evaluate_Slot_DNS (Drv, Slot_Idx);
            end if;
         end if;
      end if;
   end Step_DNS_TCP;

   procedure Enqueue_Error_Reply_Direct
     (Drv         : Driver_Access;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : Client_Status)
   is
   begin
      H2_Pool_Machine.Enqueue_Error_Reply
        (Drv.Reply_Q, HTTP_Conn, Stream_ID, Request_Tag,
         Head_Only, Timed_Out, Err);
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
   begin
      H2_Pool_Machine.Enqueue_Success_Reply
        (Drv.Reply_Q, Drv.Body_Pool, HTTP_Conn, Stream_ID, Request_Tag,
         Head_Only, Resp_Head, Resp_Body_Idx, Body_Len);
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
      case Classify_TLS_Status (TLS_Stat) is
         when TLS_Done =>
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
         when TLS_Want_Read =>
            S.TLS_Want_Read  := True;
            S.TLS_Want_Write := False;
         when TLS_Want_Write =>
            S.TLS_Want_Read  := False;
            S.TLS_Want_Write := True;
         when TLS_Failed =>
            Complete_Slot_Error (Drv, Slot_Idx, False, Status_Protocol_Error);
      end case;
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
            case Classify_TLS_Status (TLS_Stat) is
               when TLS_Done =>
                  S.Tx_Sent        := S.Tx_Sent + Sent;
                  S.TLS_Want_Read  := False;
                  S.TLS_Want_Write := False;
               when TLS_Want_Read =>
                  S.TLS_Want_Read  := True;
                  S.TLS_Want_Write := False;
                  return;
               when TLS_Want_Write =>
                  S.TLS_Want_Read  := False;
                  S.TLS_Want_Write := True;
                  return;
               when TLS_Failed =>
                  Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
                  if Retried then
                     return;
                  end if;
                  Failed := True;
                  Complete_Slot_Error
                    (Drv, Slot_Idx, False, Status_Protocol_Error);
                  return;
            end case;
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
   --  Persistent Multiplexed HTTP/2 (h2c & TLS) Connection Pool (Thin Shell)
   --  ========================================================================

   procedure H2_Close_Conn_Transport
     (Drv : Driver_Access;
      H   : in out H2_Conn_Slot)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if H.Core.Use_TLS
        and then TLS_Client.Session.State (H.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (H.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      TLS_Client.Session.Init_Session (H.TLS_Sess);
      POSIX.Close_FD (H.FD);
      H.TLS_Want_Read  := False;
      H.TLS_Want_Write := False;
      H.Addrs          := POSIX.Empty_DNS_List;
      H.Addr_Idx       := 1;
      H2_Pool_Machine.Reset_Conn_Core (H.Core, Drv.Body_Pool);
   end H2_Close_Conn_Transport;

   procedure H2_Fail_Conn
     (Drv   : Driver_Access;
      H_Idx : Positive;
      Err   : Client_Status)
   is
      H    : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Host : constant Bounded_Host := H.Core.Host;
   begin
      H2_Pool_Machine.Fail_All_Streams_And_Reset
        (H.Core, Drv.Body_Pool, Drv.Reply_Q, Err);
      Invalidate_DNS (Drv, Host);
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
      while H.Core.Tx_Sent < H.Core.Tx_Len loop
         Rem_Bytes := H.Core.Tx_Len - H.Core.Tx_Sent;
         if H.Core.Use_TLS then
            for I in 1 .. Rem_Bytes loop
               TLS_Tx (I) := H.Core.Tx_Buf (H.Core.Tx_Sent + I);
            end loop;
            TLS_Client.Session.Write
              (H.TLS_Sess, TLS_Tx (1 .. Rem_Bytes), Sent, TLS_Stat);
            case Classify_TLS_Status (TLS_Stat) is
               when TLS_Done =>
                  H.Core.Tx_Sent   := H.Core.Tx_Sent + Sent;
                  H.TLS_Want_Read  := False;
                  H.TLS_Want_Write := False;
               when TLS_Want_Read =>
                  H.TLS_Want_Read  := True;
                  H.TLS_Want_Write := False;
                  return;
               when TLS_Want_Write =>
                  H.TLS_Want_Read  := False;
                  H.TLS_Want_Write := True;
                  return;
               when TLS_Failed =>
                  Failed := True;
                  H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
                  return;
            end case;
         else
            POSIX.Write_Non_Blocking
              (H.FD, H.Core.Tx_Buf (H.Core.Tx_Sent + 1 .. H.Core.Tx_Len),
               Rem_Bytes, Sent, WBlock, IO_OK);
            if not IO_OK then
               Failed := True;
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            elsif WBlock or else Sent = 0 then
               return;
            else
               H.Core.Tx_Sent := H.Core.Tx_Sent + Sent;
            end if;
         end if;
      end loop;
      H.Core.Tx_Len  := 0;
      H.Core.Tx_Sent := 0;
   end H2_Try_Flush_Tx;

   procedure H2_Apply_Actions
     (Drv     : Driver_Access;
      H_Idx   : Positive;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : out Boolean)
   is
      H : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
   begin
      Failed := False;
      if Actions.Need_Invalidate_DNS then
         Invalidate_DNS (Drv, H.Core.Host);
      end if;
      if Actions.Need_Fail_Conn then
         Failed := True;
         H2_Fail_Conn (Drv, H_Idx, Actions.Fail_Err);
         return;
      end if;
      if Actions.Need_Close_Conn then
         H2_Close_Conn_Transport (Drv, H);
         return;
      end if;
      if Actions.Need_Flush_Tx and then H.Core.Tx_Sent < H.Core.Tx_Len then
         H2_Try_Flush_Tx (Drv, H_Idx, Failed);
      end if;
   end H2_Apply_Actions;

   procedure H2_Enter_Open
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H       : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
   begin
      H2_Pool_Machine.Enter_Open
        (H       => H.Core,
         Pool    => Drv.Body_Pool,
         Q       => Drv.Reply_Q,
         Now_S   => POSIX.Current_Monotonic_Seconds,
         Actions => Actions);
      H2_Apply_Actions (Drv, H_Idx, Actions, Failed);
      pragma Unreferenced (Failed);
   end H2_Enter_Open;

   procedure H2_Drive_TLS_Handshake
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      TLS_Client.Session.Handshake (H.TLS_Sess, TLS_Stat);
      case Classify_TLS_Status (TLS_Stat) is
         when TLS_Done =>
            H.TLS_Want_Read  := False;
            H.TLS_Want_Write := False;
            H2_Enter_Open (Drv, H_Idx);
         when TLS_Want_Read =>
            H.TLS_Want_Read  := True;
            H.TLS_Want_Write := False;
         when TLS_Want_Write =>
            H.TLS_Want_Read  := False;
            H.TLS_Want_Write := True;
         when TLS_Failed =>
            H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
      end case;
   end H2_Drive_TLS_Handshake;

   procedure H2_Start_Connected
     (Drv   : Driver_Access;
      H_Idx : Positive)
   is
      H        : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      if H.Core.Use_TLS then
         declare
            Host_Str : constant String := Unbracket_Host (H.Core.Host);
         begin
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str) then
               H2_Fail_Conn (Drv, H_Idx, Status_Invalid_Request);
               return;
            end if;
            TLS_Client.Session.Open
              (S           => H.TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD (H.FD),
               Server_Name => Host_Str,
               CA_File     => H.Core.CA_File (1 .. H.Core.CA_Len),
               Status      => TLS_Stat,
               ALPN        => TLS_Client.Types.ALPN_H2);
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
            H.Core.State := H2C_TLS_Handshaking;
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
           (H.Addrs.Items (H.Addr_Idx), H.Core.Port, FD, In_Prog, Conn_OK);
         if Conn_OK then
            H.FD := FD;
            if In_Prog then
               H.Core.State := H2C_Connecting;
            else
               H2_Start_Connected (Drv, H_Idx);
            end if;
            Started := True;
            return;
         end if;
         H.Addr_Idx := H.Addr_Idx + 1;
      end loop;
   end H2_Try_Connect_Next;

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
      Overflow : Boolean;
      Actions  : H2_Pool_Machine.H2_Step_Actions;
      Failed   : Boolean;
   begin
      loop
         exit when H.Core.State not in H2C_Open | H2C_Draining;
         if H.Core.Use_TLS then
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
            Invalidate_DNS (Drv, H.Core.Host);
            if H2_Pool_Machine.Active_Stream_Count (H.Core) = 0 then
               H2_Close_Conn_Transport (Drv, H);
            else
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
            end if;
            return;
         elsif N_Read > 0 then
            H2_Pool_Machine.Append_Rx_Bytes (H.Core, Rx_Tmp, N_Read, Overflow);
            if Overflow then
               H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
               return;
            end if;
            H2_Pool_Machine.Process_Frames
              (H       => H.Core,
               Pool    => Drv.Body_Pool,
               Q       => Drv.Reply_Q,
               Now_S   => POSIX.Current_Monotonic_Seconds,
               Actions => Actions);
            H2_Apply_Actions (Drv, H_Idx, Actions, Failed);
            if Failed then
               return;
            end if;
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
      if H.Core.State = H2C_Unused then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
         return;
      end if;

      case H.Core.State is
         when H2C_Connecting =>
            POSIX.Check_Connect_Complete (H.FD, Conn_OK);
            if Conn_OK then
               H2_Start_Connected (Drv, H_Idx);
            else
               POSIX.Close_FD (H.FD);
               H.Addr_Idx := H.Addr_Idx + 1;
               H2_Try_Connect_Next (Drv, H_Idx, Started);
               if not Started then
                  Invalidate_DNS (Drv, H.Core.Host);
                  H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               end if;
            end if;

         when H2C_TLS_Handshaking =>
            H2_Drive_TLS_Handshake (Drv, H_Idx);

         when H2C_Open | H2C_Draining =>
            if H.Core.Tx_Sent < H.Core.Tx_Len
              and then (POSIX.Event_Set (Rev, POSIX.POLLOUT)
                        or else H.TLS_Want_Read)
            then
               H2_Try_Flush_Tx (Drv, H_Idx, Failed);
            else
               Failed := False;
            end if;

            if not Failed
              and then H.Core.State in H2C_Open | H2C_Draining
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
      Use_TLS : constant Boolean := (Req.Scheme = Scheme_HTTPS);
      H_Idx   : Natural := 0;
      S_Idx   : Natural := 0;
      Reused  : Boolean := False;
      Free_H  : Natural := 0;
      Evict_H : Natural := 0;
      Oldest  : Integer_64 := Integer_64'Last;
      Started : Boolean;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
      Own_Idx : Body_Pool_Index := 0;
   begin
      Accepted := False;

      --  1. Try to reuse/multiplex on an existing H2 connection to same peer.
      for I in Drv.H2_Pool'Range loop
         declare
            H : H2_Conn_Slot renames Drv.H2_Pool (I);
         begin
            if H.Core.State = H2C_Unused then
               if Free_H = 0 then
                  Free_H := I;
               end if;
            elsif H.Core.State in H2C_Connecting
                                | H2C_TLS_Handshaking
                                | H2C_Open
              and then Same_Host_Port_TLS
                         (H.Core.Host, H.Core.Port, H.Core.Use_TLS,
                          H.Core.CA_File, H.Core.CA_Len,
                          Req.Host, Req.Port, Use_TLS, CA_File, CA_File'Length)
              and then H.Core.Next_Stream_ID < HTTP2.Types.Stream_ID'Last - 4
            then
               for J in H.Core.Streams'Range loop
                  if not H.Core.Streams (J).Active then
                     H_Idx  := I;
                     S_Idx  := J;
                     Reused := True;
                     exit;
                  end if;
               end loop;
               exit when H_Idx /= 0;
            elsif H.Core.State = H2C_Open
              and then H2_Pool_Machine.Active_Stream_Count (H.Core) = 0
              and then H.Core.Last_Used < Oldest
            then
               Oldest  := H.Core.Last_Used;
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
         H : H2_Conn_Slot renames Drv.H2_Pool (H_Idx);
      begin
         H2_Pool_Machine.Init_Stream_Slot
           (H             => H.Core,
            S_Idx         => H2_Pool_Machine.H2_Stream_Index (S_Idx),
            HTTP_Conn     => HTTP_Conn,
            Req_Stream_ID => Stream_ID,
            Request_Tag   => Request_Tag,
            Head_Only     => Head_Only,
            Reused_Conn   => Reused,
            Req           => Req,
            Req_Body_Idx  => Own_Idx,
            Req_Body_Len  => Req_Body_Len,
            Deadline_Ms   => Server_Logic.Compute_Deadline_Ms
              (POSIX.Current_Monotonic_Ms, Timeout_Ms));

         if Reused then
            Drv.H2_Reuse_Cnt := Drv.H2_Reuse_Cnt + 1;
            if H.Core.State = H2C_Open then
               H2_Pool_Machine.Queue_Stream_Request
                 (H       => H.Core,
                  S_Idx   => H2_Pool_Machine.H2_Stream_Index (S_Idx),
                  Pool    => Drv.Body_Pool,
                  Q       => Drv.Reply_Q,
                  Now_S   => POSIX.Current_Monotonic_Seconds,
                  Actions => Actions);
               H2_Apply_Actions (Drv, H_Idx, Actions, Failed);
               if Failed then
                  Accepted := True;
                  return;
               end if;
            end if;
            Accepted := True;
            return;
         end if;

         H2_Pool_Machine.Init_New_Conn_Core
           (H       => H.Core,
            Host    => Req.Host,
            Port    => Req.Port,
            Use_TLS => Use_TLS,
            CA_File => CA_File,
            Now_S   => POSIX.Current_Monotonic_Seconds);
         H.Addrs          := Addrs;
         H.Addr_Idx       := 1;
         H.FD             := POSIX.Invalid_FD;
         H.TLS_Want_Read  := False;
         H.TLS_Want_Write := False;
         TLS_Client.Session.Init_Session (H.TLS_Sess);

         H2_Try_Connect_Next (Drv, H_Idx, Started);
         if not Started then
            Invalidate_DNS (Drv, H.Core.Host);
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
            Drv.Slots (I).DNS_TCP_FDs (QT) := POSIX.Invalid_FD;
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
         Drv.H2_Pool (I).FD := POSIX.Invalid_FD;
         H2_Pool_Machine.Reset_Conn_Core (Drv.H2_Pool (I).Core, Drv.Body_Pool);
      end loop;
      Drv.H2_Reuse_Cnt  := 0;
      Drv.Reply_Q.Head  := 1;
      Drv.Reply_Q.Count := 0;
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
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            Count := Count +
              H2_Pool_Machine.Active_Stream_Count (Drv.H2_Pool (I).Core);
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
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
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
     (Drv               : Driver_Access;
      HTTP_Conn         : Positive;
      Stream_ID         : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag       : Request_Tag_Type;
      Head_Only         : Boolean;
      Req               : HTTP_Client.Types.Request_Spec;
      Req_Body          : HTTP2.Types.Octet_Array;
      Req_Body_Len      : Natural;
      Proto_Pref        : Outbound_Protocol_Pref := Prefer_Auto_ALPN;
      Timeout_Ms        : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_Timeout_Ms;
      CA_File           : String := "";
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context :=
        HTTP2_Webserver.Traceparent.Empty_Trace_Context;
      Accepted          : out Boolean;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate :=
        HTTP2_Webserver.Traceparent.Empty_Tracestate)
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

      --  Propagate W3C traceparent (child span from /dev/urandom) and
      --  forward tracestate unchanged when Parent_Trace is valid.
      if Traceparent.Is_Valid_Context (Parent_Trace) then
         declare
            Rand_Raw   : PG_Wire.Types.Octet_Array
              (1 .. Traceparent.Span_ID_Bytes_Len) := [others => 0];
            Span_Bytes : Traceparent.Span_ID_Bytes := [others => 0];
            Rand_OK    : Boolean := False;
            TP_OK      : Boolean;
            TS_OK      : Boolean;
         begin
            if not Has_Header (Out_Req.Headers, "traceparent") then
               POSIX.Read_Random_Bytes (Rand_Raw, Rand_OK);
               if Rand_OK then
                  for I in 1 .. Traceparent.Span_ID_Bytes_Len loop
                     Span_Bytes (I) := HTTP2.Types.Octet (Rand_Raw (I));
                  end loop;
               end if;
            end if;
            Prepare_Outbound_Trace
              (Req               => Out_Req,
               Parent_Trace      => Parent_Trace,
               Parent_Tracestate => Parent_Tracestate,
               Span_Entropy      => Span_Bytes,
               Has_Entropy       => Rand_OK,
               Traceparent_OK    => TP_OK,
               Tracestate_OK     => TS_OK);
            pragma Unreferenced (TP_OK, TS_OK);
         end;
      end if;

      --  Also route HTTPS Prefer_Auto_ALPN onto an already-open H2 TLS conn.
      if not Use_H2
        and then Req.Scheme = Scheme_HTTPS
        and then Proto_Pref = Prefer_Auto_ALPN
      then
         for I in Drv.H2_Pool'Range loop
            if Drv.H2_Pool (I).Core.State = H2C_Open
              and then Same_Host_Port_TLS
                         (Drv.H2_Pool (I).Core.Host, Drv.H2_Pool (I).Core.Port,
                          Drv.H2_Pool (I).Core.Use_TLS,
                          Drv.H2_Pool (I).Core.CA_File,
                          Drv.H2_Pool (I).Core.CA_Len,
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
                  S.Deadline_Ms      := Server_Logic.Compute_Deadline_Ms
                    (POSIX.Current_Monotonic_Ms, Timeout_Ms);
                  S.Timeout_Ms       := Timeout_Ms;
                  S.Reused_Idle_Conn := False;
                  S.Use_H2_After_DNS := Use_H2;
                  DNS_Coordinator.Init_Job (S.DNS_Job, Cands);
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
         S.Deadline_Ms      := Server_Logic.Compute_Deadline_Ms
           (POSIX.Current_Monotonic_Ms, Timeout_Ms);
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

   procedure Cancel_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Need_Tx : Boolean;
      Failed  : Boolean;
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).HTTP_Conn = HTTP_Conn
           and then Drv.Slots (I).Stream_ID = Stream_ID
         then
            Release_Slot_DNS (Drv, Drv.Slots (I));
            Close_Slot (Drv, Drv.Slots (I));
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         H2_Pool_Machine.Cancel_Streams
           (H         => Drv.H2_Pool (I).Core,
            Pool      => Drv.Body_Pool,
            HTTP_Conn => HTTP_Conn,
            Match_SID => True,
            Stream_ID => Stream_ID,
            Need_Tx   => Need_Tx);
         if Need_Tx then
            H2_Try_Flush_Tx (Drv, I, Failed);
            exit when Failed;
         end if;
      end loop;
   end Cancel_For_Stream;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
      Need_Tx : Boolean;
      Failed  : Boolean;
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
         H2_Pool_Machine.Cancel_Streams
           (H         => Drv.H2_Pool (I).Core,
            Pool      => Drv.Body_Pool,
            HTTP_Conn => HTTP_Conn,
            Match_SID => False,
            Stream_ID => 1,
            Need_Tx   => Need_Tx);
         if Need_Tx then
            H2_Try_Flush_Tx (Drv, I, Failed);
            exit when Failed;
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
      if Drv = null or else Drv.Reply_Q.Count = 0 then
         return;
      end if;
      declare
         Q : Queued_HTTP_Reply renames Drv.Reply_Q.Replies (Drv.Reply_Q.Head);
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
      end;
      H2_Pool_Machine.Consume_Completed_Reply (Drv.Reply_Q, Drv.Body_Pool);
      Found := True;
   end Take_Completed_Reply;

   procedure Peek_Completed_Reply
     (Drv      : Driver_Access;
      Found    : out Boolean;
      Reply    : out Completed_HTTP_Reply_Access;
      Body_Buf : out Body_Bytes_Access)
   is
   begin
      if Drv = null or else Drv.Reply_Q.Count = 0 then
         Found    := False;
         Reply    := null;
         Body_Buf := null;
         return;
      end if;
      declare
         Q : Queued_HTTP_Reply renames Drv.Reply_Q.Replies (Drv.Reply_Q.Head);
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
      if Drv = null then
         return;
      end if;
      H2_Pool_Machine.Consume_Completed_Reply (Drv.Reply_Q, Drv.Body_Pool);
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
                     Int : constant Poll_Interest :=
                       DNS_Coordinator.Sub_TCP_Poll_Interest
                         (S.DNS_Job.Subs (QT),
                          S.DNS_TCP_FDs (QT) /= POSIX.Invalid_FD);
                     Tag : constant Positive :=
                       (if QT = DNS_Resolver.Types.Query_A
                        then DNS_TCP_A_Map_Base + I
                        else DNS_TCP_AAAA_Map_Base + I);
                  begin
                     if Int /= Poll_None and then Count < FDs'Last then
                        Mask  := To_Poll_Mask (Int);
                        Count := Count + 1;
                        FDs (Count) :=
                          (FD      => S.DNS_TCP_FDs (QT),
                           Events  => Mask,
                           Revents => 0);
                        Map_Idx (Count) := HTTP2.Types.Octet (Tag);
                        Last := Count;
                     end if;
                  end;
               end loop;
            elsif S.State /= Slot_Unused and then S.FD /= POSIX.Invalid_FD then
               Mask := To_Poll_Mask
                 (Slot_Poll_Interest
                    (S.State, S.Tx_Sent < S.Tx_Len, S.TLS_Want_Write));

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
            if H.Core.State /= H2C_Unused and then H.FD /= POSIX.Invalid_FD
            then
               Mask := To_Poll_Mask
                 (H2_Poll_Interest
                    (H.Core.State,
                     H.Core.Tx_Sent < H.Core.Tx_Len,
                     H.TLS_Want_Write));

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
      Now_Ms  : constant Unsigned_64 := POSIX.Current_Monotonic_Ms;
      Now_S   : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
   begin
      if Drv = null then
         return;
      end if;

      --  Drive non-blocking DNS_Resolver retries and deadlines.
      if DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0 then
         declare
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
               for I in Drv.Slots'Range loop
                  if Drv.Slots (I).State = Slot_Resolving_DNS then
                     declare
                        F_Sub : Boolean;
                     begin
                        DNS_Coordinator.Find_Matching_Sub
                          (Drv.Slots (I).DNS_Job, T_H, F_Sub, Hit_QT);
                        if F_Sub then
                           Hit_I := I;
                           exit;
                        end if;
                     end;
                  end if;
               end loop;

               if Hit_I = 0 then
                  if Act = DNS_Resolver.Client.Action_Query_Failed then
                     DNS_Resolver.Client.Release_Slot (Drv.DNS_State, T_H);
                  end if;
               elsif Act = DNS_Resolver.Client.Action_Send_UDP then
                  declare
                     NS_I : constant DNS_Local.Nameserver_Index :=
                       Drv.Slots (Hit_I).DNS_Job.NS_Idx;
                     S_OK : Boolean;
                  begin
                     if Drv.DNS_UDP_FDs (NS_I) /= POSIX.Invalid_FD then
                        POSIX.Send_UDP_Non_Blocking
                          (Drv.DNS_UDP_FDs (NS_I), Retry_B, Retry_L, S_OK);
                        pragma Unreferenced (S_OK);
                     end if;
                  end;
               elsif Act = DNS_Resolver.Client.Action_Query_Failed then
                  POSIX.Close_FD (Drv.Slots (Hit_I).DNS_TCP_FDs (Hit_QT));
                  DNS_Coordinator.On_Sub_Timeout
                    (Drv.DNS_State, Drv.Slots (Hit_I).DNS_Job, Hit_QT);
                  Evaluate_Slot_DNS (Drv, Hit_I);
               end if;
            end loop;
         end;
      end if;

      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Server_Logic.Is_Deadline_Expired
                      (True, Now_Ms, Drv.Slots (I).Deadline_Ms)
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
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            H2_Pool_Machine.Sweep_Timeouts
              (H       => Drv.H2_Pool (I).Core,
               Pool    => Drv.Body_Pool,
               Q       => Drv.Reply_Q,
               Now_Ms  => Now_Ms,
               Now_S   => Now_S,
               Actions => Actions);
            H2_Apply_Actions (Drv, I, Actions, Failed);
         end if;
      end loop;
      pragma Unreferenced (Failed);
   end Check_Timeouts;

   function Next_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer
   is
      Best       : Natural;
      Now_Ms     : Unsigned_64;
      Has_DNS_DL : Boolean;
      DNS_DL_Ms  : DNS_Resolver.Types.Timestamp_Ms;
   begin
      if Drv = null or else Default_Ms <= 0 then
         return Default_Ms;
      end if;

      Best   := Natural (Default_Ms);
      Now_Ms := POSIX.Current_Monotonic_Ms;

      if DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0 then
         DNS_Resolver.Client.Next_Deadline
           (Drv.DNS_State, Has_DNS_DL, DNS_DL_Ms);
         Best := Compute_Min_Timeout_Ms
           (Best, Has_DNS_DL, Now_Ms, Unsigned_64 (DNS_DL_Ms));
      end if;

      for I in Drv.Slots'Range loop
         Best := Compute_Min_Timeout_Ms
           (Best,
            Drv.Slots (I).State /= Slot_Unused,
            Now_Ms,
            Drv.Slots (I).Deadline_Ms);
      end loop;

      for I in Drv.H2_Pool'Range loop
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            for J in Drv.H2_Pool (I).Core.Streams'Range loop
               Best := Compute_Min_Timeout_Ms
                 (Best,
                  Drv.H2_Pool (I).Core.Streams (J).Active,
                  Now_Ms,
                  Drv.H2_Pool (I).Core.Streams (J).Deadline_Ms);
            end loop;
         end if;
      end loop;

      return Integer (Best);
   end Next_Timeout_Ms;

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
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            H2_Close_Conn_Transport (Drv, Drv.H2_Pool (I));
         end if;
      end loop;
      for I in Drv.Reply_Q.Replies'Range loop
         Free_Body_Buf (Drv, Drv.Reply_Q.Replies (I).Resp_Body_Idx);
      end loop;
      Drv.Reply_Q.Count := 0;
   end Shutdown_And_Close_All;

end HTTP2_Webserver.HTTP_Client_Driver;
