--  Implementation of HTTP2_Webserver.PG_Driver (SPARK_Mode => On).

with Ada.Unchecked_Deallocation;
with Interfaces.C;
with PG_Wire.Frontend;
with PG_Pooler.Types;
with HTTP2_Webserver.Logger;
with HTTP2_Webserver.Server_Logic;
with HTTP2_Webserver.HTTP_Client_Logic;

package body HTTP2_Webserver.PG_Driver
  with SPARK_Mode => On
is
   use Interfaces;
   use HTTP2_Webserver.Config;
   use HTTP2_Webserver.PG_Logic;
   use type DNS_Resolver.Types.Address_Kind;
   use type DNS_Resolver.Types.Query_Type;
   use type DNS_Resolver.Client.Resolver_Action;
   use type POSIX.FD_Type;

   Reconnect_Backoff_Ms : constant Positive := 500;

   function To_Poll_Mask
     (I : HTTP_Client_Logic.Poll_Interest) return Interfaces.C.short
     with Global => null;

   procedure Close_Cancel_Slot (C : in out Cancel_Slot)
     with Global => (In_Out => POSIX.OS_Runtime);

   procedure Launch_Cancel_Request
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Step_Cancel_Slot
     (Drv   : in out Driver_State;
      C_Idx : PG_Core.Backend_Index;
      Rev   : Interfaces.C.short)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Release_PG_DNS (Drv : in out Driver_State)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Ensure_PG_DNS_UDP_Socket
     (Drv    : in out Driver_State;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK     : out Boolean)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv)
                    and then (if OK then Drv.DNS_UDP_FDs (NS_Idx) >= 0);

   procedure Start_PG_DNS_Attempt
     (Drv     : in out Driver_State;
      Started : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Begin_PG_DNS_TCP
     (Drv : in out Driver_State;
      QT  : DNS_Resolver.Types.Query_Type)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Evaluate_PG_DNS (Drv : in out Driver_State)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Step_PG_DNS_UDP
     (Drv    : in out Driver_State;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Step_PG_DNS_TCP
     (Drv : in out Driver_State;
      QT  : DNS_Resolver.Types.Query_Type;
      Rev : Interfaces.C.short)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Try_Connect_Backend_TCP
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Flush_Backend_Tx
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Drop_Backend
     (Drv                 : in out Driver_State;
      B_Idx               : PG_Core.Backend_Index;
      Immediate_Reconnect : Boolean := False)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Apply_PG_Actions
     (Drv     : in out Driver_State;
      Actions : PG_Core.PG_Action_Set)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Start_Backend_Connect
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Send_Startup_Packet
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index;
      OK    : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Process_Backend_Rx
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   function To_Poll_Mask
     (I : HTTP_Client_Logic.Poll_Interest) return Interfaces.C.short
   is
   begin
      case I is
         when HTTP_Client_Logic.Poll_None       => return 0;
         when HTTP_Client_Logic.Poll_Read       => return POSIX.POLLIN;
         when HTTP_Client_Logic.Poll_Write      => return POSIX.POLLOUT;
         when HTTP_Client_Logic.Poll_Read_Write =>
            return 5; --  POLLIN (1) | POLLOUT (4)
      end case;
   end To_Poll_Mask;

   procedure Close_Cancel_Slot (C : in out Cancel_Slot) is
   begin
      POSIX.Close_FD (C.FD);
      C.State       := Cancel_Unused;
      C.Packet_Len  := 0;
      C.Sent        := 0;
      C.Deadline_Ms := 0;
   end Close_Cancel_Slot;

   procedure Launch_Cancel_Request
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
   is
      Pkt       : Cancel_Packet_Buffer;
      Pkt_Len   : Natural;
      Pkt_OK    : Boolean;
      Slot_Idx  : Natural := 0;
      Sock_Path : Config_String;
      Path_OK   : Boolean;
      FD        : POSIX.FD_Type := POSIX.Invalid_FD;
      In_Prog   : Boolean := False;
      Conn_OK   : Boolean := False;
      Now_Ms    : Unsigned_64;
      Written   : Natural;
      WBlock    : Boolean;
      Wr_OK     : Boolean;
   begin
      if not Drv.Enabled then
         return;
      end if;

      Prepare_Cancel_Packet
        (Has_Key    => Drv.Core.Backends (B_Idx).Wire_Sess.Has_Backend_Key,
         Key        => Drv.Core.Backends (B_Idx).Wire_Sess.Backend_Key,
         Version    => Drv.Core.Backends (B_Idx).Wire_Sess.Negotiated_Version,
         Packet     => Pkt,
         Packet_Len => Pkt_Len,
         OK         => Pkt_OK);
      if not Pkt_OK or else Pkt_Len > Cancel_Len_Type'Last then
         return;
      end if;

      for I in Drv.Cancels'Range loop
         if Drv.Cancels (I).State = Cancel_Unused then
            Slot_Idx := I;
            exit;
         end if;
      end loop;
      if Slot_Idx = 0 then
         return;
      end if;

      if Drv.Cfg.PG_Mode = PG_Unix then
         Build_Unix_Socket_Path
           (Drv.Cfg.PG_Host, Drv.Cfg.PG_Port, Sock_Path, Path_OK);
         if not Path_OK then
            return;
         end if;
         POSIX.Connect_Unix_Non_Blocking
           (To_String (Sock_Path), FD, In_Prog, Conn_OK);
      elsif Drv.Cfg.PG_Mode = PG_TCP and then Drv.PG_Addrs.Count > 0 then
         POSIX.Connect_Endpoint_Non_Blocking
           (Drv.PG_Addrs.Items (1), Drv.Cfg.PG_Port, FD, In_Prog, Conn_OK);
      end if;

      if not Conn_OK or else FD < 0 then
         return;
      end if;

      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      declare
         Idx : constant PG_Core.Backend_Index := Slot_Idx;
         C   : Cancel_Slot renames Drv.Cancels (Idx);
      begin
         C.FD          := FD;
         C.Packet      := Pkt;
         C.Packet_Len  := Pkt_Len;
         C.Sent        := 0;
         C.Deadline_Ms := Server_Logic.Compute_Deadline_Ms (Now_Ms, 2_000);
         if In_Prog then
            C.State := Cancel_Connecting;
         else
            C.State := Cancel_Sending;
            POSIX.Write_PG_Non_Blocking
              (C.FD, C.Packet, C.Packet_Len, Written, WBlock, Wr_OK);
            if not Wr_OK or else Written >= C.Packet_Len then
               Close_Cancel_Slot (C);
            elsif not WBlock and then Written > 0 then
               C.Sent := Written;
            end if;
         end if;
      end;
   end Launch_Cancel_Request;

   procedure Step_Cancel_Slot
     (Drv   : in out Driver_State;
      C_Idx : PG_Core.Backend_Index;
      Rev   : Interfaces.C.short)
   is
      C       : Cancel_Slot renames Drv.Cancels (C_Idx);
      Conn_OK : Boolean;
      Written : Natural;
      WBlock  : Boolean;
      Wr_OK   : Boolean;
   begin
      if C.State = Cancel_Unused or else C.FD < 0 then
         return;
      end if;
      if POSIX.Event_Set (Rev, POSIX.POLLERR)
        or else POSIX.Event_Set (Rev, POSIX.POLLNVAL)
        or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
      then
         Close_Cancel_Slot (C);
         return;
      end if;
      if C.State = Cancel_Connecting then
         POSIX.Check_Connect_Complete (C.FD, Conn_OK);
         if not Conn_OK then
            Close_Cancel_Slot (C);
            return;
         end if;
         C.State := Cancel_Sending;
      end if;
      if C.State = Cancel_Sending and then C.Sent < C.Packet_Len then
         POSIX.Write_PG_Non_Blocking
           (C.FD,
            C.Packet (C.Sent + 1 .. C.Packet_Len),
            C.Packet_Len - C.Sent,
            Written, WBlock, Wr_OK);
         if not Wr_OK then
            Close_Cancel_Slot (C);
            return;
         end if;
         if not WBlock and then Written > 0 then
            C.Sent := C.Sent + Written;
         end if;
         if C.Sent >= C.Packet_Len then
            Close_Cancel_Slot (C);
         end if;
      end if;
   end Step_Cancel_Slot;

   procedure Flush_Backend_Tx
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
   is
      Written : Natural;
      WBlock  : Boolean;
      OK      : Boolean;
   begin
      while Drv.Backend_IO (B_Idx).FD >= 0
        and then Drv.Core.Backends (B_Idx).Tx_Len > 0
      loop
         pragma Loop_Invariant (State_Valid (Drv));
         POSIX.Write_PG_Non_Blocking
           (Drv.Backend_IO (B_Idx).FD,
            Drv.Core.Backends (B_Idx).Tx_Buf,
            Drv.Core.Backends (B_Idx).Tx_Len,
            Written, WBlock, OK);
         if not OK then
            Drop_Backend (Drv, B_Idx);
            return;
         end if;
         exit when WBlock or else Written = 0;
         PG_Core.Consume_Backend_Tx (Drv.Core, B_Idx, Written);
      end loop;
   end Flush_Backend_Tx;

   procedure Drop_Backend
     (Drv                 : in out Driver_State;
      B_Idx               : PG_Core.Backend_Index;
      Immediate_Reconnect : Boolean := False)
   is
      Prev_St : constant Backend_Slot_State :=
        Drv.Core.Backends (B_Idx).State;
      Now_Ms  : Unsigned_64;
   begin
      if not Drv.Shutting_Down
        and then Prev_St in Slot_Authenticating | Slot_Ready
      then
         Logger.Log_Event
           (Logger.Severity_ERROR, "pg_backend_disconnected",
            "PostgreSQL backend slot disconnected; scheduling reconnect");
      end if;

      POSIX.Close_FD (Drv.Backend_IO (B_Idx).FD);
      PG_Core.Handle_Backend_Dropped (Drv.Core, B_Idx);
      if Immediate_Reconnect and then not Drv.Shutting_Down then
         Drv.Backend_IO (B_Idx).Reconnect_At_Ms := 0;
         Start_Backend_Connect (Drv, B_Idx);
      else
         Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
           Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
      end if;
   end Drop_Backend;

   procedure Apply_PG_Actions
     (Drv     : in out Driver_State;
      Actions : PG_Core.PG_Action_Set)
   is
   begin
      case Actions.Log_Kind is
         when PG_Core.Log_None =>
            null;
         when PG_Core.Log_Pool_Queue_Full =>
            Logger.Log_Event
              (Logger.Severity_ERROR, "pg_pool_error",
               "PostgreSQL pool wait queue full");
         when PG_Core.Log_Pool_Rejected_Frame =>
            Logger.Log_Event
              (Logger.Severity_ERROR, "pg_pool_error",
               "PostgreSQL pool rejected client frame");
         when PG_Core.Log_Auth_Failed =>
            Logger.Log_Event
              (Logger.Severity_ERROR, "pg_auth_failed",
               "PostgreSQL backend authentication failed");
         when PG_Core.Log_Backend_Tainted =>
            Logger.Log_Event
              (Logger.Severity_ERROR, "pg_pool_error",
               "PostgreSQL backend tainted; recycling connection");
         when PG_Core.Log_Query_Timeout =>
            Logger.Log_Event
              (Logger.Severity_WARNING, "pg_query_timeout",
               "PostgreSQL query timed out; sending CancelRequest "
               & "and reconnecting");
         when PG_Core.Log_Tx_Timeout =>
            Logger.Log_Event
              (Logger.Severity_WARNING, "pg_tx_timeout",
               "Pinned PostgreSQL transaction timed out; sending "
               & "CancelRequest and reconnecting");
      end case;

      for B_Idx in PG_Core.Backend_Index loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Actions.Cancel_Backend (B_Idx) then
            Launch_Cancel_Request (Drv, B_Idx);
         end if;
         if Actions.Drop_Backend (B_Idx) then
            Drop_Backend
              (Drv, B_Idx,
               Immediate_Reconnect => Actions.Immediate_Reconn (B_Idx));
         elsif Actions.Flush_Backend (B_Idx) then
            Flush_Backend_Tx (Drv, B_Idx);
         end if;
      end loop;
   end Apply_PG_Actions;

   procedure Send_Startup_Packet
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index;
      OK    : out Boolean)
   is
   begin
      PG_Core.Prepare_Startup_Packet
        (Core     => Drv.Core,
         B_Idx    => B_Idx,
         User     => PG_Wire.Types.From_String (To_String (Drv.Cfg.PG_User)),
         Database => PG_Wire.Types.From_String
                       (To_String (Drv.Cfg.PG_Database)),
         OK       => OK);
      if OK then
         Flush_Backend_Tx (Drv, B_Idx);
      end if;
   end Send_Startup_Packet;

   procedure Release_PG_DNS (Drv : in out Driver_State) is
   begin
      DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, Drv.DNS_Job);
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));
      end loop;
      Drv.DNS_Job.Active := False;
   end Release_PG_DNS;

   procedure Ensure_PG_DNS_UDP_Socket
     (Drv    : in out Driver_State;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK     : out Boolean)
   is
   begin
      OK := False;
      if Drv.DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      end if;
      if NS_Idx > Drv.DNS_NS_List.Count then
         return;
      end if;
      if Drv.DNS_UDP_FDs (NS_Idx) >= 0 then
         OK := True;
         return;
      end if;
      POSIX.Open_UDP_Endpoint_Non_Blocking
        (Drv.DNS_NS_List.Items (NS_Idx), Drv.DNS_UDP_FDs (NS_Idx), OK);
   end Ensure_PG_DNS_UDP_Socket;

   procedure Start_PG_DNS_Attempt
     (Drv     : in out Driver_State;
      Started : out Boolean)
   is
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
         POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));
      end loop;

      if Drv.DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      end if;
      if Drv.DNS_NS_List.Count = 0
        or else Drv.DNS_Job.Cand_Idx > Drv.DNS_Job.Cands.Count
      then
         DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, Drv.DNS_Job);
         Drv.DNS_Job.Active := False;
         return;
      end if;

      loop
         pragma Loop_Invariant (State_Valid (Drv));
         Ensure_PG_DNS_UDP_Socket (Drv, Drv.DNS_Job.NS_Idx, UDP_OK);
         exit when UDP_OK;
         if Drv.DNS_Job.NS_Idx >= Drv.DNS_NS_List.Count then
            DNS_Coordinator.Release_Sub_Queries (Drv.DNS_State, Drv.DNS_Job);
            Drv.DNS_Job.Active := False;
            return;
         end if;
         Drv.DNS_Job.NS_Idx := Drv.DNS_Job.NS_Idx + 1;
      end loop;

      DNS_Coordinator.Prepare_UDP_Attempt
        (Resolver    => Drv.DNS_State,
         Job         => Drv.DNS_Job,
         Next_ID     => Drv.DNS_Next_ID,
         Now_Ms      => Now_Ms,
         Packets     => Packets,
         Packet_Lens => Lens,
         Prepared    => Prepared,
         Any_Ready   => Any_Ready);

      if Any_Ready and then Drv.DNS_UDP_FDs (Drv.DNS_Job.NS_Idx) >= 0 then
         declare
            UDP_FD : constant POSIX.FD_Type :=
              Drv.DNS_UDP_FDs (Drv.DNS_Job.NS_Idx);
         begin
            for QT in DNS_Resolver.Types.Query_Type loop
               pragma Loop_Invariant (State_Valid (Drv));
               if Prepared (QT) then
                  POSIX.Send_UDP_Non_Blocking
                    (UDP_FD, Packets (QT), Lens (QT), S_OK);
                  if S_OK then
                     Any_Sent := True;
                  else
                     DNS_Coordinator.On_UDP_Send_Failed
                       (Drv.DNS_State, Drv.DNS_Job, QT);
                  end if;
               end if;
            end loop;
         end;
      end if;

      Drv.DNS_Job.Active := Any_Sent;
      Started            := Any_Sent;
   end Start_PG_DNS_Attempt;

   procedure Begin_PG_DNS_TCP
     (Drv : in out Driver_State;
      QT  : DNS_Resolver.Types.Query_Type)
   is
      NS_Ep   : POSIX.Resolved_Endpoint := POSIX.Empty_Endpoint;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));

      if Drv.DNS_Job.NS_Idx > Drv.DNS_NS_List.Count then
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, Drv.DNS_Job, QT);
         Evaluate_PG_DNS (Drv);
         return;
      end if;

      declare
         Idx : constant DNS_Local.Nameserver_Index := Drv.DNS_Job.NS_Idx;
         NS  : DNS_Local.Nameserver_Entry renames Drv.DNS_NS_List.Items (Idx);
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
           (NS_Ep, NS.Port, Drv.DNS_TCP_FDs (QT), In_Prog, Conn_OK);
      end;

      if not Conn_OK then
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, Drv.DNS_Job, QT);
         Evaluate_PG_DNS (Drv);
         return;
      end if;

      Drv.DNS_Job.Subs (QT).TCP_Connecting := In_Prog;
   end Begin_PG_DNS_TCP;

   procedure Try_Connect_Backend_TCP
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
   is
      In_Progress : Boolean;
      OK          : Boolean;
      Now_Ms      : Unsigned_64;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down then
         return;
      end if;

      while Drv.Backend_IO (B_Idx).Addr_Idx <= Drv.PG_Addrs.Count loop
         pragma Loop_Invariant (State_Valid (Drv));
         POSIX.Connect_Endpoint_Non_Blocking
           (Drv.PG_Addrs.Items (Drv.Backend_IO (B_Idx).Addr_Idx),
            Drv.Cfg.PG_Port, Drv.Backend_IO (B_Idx).FD, In_Progress, OK);
         if OK then
            PG_Core.Reset_Backend_Buffers (Drv.Core, B_Idx);
            if In_Progress then
               PG_Core.Set_Backend_State (Drv.Core, B_Idx, Slot_Connecting);
            else
               Send_Startup_Packet (Drv, B_Idx, OK);
               if not OK then
                  Drop_Backend (Drv, B_Idx);
               end if;
            end if;
            return;
         end if;
         Drv.Backend_IO (B_Idx).Addr_Idx :=
           Drv.Backend_IO (B_Idx).Addr_Idx + 1;
      end loop;

      --  All endpoints failed: invalidate cached addresses and back off.
      Drv.PG_Addrs                    := POSIX.Empty_DNS_List;
      Drv.PG_Addrs_Exp_S              := 0;
      PG_Core.Set_Backend_State (Drv.Core, B_Idx, Slot_Disconnected);
      Drv.Backend_IO (B_Idx).Addr_Idx := 1;
      Logger.Log_Event
        (Logger.Severity_WARNING, "pg_connect_retry",
         "PostgreSQL backend TCP connect failed; retrying");
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
        Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
   end Try_Connect_Backend_TCP;

   procedure Evaluate_PG_DNS (Drv : in out Driver_State) is
      Outcome     : HTTP_Client_Logic.DNS_Eval_Outcome;
      Merged      : DNS_Local.Merged_Endpoint_List;
      TTL_S       : Integer_64;
      Was_Timeout : Boolean;
      Addrs       : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Ep          : POSIX.Resolved_Endpoint;
      Now_S       : Integer_64;
      Now_Ms      : Unsigned_64;
      Started     : Boolean;
   begin
      if not Drv.DNS_Job.Active then
         return;
      end if;

      DNS_Coordinator.Evaluate_Job
        (Resolver        => Drv.DNS_State,
         Job             => Drv.DNS_Job,
         NS_Count        => Drv.DNS_NS_List.Count,
         Default_TTL_S   => Drv.Cfg.Outbound_DNS_TTL_S,
         Outcome         => Outcome,
         Merged          => Merged,
         Effective_TTL_S => TTL_S,
         Was_Timeout     => Was_Timeout);
      pragma Unreferenced (Was_Timeout);

      case Outcome is
         when HTTP_Client_Logic.DNS_Wait =>
            return;

         when HTTP_Client_Logic.DNS_Resolved =>
            for QT in DNS_Resolver.Types.Query_Type loop
               POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));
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

            Now_S        := POSIX.Current_Monotonic_Seconds;
            Drv.PG_Addrs := Addrs;
            if TTL_S > 0 and then Now_S <= Integer_64'Last - TTL_S then
               Drv.PG_Addrs_Exp_S := Now_S + TTL_S;
            else
               Drv.PG_Addrs_Exp_S := Integer_64'Last;
            end if;

            for I in 1 .. Drv.Cfg.PG_Pool_Size loop
               pragma Loop_Invariant (State_Valid (Drv));
               if Drv.Core.Backends (I).State = Slot_Resolving_DNS then
                  Drv.Backend_IO (I).Addr_Idx := 1;
                  Try_Connect_Backend_TCP (Drv, I);
               end if;
            end loop;
            return;

         when HTTP_Client_Logic.DNS_Next_NS =>
            Start_PG_DNS_Attempt (Drv, Started);
            if Started then
               return;
            end if;
            if Drv.DNS_Job.Cand_Idx < Drv.DNS_Job.Cands.Count then
               Drv.DNS_Job.Cand_Idx := Drv.DNS_Job.Cand_Idx + 1;
               Drv.DNS_Job.NS_Idx   := 1;
               Drv.DNS_Job.Active   := True;
               Start_PG_DNS_Attempt (Drv, Started);
               if Started then
                  return;
               end if;
            end if;

         when HTTP_Client_Logic.DNS_Next_Candidate =>
            Start_PG_DNS_Attempt (Drv, Started);
            if Started then
               return;
            end if;

         when HTTP_Client_Logic.DNS_Exhausted =>
            null;
      end case;

      Release_PG_DNS (Drv);
      Logger.Log_Event
        (Logger.Severity_WARNING, "pg_connect_retry",
         "PostgreSQL non-blocking DNS resolution failed; retrying");
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Core.Backends (I).State = Slot_Resolving_DNS then
            PG_Core.Set_Backend_State (Drv.Core, I, Slot_Disconnected);
            Drv.Backend_IO (I).Reconnect_At_Ms :=
              Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
         end if;
      end loop;
   end Evaluate_PG_DNS;

   procedure Step_PG_DNS_UDP
     (Drv    : in out Driver_State;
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
      Hit_QT        : DNS_Resolver.Types.Query_Type;
      Found_QT      : Boolean;
      Need_Open_TCP : Boolean;
      Need_Eval     : Boolean;
   begin
      if not Drv.DNS_Job.Active
        or else Drv.DNS_UDP_FDs (NS_Idx) < 0
      then
         return;
      end if;

      for Round in 1 .. 16 loop
         pragma Loop_Invariant (State_Valid (Drv));
         exit when Drv.DNS_UDP_FDs (NS_Idx) < 0;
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
            DNS_Coordinator.Find_Matching_Sub
              (Drv.DNS_Job, M_Handle, Found_QT, Hit_QT);
            if not Found_QT then
               DNS_Resolver.Client.Release_Slot (Drv.DNS_State, M_Handle);
            else
               DNS_Coordinator.On_Sub_UDP_Action
                 (Resolver      => Drv.DNS_State,
                  Job           => Drv.DNS_Job,
                  QT            => Hit_QT,
                  Act           => Act,
                  TCP_Frame     => TCP_Frame,
                  TCP_Len       => TCP_Len,
                  Need_Open_TCP => Need_Open_TCP,
                  Need_Eval     => Need_Eval);
               if Need_Open_TCP then
                  Begin_PG_DNS_TCP (Drv, Hit_QT);
               elsif Need_Eval then
                  Evaluate_PG_DNS (Drv);
               end if;
            end if;
         end if;
      end loop;
   end Step_PG_DNS_UDP;

   procedure Step_PG_DNS_TCP
     (Drv : in out Driver_State;
      QT  : DNS_Resolver.Types.Query_Type;
      Rev : Interfaces.C.short)
   is
      use type DNS_Coordinator.DNS_Sub_State;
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

      procedure Fail_Sub_TCP
        with Global => (Input  => (QT, POSIX.Monotonic_Clock),
                        In_Out => (Drv, POSIX.OS_Runtime)),
             Pre    => State_Valid (Drv),
             Post   => State_Valid (Drv);

      procedure Fail_Sub_TCP is
      begin
         POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));
         DNS_Coordinator.On_Sub_TCP_Error (Drv.DNS_State, Drv.DNS_Job, QT);
         Evaluate_PG_DNS (Drv);
      end Fail_Sub_TCP;
   begin
      if not Drv.DNS_Job.Active
        or else Drv.DNS_Job.Subs (QT).State /= DNS_Coordinator.Sub_In_Flight
        or else Drv.DNS_TCP_FDs (QT) < 0
      then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL)
        or else POSIX.Event_Set (Rev, POSIX.POLLERR)
      then
         Fail_Sub_TCP;
         return;
      end if;

      if Drv.DNS_Job.Subs (QT).TCP_Connecting then
         POSIX.Check_Connect_Complete (Drv.DNS_TCP_FDs (QT), Conn_OK);
         if not Conn_OK then
            Fail_Sub_TCP;
            return;
         end if;
         Drv.DNS_Job.Subs (QT).TCP_Connecting := False;
      end if;

      if Drv.DNS_Job.Subs (QT).TCP_Len <=
           Drv.DNS_Job.Subs (QT).TCP_Buf'Length
        and then Drv.DNS_Job.Subs (QT).TCP_Sent <
                   Drv.DNS_Job.Subs (QT).TCP_Len
      then
         POSIX.Write_DNS_Non_Blocking
           (Drv.DNS_TCP_FDs (QT),
            Drv.DNS_Job.Subs (QT).TCP_Buf
              (Drv.DNS_Job.Subs (QT).TCP_Sent + 1 ..
                 Drv.DNS_Job.Subs (QT).TCP_Len),
            Drv.DNS_Job.Subs (QT).TCP_Len - Drv.DNS_Job.Subs (QT).TCP_Sent,
            Sent, WBlock, IO_OK);
         if not IO_OK then
            Fail_Sub_TCP;
            return;
         end if;
         if not WBlock and then Sent > 0 then
            Drv.DNS_Job.Subs (QT).TCP_Sent :=
              Drv.DNS_Job.Subs (QT).TCP_Sent + Sent;
         end if;
         if Drv.DNS_Job.Subs (QT).TCP_Sent < Drv.DNS_Job.Subs (QT).TCP_Len
         then
            return;
         end if;
      end if;

      if (POSIX.Event_Set (Rev, POSIX.POLLIN)
          or else POSIX.Event_Set (Rev, POSIX.POLLHUP))
        and then Drv.DNS_TCP_FDs (QT) >= 0
      then
         POSIX.Read_DNS_Non_Blocking
           (Drv.DNS_TCP_FDs (QT), Rx_Buf, Got, EOF_F, WBlock, IO_OK);
         if not IO_OK or else (EOF_F and then Got = 0) then
            Fail_Sub_TCP;
            return;
         end if;

         if not WBlock and then Got > 0 then
            DNS_Coordinator.On_Sub_TCP_Data
              (Resolver       => Drv.DNS_State,
               Job            => Drv.DNS_Job,
               QT             => QT,
               Input          => Rx_Buf (1 .. Got),
               Need_Close_TCP => Need_Close_TCP,
               Need_Eval      => Need_Eval);
            if Need_Close_TCP then
               POSIX.Close_FD (Drv.DNS_TCP_FDs (QT));
            end if;
            if Need_Eval then
               Evaluate_PG_DNS (Drv);
            end if;
         end if;
      end if;
   end Step_PG_DNS_TCP;

   procedure Start_Backend_Connect
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
   is
      In_Progress : Boolean;
      OK          : Boolean;
      Sock_Path   : Config_String;
      Path_OK     : Boolean;
      Now_Ms      : Unsigned_64;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down then
         return;
      end if;

      if Drv.Cfg.PG_Mode = PG_Unix then
         Build_Unix_Socket_Path
           (Drv.Cfg.PG_Host, Drv.Cfg.PG_Port, Sock_Path, Path_OK);
         if not Path_OK then
            Logger.Log_Event
              (Logger.Severity_WARNING, "pg_connect_retry",
               "Invalid PostgreSQL Unix socket path; retrying");
            Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
            Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
              Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
            return;
         end if;
         POSIX.Connect_Unix_Non_Blocking
           (To_String (Sock_Path), Drv.Backend_IO (B_Idx).FD,
            In_Progress, OK);
         if not OK then
            Logger.Log_Event
              (Logger.Severity_WARNING, "pg_connect_retry",
               "PostgreSQL Unix connect failed; retrying");
            Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
            Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
              Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
            return;
         end if;

         PG_Core.Reset_Backend_Buffers (Drv.Core, B_Idx);
         if In_Progress then
            PG_Core.Set_Backend_State (Drv.Core, B_Idx, Slot_Connecting);
         else
            Send_Startup_Packet (Drv, B_Idx, OK);
            if not OK then
               Drop_Backend (Drv, B_Idx);
            end if;
         end if;
         return;
      end if;

      --  PG_TCP path:
      --  1. Local fast path (IPv4/IPv6 literal or /etc/hosts; zero DNS I/O).
      declare
         Host_Str    : constant String := To_String (Drv.Cfg.PG_Host);
         Local_Addrs : POSIX.DNS_Address_List;
         Local_OK    : Boolean;
         Now_S       : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
         TTL_S       : constant Integer_64 :=
           Integer_64 (Drv.Cfg.Outbound_DNS_TTL_S);
         DNS_Started : Boolean;
      begin
         POSIX.Resolve_Host (Host_Str, Local_Addrs, Local_OK);
         if Local_OK and then Local_Addrs.Count > 0 then
            Drv.PG_Addrs := Local_Addrs;
            if Now_S <= Integer_64'Last - TTL_S then
               Drv.PG_Addrs_Exp_S := Now_S + TTL_S;
            else
               Drv.PG_Addrs_Exp_S := Integer_64'Last;
            end if;
            Drv.Backend_IO (B_Idx).Addr_Idx := 1;
            Try_Connect_Backend_TCP (Drv, B_Idx);
            return;
         end if;

         --  2. Cached non-blocking DNS result.
         if Drv.PG_Addrs.Count > 0 and then Now_S < Drv.PG_Addrs_Exp_S then
            Drv.Backend_IO (B_Idx).Addr_Idx := 1;
            Try_Connect_Backend_TCP (Drv, B_Idx);
            return;
         end if;

         --  3. Non-blocking RFC 1035 DNS resolution (shared across PG slots).
         if Drv.DNS_Job.Active then
            PG_Core.Set_Backend_State (Drv.Core, B_Idx, Slot_Resolving_DNS);
            return;
         end if;

         if Drv.DNS_NS_List.Count = 0 then
            POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
         end if;

         declare
            Cands : DNS_Local.Candidate_Name_List :=
              DNS_Local.Empty_Candidate_List;
         begin
            if Host_Str'Length <= DNS_Resolver.Types.Max_Hostname_Length then
               DNS_Local.Build_Search_Candidates
                 (Host_Str, Drv.DNS_Search, Cands);
            end if;

            if Cands.Count = 0 or else Drv.DNS_NS_List.Count = 0 then
               Logger.Log_Event
                 (Logger.Severity_WARNING, "pg_connect_retry",
                  "No DNS nameserver or invalid PG host; retrying");
               Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
               Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
                 Server_Logic.Compute_Deadline_Ms
                   (Now_Ms, Reconnect_Backoff_Ms);
               return;
            end if;

            DNS_Coordinator.Init_Job (Drv.DNS_Job, Cands);
         end;

         Start_PG_DNS_Attempt (Drv, DNS_Started);
         if DNS_Started then
            PG_Core.Set_Backend_State (Drv.Core, B_Idx, Slot_Resolving_DNS);
         else
            Logger.Log_Event
              (Logger.Severity_WARNING, "pg_connect_retry",
               "PostgreSQL DNS query start failed; retrying");
            Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
            Drv.Backend_IO (B_Idx).Reconnect_At_Ms :=
              Server_Logic.Compute_Deadline_Ms (Now_Ms, Reconnect_Backoff_Ms);
         end if;
      end;
   end Start_Backend_Connect;

   procedure Process_Backend_Rx
     (Drv   : in out Driver_State;
      B_Idx : PG_Core.Backend_Index)
   is
      Raw_Nonce : SCRAM_Nonce_Bytes := [others => 0];
      Has_Nonce : Boolean := False;
      Actions   : PG_Core.PG_Action_Set;
   begin
      if Drv.Core.Backends (B_Idx).State = Slot_Authenticating then
         POSIX.Read_Random_Bytes (Raw_Nonce, Has_Nonce);
      end if;

      PG_Core.Process_Backend_Rx
        (Core      => Drv.Core,
         B_Idx     => B_Idx,
         User      => PG_Wire.Types.From_String (To_String (Drv.Cfg.PG_User)),
         Pass      => PG_Wire.Types.From_String
                        (To_String (Drv.Cfg.PG_Password)),
         Raw_Nonce => Raw_Nonce,
         Has_Nonce => Has_Nonce,
         Actions   => Actions);
      Apply_PG_Actions (Drv, Actions);
   end Process_Backend_Rx;

   procedure Initialize_State
     (Drv : in out Driver_State;
      Cfg : Runtime_Config)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Post   => State_Valid (Drv);

   procedure Initialize_State
     (Drv : in out Driver_State;
      Cfg : Runtime_Config)
   is
      Pool_Cfg : constant PG_Pooler.Types.Pool_Config :=
        (Client_Cap => Max_PG_Clients,
         Server_Cap => Cfg.PG_Pool_Size,
         Queue_Cap  => Max_PG_Clients);
      DNS_Cfg  : constant DNS_Resolver.Client.Resolver_Config :=
        (UDP_Timeout_Ms    => 750,
         TCP_Timeout_Ms    => 3_000,
         Max_UDP_Retries   => 1,
         Recursion_Desired => True);
      Seed_Buf : PG_Wire.Types.Octet_Array (1 .. 2);
      Rand_OK  : Boolean;
   begin
      Drv.Cfg     := Cfg;
      Drv.Enabled := (Cfg.PG_Mode /= PG_Disabled);
      PG_Core.Initialize_Core (Drv.Core, Pool_Cfg);
      DNS_Resolver.Client.Initialize (Drv.DNS_State, DNS_Cfg);
      Drv.DNS_UDP_FDs := [others => POSIX.Invalid_FD];
      POSIX.Load_Resolv_Conf (Drv.DNS_NS_List, Drv.DNS_Search);
      POSIX.Read_Random_Bytes (Seed_Buf, Rand_OK);
      if Rand_OK then
         Drv.DNS_Next_ID :=
           Shift_Left (Unsigned_16 (Seed_Buf (1)), 8)
           or Unsigned_16 (Seed_Buf (2));
      else
         Drv.DNS_Next_ID := 16#2000#;
      end if;
      for QT in DNS_Resolver.Types.Query_Type loop
         Drv.DNS_TCP_FDs (QT) := POSIX.Invalid_FD;
      end loop;

      if Drv.Enabled then
         for I in 1 .. Cfg.PG_Pool_Size loop
            pragma Loop_Invariant (State_Valid (Drv));
            Start_Backend_Connect (Drv, I);
         end loop;
      end if;
   end Initialize_State;

   procedure Initialize
     (Drv : out Driver_Access;
      Cfg : Runtime_Config)
   is
   begin
      Drv := new Driver_State;
      Initialize_State (Drv.all, Cfg);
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

   procedure Set_DNS_Config_State
     (Drv            : in out Driver_State;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => DNS_Local.Search_Domains_Valid (Search_Domains)
                    and then State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Set_DNS_Config_State
     (Drv            : in out Driver_State;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List)
   is
   begin
      Release_PG_DNS (Drv);
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      Drv.DNS_NS_List    := Nameservers;
      Drv.DNS_Search     := Search_Domains;
      Drv.PG_Addrs       := POSIX.Empty_DNS_List;
      Drv.PG_Addrs_Exp_S := 0;
      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Core.Backends (I).State = Slot_Resolving_DNS then
            PG_Core.Set_Backend_State (Drv.Core, I, Slot_Disconnected);
            Drv.Backend_IO (I).Reconnect_At_Ms := 0;
         end if;
      end loop;
   end Set_DNS_Config_State;

   procedure Set_DNS_Config
     (Drv            : Driver_Access;
      Nameservers    : HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search_Domains : HTTP2_Webserver.DNS_Local.Search_Domain_List)
   is
   begin
      if Drv = null then
         return;
      end if;
      Set_DNS_Config_State (Drv.all, Nameservers, Search_Domains);
   end Set_DNS_Config;

   function Is_Enabled (Drv : Driver_Access) return Boolean is
   begin
      return Drv /= null and then Drv.Enabled;
   end Is_Enabled;

   function Readiness
     (Drv           : Driver_Access;
      Shutting_Down : Boolean;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return HTTP2_Router.Health.Readiness_State
   is
   begin
      return PG_Core.Compute_Readiness
        (Core          => Drv.Core,
         Shutting_Down => Shutting_Down,
         PG_Enabled    => Drv.Enabled,
         Active_HTTP   => Active_HTTP,
         Max_HTTP      => Max_HTTP);
   end Readiness;

   function In_Flight_Count (Drv : Driver_Access) return Natural is
   begin
      return PG_Core.In_Flight_Count (Drv.Core);
   end In_Flight_Count;

   procedure Submit_Query
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Wire_Req   : PG_Wire.Types.Octet_Array;
      Req_Len    : Natural;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0)
   is
      Actions : PG_Core.PG_Action_Set;
      Now_Ms  : Unsigned_64;
   begin
      Accepted := False;
      if not Drv.Enabled then
         return;
      end if;
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      PG_Core.Submit_Query
        (Core             => Drv.Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         Wire_Req         => Wire_Req,
         Req_Len          => Req_Len,
         Now_Ms           => Now_Ms,
         Requested_Ms     => Timeout_Ms,
         Query_Timeout_Ms => Drv.Cfg.PG_Query_Timeout_Ms,
         Accepted         => Accepted,
         Actions          => Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Submit_Query;

   procedure Submit_Tx_Begin
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0;
      Tx_Opts    : PG_Pooler.Transaction.Tx_Options :=
        PG_Pooler.Transaction.Default_Tx_Options)
   is
      Actions : PG_Core.PG_Action_Set;
      Now_Ms  : Unsigned_64;
   begin
      Accepted := False;
      if not Drv.Enabled then
         return;
      end if;
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      PG_Core.Submit_Tx_Begin
        (Core             => Drv.Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         Now_Ms           => Now_Ms,
         Requested_Ms     => Timeout_Ms,
         Query_Timeout_Ms => Drv.Cfg.PG_Query_Timeout_Ms,
         Tx_Timeout_Ms    => Drv.Cfg.PG_Tx_Timeout_Ms,
         Tx_Opts          => Tx_Opts,
         Accepted         => Accepted,
         Actions          => Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Submit_Tx_Begin;

   procedure Submit_Tx_Query
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Wire_Req   : PG_Wire.Types.Octet_Array;
      Req_Len    : Natural;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0)
   is
      Actions : PG_Core.PG_Action_Set;
      Now_Ms  : Unsigned_64;
   begin
      Accepted := False;
      if not Drv.Enabled then
         return;
      end if;
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      PG_Core.Submit_Tx_Query
        (Core             => Drv.Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         Wire_Req         => Wire_Req,
         Req_Len          => Req_Len,
         Now_Ms           => Now_Ms,
         Requested_Ms     => Timeout_Ms,
         Query_Timeout_Ms => Drv.Cfg.PG_Query_Timeout_Ms,
         Accepted         => Accepted,
         Actions          => Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Submit_Tx_Query;

   procedure Submit_Tx_Commit
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0)
   is
      Actions : PG_Core.PG_Action_Set;
      Now_Ms  : Unsigned_64;
   begin
      Accepted := False;
      if not Drv.Enabled then
         return;
      end if;
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      PG_Core.Submit_Tx_Control
        (Core             => Drv.Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         SQL_Cmd          => "COMMIT",
         Now_Ms           => Now_Ms,
         Requested_Ms     => Timeout_Ms,
         Query_Timeout_Ms => Drv.Cfg.PG_Query_Timeout_Ms,
         Accepted         => Accepted,
         Actions          => Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Submit_Tx_Commit;

   procedure Submit_Tx_Rollback
     (Drv        : Driver_Access;
      HTTP_Conn  : Positive;
      Stream_ID  : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag  : Query_Tag_Type;
      Head_Only  : Boolean;
      Accepted   : out Boolean;
      Timeout_Ms : Natural := 0)
   is
      Actions : PG_Core.PG_Action_Set;
      Now_Ms  : Unsigned_64;
   begin
      Accepted := False;
      if not Drv.Enabled then
         return;
      end if;
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      PG_Core.Submit_Tx_Control
        (Core             => Drv.Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         SQL_Cmd          => "ROLLBACK",
         Now_Ms           => Now_Ms,
         Requested_Ms     => Timeout_Ms,
         Query_Timeout_Ms => Drv.Cfg.PG_Query_Timeout_Ms,
         Accepted         => Accepted,
         Actions          => Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Submit_Tx_Rollback;

   procedure Abort_Tx_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Actions : PG_Core.PG_Action_Set;
   begin
      if Drv = null or else not Drv.Enabled then
         return;
      end if;
      PG_Core.Abort_Tx_For_Stream (Drv.Core, HTTP_Conn, Stream_ID, Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Abort_Tx_For_Stream;

   procedure Cancel_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Actions : PG_Core.PG_Action_Set;
   begin
      if Drv = null or else not Drv.Enabled then
         return;
      end if;
      PG_Core.Cancel_For_Stream (Drv.Core, HTTP_Conn, Stream_ID, Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Cancel_For_Stream;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
      Actions : PG_Core.PG_Action_Set;
   begin
      if Drv = null or else not Drv.Enabled then
         return;
      end if;
      PG_Core.Cancel_For_HTTP_Connection (Drv.Core, HTTP_Conn, Actions);
      Apply_PG_Actions (Drv.all, Actions);
   end Cancel_For_HTTP_Connection;

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply)
   is
   begin
      Reply :=
        (HTTP_Conn      => 1,
         Stream_ID      => 1,
         Query_Tag      => 0,
         Head_Only      => False,
         Service_Error  => False,
         In_Transaction => False,
         Tx_Failed      => False,
         HTTP_Status    => HTTP2_Router.Types.Status_503_Service_Unavailable,
         Error_Code     => [others => ' '],
         Error_Len      => 0,
         Resp_Buf       => [others => 0],
         Resp_Len       => 0);
      if Drv.Core.Reply_Q.Count = 0 then
         Found := False;
         return;
      end if;

      declare
         H : constant PG_Core.Reply_Slot_Index := Drv.Core.Reply_Q.Head;
         Q : PG_Core.Queued_Reply renames Drv.Core.Reply_Q.Replies (H);
      begin
         Reply.HTTP_Conn      := Q.Meta.HTTP_Conn;
         Reply.Stream_ID      := Q.Meta.Stream_ID;
         Reply.Query_Tag      := Q.Meta.Query_Tag;
         Reply.Head_Only      := Q.Meta.Head_Only;
         Reply.Service_Error  := Q.Meta.Service_Error;
         Reply.In_Transaction := Q.Meta.In_Transaction;
         Reply.Tx_Failed      := Q.Meta.Tx_Failed;
         Reply.HTTP_Status    := Q.Meta.HTTP_Status;
         Reply.Error_Code     := Q.Meta.Error_Code;
         Reply.Error_Len      := Q.Meta.Error_Len;
         Reply.Resp_Len       := Q.Meta.Resp_Len;
         if Q.Meta.Resp_Len > 0 and then Q.Resp_Pool_Idx > 0 then
            Reply.Resp_Buf (1 .. Q.Meta.Resp_Len) :=
              Drv.Core.Resp_Pool (Q.Resp_Pool_Idx).Data (1 .. Q.Meta.Resp_Len);
         end if;
      end;
      PG_Core.Consume_Completed_Reply_Core (Drv.Core);
      Found := True;
   end Take_Completed_Reply;

   procedure Peek_Completed_Reply_Meta
     (Drv       : access constant Driver_State;
      Found     : out Boolean;
      Reply     : out Completed_Reply_Meta;
      Has_Bytes : out Boolean)
   is
   begin
      Reply :=
        (HTTP_Conn      => 1,
         Stream_ID      => 1,
         Query_Tag      => 0,
         Head_Only      => False,
         Service_Error  => False,
         In_Transaction => False,
         Tx_Failed      => False,
         HTTP_Status    => HTTP2_Router.Types.Status_503_Service_Unavailable,
         Error_Code     => [others => ' '],
         Error_Len      => 0,
         Resp_Len       => 0);
      if Drv = null or else Drv.Core.Reply_Q.Count = 0 then
         Found     := False;
         Has_Bytes := False;
         return;
      end if;
      declare
         H : constant PG_Core.Reply_Slot_Index := Drv.Core.Reply_Q.Head;
         Q : PG_Core.Queued_Reply renames Drv.Core.Reply_Q.Replies (H);
      begin
         Reply     := Q.Meta;
         Has_Bytes := (Q.Meta.Resp_Len > 0 and then Q.Resp_Pool_Idx > 0);
      end;
      Found := True;
   end Peek_Completed_Reply_Meta;

   function Peek_Completed_Reply_Bytes
     (Drv : access constant Driver_State)
      return access constant DB_Resp_Buffer
   is
      Idx : constant PG_Core.DB_Resp_Pool_Index :=
        Drv.Core.Reply_Q.Replies (Drv.Core.Reply_Q.Head).Resp_Pool_Idx;
   begin
      if Drv.Core.Reply_Q.Count > 0 and then Idx > 0 then
         return Drv.Core.Resp_Pool (Idx).Data'Access;
      end if;
      return null;
   end Peek_Completed_Reply_Bytes;

   procedure Consume_Completed_Reply (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      PG_Core.Consume_Completed_Reply_Core (Drv.Core);
   end Consume_Completed_Reply;

   procedure Append_Poll_FDs
     (Drv     : access constant Driver_State;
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
      if not Drv.Enabled then
         return;
      end if;

      if Drv.DNS_Job.Active then
         for N in DNS_Local.Nameserver_Index loop
            pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
            if Drv.DNS_UDP_FDs (N) /= POSIX.Invalid_FD
              and then Count < FDs'Length
            then
               Count := Count + 1;
               FDs (FDs'First + (Count - 1)) :=
                 (FD      => Drv.DNS_UDP_FDs (N),
                  Events  => POSIX.POLLIN,
                  Revents => 0);
               Map_Idx (Map_Idx'First + (Count - 1)) :=
                 HTTP2.Types.Octet (PG_DNS_UDP_Map_Base + N);
               Last := Count;
            end if;
         end loop;

         for QT in DNS_Resolver.Types.Query_Type loop
            pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
            declare
               use type HTTP_Client_Logic.Poll_Interest;
               Int : constant HTTP_Client_Logic.Poll_Interest :=
                 DNS_Coordinator.Sub_TCP_Poll_Interest
                   (Drv.DNS_Job.Subs (QT),
                    Drv.DNS_TCP_FDs (QT) /= POSIX.Invalid_FD);
               Tag : constant Positive :=
                 (if QT = DNS_Resolver.Types.Query_A
                  then PG_DNS_TCP_A_Tag
                  else PG_DNS_TCP_AAAA_Tag);
            begin
               if Int /= HTTP_Client_Logic.Poll_None
                 and then Count < FDs'Length
               then
                  Mask  := To_Poll_Mask (Int);
                  Count := Count + 1;
                  FDs (FDs'First + (Count - 1)) :=
                    (FD      => Drv.DNS_TCP_FDs (QT),
                     Events  => Mask,
                     Revents => 0);
                  Map_Idx (Map_Idx'First + (Count - 1)) :=
                    HTTP2.Types.Octet (Tag);
                  Last := Count;
               end if;
            end;
         end loop;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
         if Drv.Backend_IO (I).FD /= POSIX.Invalid_FD
           and then Count < FDs'Length
         then
            Mask := To_Poll_Mask
              (Backend_Poll_Interest
                 (Drv.Core.Backends (I).State,
                  Drv.Core.Backends (I).Tx_Len > 0));

            Count := Count + 1;
            FDs (FDs'First + (Count - 1)) :=
              (FD => Drv.Backend_IO (I).FD, Events => Mask, Revents => 0);
            Map_Idx (Map_Idx'First + (Count - 1)) := HTTP2.Types.Octet (I);
            Last := Count;
         end if;
      end loop;

      for I in Drv.Cancels'Range loop
         pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
         if Drv.Cancels (I).State /= Cancel_Unused
           and then Drv.Cancels (I).FD /= POSIX.Invalid_FD
           and then Count < FDs'Length
         then
            Mask := To_Poll_Mask
              (Cancel_Poll_Interest (Drv.Cancels (I).State));
            Count := Count + 1;
            FDs (FDs'First + (Count - 1)) :=
              (FD => Drv.Cancels (I).FD, Events => Mask, Revents => 0);
            Map_Idx (Map_Idx'First + (Count - 1)) :=
              HTTP2.Types.Octet (PG_Cancel_Map_Base + I);
            Last := Count;
         end if;
      end loop;
   end Append_Poll_FDs;

   procedure Step_State
     (Drv   : in out Driver_State;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv)
                    and then FDs'Length = Map'Length
                    and then (Last < First
                              or else (First >= 1
                                       and then Last <= FDs'Length)),
          Post   => State_Valid (Drv);

   procedure Step_State
     (Drv   : in out Driver_State;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
   is
      use Interfaces.C;
      Raw_Tag  : Natural;
      B_Idx    : PG_Core.Backend_Index;
      Rev      : short;
      ConnOK   : Boolean;
      StartOK  : Boolean;
      Space    : Natural;
      N_Read   : Natural;
      EOF      : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
      Rx_Chunk : PG_Wire.Types.Octet_Array (1 .. 4_096) := [others => 0];
   begin
      if Last < First then
         return;
      end if;

      for P in First .. Last loop
         pragma Loop_Invariant (State_Valid (Drv));
         Raw_Tag := Natural (Map (Map'First + (P - 1)));
         Rev     := FDs (FDs'First + (P - 1)).Revents;
         if Rev /= 0 then
            if Raw_Tag > PG_Cancel_Map_Base
              and then Raw_Tag - PG_Cancel_Map_Base <= Max_PG_Servers
            then
               Step_Cancel_Slot (Drv, Raw_Tag - PG_Cancel_Map_Base, Rev);
            elsif Raw_Tag > PG_DNS_UDP_Map_Base
              and then Raw_Tag - PG_DNS_UDP_Map_Base <=
                DNS_Local.Max_Nameservers
            then
               Step_PG_DNS_UDP (Drv, Raw_Tag - PG_DNS_UDP_Map_Base);
            elsif Raw_Tag = PG_DNS_TCP_A_Tag then
               Step_PG_DNS_TCP (Drv, DNS_Resolver.Types.Query_A, Rev);
            elsif Raw_Tag = PG_DNS_TCP_AAAA_Tag then
               Step_PG_DNS_TCP (Drv, DNS_Resolver.Types.Query_AAAA, Rev);
            elsif Raw_Tag in 1 .. Drv.Cfg.PG_Pool_Size
              and then Drv.Backend_IO (Raw_Tag).FD >= 0
            then
               B_Idx := Raw_Tag;
               if Drv.Core.Backends (B_Idx).State = Slot_Connecting then
                  POSIX.Check_Connect_Complete
                    (Drv.Backend_IO (B_Idx).FD, ConnOK);
                  if not ConnOK then
                     if Drv.Cfg.PG_Mode = PG_TCP
                       and then Drv.Backend_IO (B_Idx).Addr_Idx <
                                  Drv.PG_Addrs.Count
                     then
                        POSIX.Close_FD (Drv.Backend_IO (B_Idx).FD);
                        Drv.Backend_IO (B_Idx).Addr_Idx :=
                          Drv.Backend_IO (B_Idx).Addr_Idx + 1;
                        Try_Connect_Backend_TCP (Drv, B_Idx);
                     else
                        if Drv.Cfg.PG_Mode = PG_TCP then
                           Drv.PG_Addrs       := POSIX.Empty_DNS_List;
                           Drv.PG_Addrs_Exp_S := 0;
                        end if;
                        Logger.Log_Event
                          (Logger.Severity_WARNING, "pg_connect_retry",
                           "PostgreSQL async connect failed; retrying");
                        Drop_Backend (Drv, B_Idx);
                     end if;
                  else
                     Send_Startup_Packet (Drv, B_Idx, StartOK);
                     if not StartOK then
                        Drop_Backend (Drv, B_Idx);
                     end if;
                  end if;
               else
                  if POSIX.Event_Set (Rev, POSIX.POLLOUT) then
                     Flush_Backend_Tx (Drv, B_Idx);
                  end if;

                  if Drv.Backend_IO (B_Idx).FD >= 0
                    and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                              or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
                              or else POSIX.Event_Set (Rev, POSIX.POLLERR))
                  then
                     loop
                        pragma Loop_Invariant (State_Valid (Drv));
                        pragma Loop_Invariant
                          (Drv.Backend_IO (B_Idx).FD >= 0);
                        Space := Max_PG_Buf - Drv.Core.Backends (B_Idx).Rx_Len;
                        exit when Space = 0;
                        declare
                           Want : constant Positive :=
                             Positive'Min (Space, Rx_Chunk'Length);
                        begin
                           POSIX.Read_PG_Non_Blocking
                             (Drv.Backend_IO (B_Idx).FD,
                              Rx_Chunk (1 .. Want),
                              N_Read, EOF, WBlock, IO_OK);
                           if not IO_OK or else EOF then
                              Drop_Backend (Drv, B_Idx);
                              exit;
                           end if;
                           exit when WBlock or else N_Read = 0;
                           PG_Core.Append_Backend_Rx
                             (Drv.Core, B_Idx, Rx_Chunk (1 .. Want), N_Read);
                           Process_Backend_Rx (Drv, B_Idx);
                           exit when Drv.Backend_IO (B_Idx).FD < 0;
                        end;
                     end loop;
                  elsif POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
                     Drop_Backend (Drv, B_Idx);
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Step_State;

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
   is
   begin
      Step_State (Drv.all, FDs, First, Last, Map);
   end Step;

   procedure Maintain_Connections_State (Drv : in out Driver_State)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Maintain_Connections_State (Drv : in out Driver_State) is
      Now_Ms : Unsigned_64;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down then
         return;
      end if;

      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);

      if Drv.DNS_Job.Active
        and then DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0
      then
         declare
            T_H     : DNS_Resolver.Client.Slot_Index;
            Act     : DNS_Resolver.Client.Resolver_Action;
            Retry_B : DNS_Resolver.Types.Octet_Array
              (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
            Retry_L : Natural;
            Hit_QT  : DNS_Resolver.Types.Query_Type;
            Found_Q : Boolean;
         begin
            for Step_N in 1 .. DNS_Resolver.Types.Max_Inflight_Queries loop
               pragma Loop_Invariant (State_Valid (Drv));
               DNS_Resolver.Client.On_Tick
                 (Drv.DNS_State,
                  DNS_Resolver.Types.Timestamp_Ms (Now_Ms),
                  T_H, Act, Retry_B, Retry_L);
               exit when Act = DNS_Resolver.Client.Action_None;

               DNS_Coordinator.Find_Matching_Sub
                 (Drv.DNS_Job, T_H, Found_Q, Hit_QT);

               if not Found_Q then
                  if Act = DNS_Resolver.Client.Action_Query_Failed then
                     DNS_Resolver.Client.Release_Slot (Drv.DNS_State, T_H);
                  end if;
               elsif Act = DNS_Resolver.Client.Action_Send_UDP then
                  declare
                     S_OK : Boolean;
                  begin
                     if Drv.DNS_UDP_FDs (Drv.DNS_Job.NS_Idx) >= 0
                       and then Retry_L <= Retry_B'Length
                     then
                        POSIX.Send_UDP_Non_Blocking
                          (Drv.DNS_UDP_FDs (Drv.DNS_Job.NS_Idx),
                           Retry_B, Retry_L, S_OK);
                        pragma Unreferenced (S_OK);
                     end if;
                  end;
               elsif Act = DNS_Resolver.Client.Action_Query_Failed then
                  POSIX.Close_FD (Drv.DNS_TCP_FDs (Hit_QT));
                  DNS_Coordinator.On_Sub_Timeout
                    (Drv.DNS_State, Drv.DNS_Job, Hit_QT);
                  Evaluate_PG_DNS (Drv);
               end if;
            end loop;
         end;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Core.Backends (I).State = Slot_Disconnected
           and then Now_Ms >= Drv.Backend_IO (I).Reconnect_At_Ms
         then
            Start_Backend_Connect (Drv, I);
         end if;
      end loop;
   end Maintain_Connections_State;

   procedure Maintain_Connections (Drv : Driver_Access) is
   begin
      Maintain_Connections_State (Drv.all);
   end Maintain_Connections;

   procedure Check_Timeouts_State (Drv : in out Driver_State)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Check_Timeouts_State (Drv : in out Driver_State) is
      Now_Ms  : Unsigned_64;
      Actions : PG_Core.PG_Action_Set;
   begin
      if not Drv.Enabled then
         return;
      end if;

      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);

      for I in Drv.Cancels'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Cancels (I).State /= Cancel_Unused
           and then Server_Logic.Is_Deadline_Expired
                      (Drv.Cancels (I).Deadline_Ms > 0,
                       Now_Ms, Drv.Cancels (I).Deadline_Ms)
         then
            Close_Cancel_Slot (Drv.Cancels (I));
         end if;
      end loop;

      PG_Core.Sweep_Query_Timeouts (Drv.Core, Now_Ms, Actions);
      Apply_PG_Actions (Drv, Actions);
   end Check_Timeouts_State;

   procedure Check_Timeouts (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      Check_Timeouts_State (Drv.all);
   end Check_Timeouts;

   procedure Begin_Shutdown (Drv : Driver_Access) is
   begin
      Drv.Shutting_Down := True;
   end Begin_Shutdown;

   procedure Shutdown_And_Close_All_State (Drv : in out Driver_State)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Shutdown_And_Close_All_State (Drv : in out Driver_State) is
      Term_Buf : PG_Wire.Types.Octet_Array (1 .. 5) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      W_Stat   : PG_Wire.Types.Wire_Status;
      App_OK   : Boolean;
   begin
      Drv.Shutting_Down := True;
      Release_PG_DNS (Drv);
      for I in Drv.Cancels'Range loop
         Close_Cancel_Slot (Drv.Cancels (I));
      end loop;
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Backend_IO (I).FD >= 0 then
            if Drv.Core.Backends (I).State = Slot_Ready then
               PG_Wire.Frontend.Encode_Terminate (Term_Buf, Last, W_Stat);
               if PG_Wire.Types.Is_OK (W_Stat) then
                  PG_Core.Append_Backend_Tx
                    (Drv.Core, I, Term_Buf, Last, App_OK);
                  if App_OK then
                     Flush_Backend_Tx (Drv, I);
                  end if;
               end if;
            end if;
            Drop_Backend (Drv, I);
         end if;
      end loop;
      PG_Core.Clear_Replies (Drv.Core);
   end Shutdown_And_Close_All_State;

   procedure Shutdown_And_Close_All (Drv : Driver_Access) is
   begin
      Shutdown_And_Close_All_State (Drv.all);
   end Shutdown_And_Close_All;

   procedure Free_Driver is new Ada.Unchecked_Deallocation
     (Object => Driver_State, Name => Driver_Access);

   procedure Free (Drv : in out Driver_Access) is
   begin
      Free_Driver (Drv);
   end Free;

   function Next_Reconnect_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer
   is
      Now_Ms  : Unsigned_64;
      Best    : Natural;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down or else Default_Ms <= 0 then
         return Default_Ms;
      end if;

      Best   := Natural (Default_Ms);
      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);

      if Drv.DNS_Job.Active then
         declare
            Has_DL : Boolean;
            DL_Ms  : DNS_Resolver.Types.Timestamp_Ms;
         begin
            DNS_Resolver.Client.Next_Deadline (Drv.DNS_State, Has_DL, DL_Ms);
            Best := HTTP_Client_Logic.Compute_Min_Timeout_Ms
              (Best, Has_DL, Now_Ms, Unsigned_64 (DL_Ms));
         end;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Core.Backends (I).State = Slot_Disconnected then
            if Now_Ms >= Drv.Backend_IO (I).Reconnect_At_Ms then
               return 0;
            end if;
            Best := HTTP_Client_Logic.Compute_Min_Timeout_Ms
              (Best, True, Now_Ms, Drv.Backend_IO (I).Reconnect_At_Ms);
         end if;
      end loop;

      for I in PG_Core.Query_Index loop
         if Drv.Core.Queries (I).Active then
            Best := HTTP_Client_Logic.Compute_Min_Timeout_Ms
              (Best,
               Drv.Core.Queries (I).Waiting_Reply
               and then Drv.Core.Queries (I).Query_Deadline_Ms > 0,
               Now_Ms, Drv.Core.Queries (I).Query_Deadline_Ms);
            Best := HTTP_Client_Logic.Compute_Min_Timeout_Ms
              (Best,
               Drv.Core.Queries (I).In_Tx
               and then Drv.Core.Queries (I).Tx_Deadline_Ms > 0,
               Now_Ms, Drv.Core.Queries (I).Tx_Deadline_Ms);
         end if;
      end loop;

      return Integer (Best);
   end Next_Reconnect_Timeout_Ms;

end HTTP2_Webserver.PG_Driver;
