--  Implementation of HTTP2_Webserver.HTTP_Client_Driver (SPARK_Mode => On).

with Ada.Unchecked_Deallocation;
with Interfaces.C;
with PG_Wire.Types;
with TTL_Cache.Types;
with HTTP2_Webserver.Server_Logic;

package body HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => On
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
   use type TLS_Client.Types.Negotiated_ALPN;
   use type TTL_Cache.Types.Lookup_Status;
   use type POSIX.FD_Type;

   function To_Poll_Mask (I : Poll_Interest) return Interfaces.C.short
     with Global => null;

   procedure Invalidate_DNS
     (Cache : in out DNS_Cache_Table.Cache_Table;
      Host  : Bounded_Host)
     with Global => null,
          Pre    => DNS_Cache_Table.Table_Invariant (Cache),
          Post   => DNS_Cache_Table.Table_Invariant (Cache);

   procedure Close_Idle_Entry (E : in out Idle_Conn_Entry)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Idle_Entry_Valid (E),
          Post   => Idle_Entry_Valid (E) and then not E.Occupied;

   procedure Pop_Idle_Conn
     (Idle_Pool : in out Idle_Conn_Array;
      Host      : Bounded_Host;
      Port      : Port_Number;
      Use_TLS   : Boolean;
      CA_File   : String;
      CA_Len    : CA_Len_Type;
      FD        : out POSIX.FD_Type;
      TLS_Sess  : out TLS_Client.Session.Client_Session;
      Found     : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => (for all I in Idle_Pool'Range =>
                       Idle_Entry_Valid (Idle_Pool (I)))
                    and then CA_Len <= CA_File'Length,
          Post   => (for all I in Idle_Pool'Range =>
                       Idle_Entry_Valid (Idle_Pool (I)))
                    and then TLS_Client.Session.Valid_Session (TLS_Sess)
                    and then (if Found and then Use_TLS then
                                TLS_Client.Session.State (TLS_Sess) =
                                  TLS_Client.Types.State_Established
                              else
                                TLS_Client.Session.State (TLS_Sess) =
                                  TLS_Client.Types.State_Closed);

   procedure Park_Idle_Conn
     (Idle_Pool : in out Idle_Conn_Array;
      FD        : in out POSIX.FD_Type;
      Use_TLS   : in out Boolean;
      TLS_Sess  : in out TLS_Client.Session.Client_Session;
      Host      : Bounded_Host;
      Port      : Port_Number;
      CA_File   : String;
      CA_Len    : CA_Len_Type)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => (for all I in Idle_Pool'Range =>
                       Idle_Entry_Valid (Idle_Pool (I)))
                    and then CA_Len <= CA_File'Length
                    and then TLS_Client.Session.Valid_Session (TLS_Sess)
                    and then (if Use_TLS then
                                TLS_Client.Session.State (TLS_Sess) =
                                  TLS_Client.Types.State_Established),
          Post   => (for all I in Idle_Pool'Range =>
                       Idle_Entry_Valid (Idle_Pool (I)))
                    and then TLS_Client.Session.Valid_Session (TLS_Sess);

   Empty_Body_Buf : constant HTTP2.Types.Octet_Array (1 .. 0) :=
     [others => 0];

   procedure Close_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_Slot (Drv, Slot_Idx),
          Post   => State_Valid (Drv)
                    and then Drv.Slots (Slot_Idx).State = Slot_Unused;

   procedure Enqueue_Error_Reply_Direct
     (Drv         : in out Driver_State;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : Client_Status)
     with Global => null,
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Release_Slot_DNS
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Ensure_DNS_UDP_Socket
     (NS_List : in out HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search  : in out HTTP2_Webserver.DNS_Local.Search_Domain_List;
      UDP_FDs : in out DNS_UDP_FD_Array;
      NS_Idx  : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK      : out Boolean)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => HTTP2_Webserver.DNS_Local.Search_Domains_Valid (Search),
          Post   => HTTP2_Webserver.DNS_Local.Search_Domains_Valid (Search)
                    and then (if OK then UDP_FDs (NS_Idx) >= 0);

   procedure Start_Slot_DNS_Attempt
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Started  : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Begin_Slot_DNS_TCP
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      QT       : DNS_Resolver.Types.Query_Type)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Evaluate_Slot_DNS
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Step_DNS_UDP
     (Drv    : in out Driver_State;
      NS_Idx : HTTP2_Webserver.DNS_Local.Nameserver_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Step_DNS_TCP
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      QT       : DNS_Resolver.Types.Query_Type;
      Rev      : Interfaces.C.short)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Complete_Slot_Error
     (Drv       : in out Driver_State;
      Slot_Idx  : Slot_Index;
      Timed_Out : Boolean;
      Err       : Client_Status)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_Slot (Drv, Slot_Idx),
          Post   => State_Valid (Drv);

   procedure Complete_Slot_Success
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_Slot (Drv, Slot_Idx),
          Post   => State_Valid (Drv);

   procedure Begin_Protocol_Exchange
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Proto    : Protocol_Version)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_Slot (Drv, Slot_Idx)
                    and then (if Drv.Slots (Slot_Idx).Use_TLS then
                                TLS_Client.Session.State
                                  (Drv.Slots (Slot_Idx).TLS_Sess) =
                                    TLS_Client.Types.State_Established
                              else
                                TLS_Client.Session.State
                                  (Drv.Slots (Slot_Idx).TLS_Sess) =
                                    TLS_Client.Types.State_Closed),
          Post   => State_Valid (Drv);

   procedure Drive_TLS_Handshake
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.Slots (Slot_Idx).State = Slot_TLS_Handshaking,
          Post   => State_Valid (Drv);

   procedure Start_Connected_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.Slots (Slot_Idx).FD >= 0
                    and then TLS_Client.Session.State
                               (Drv.Slots (Slot_Idx).TLS_Sess) =
                                 TLS_Client.Types.State_Closed,
          Post   => State_Valid (Drv);

   procedure Try_Connect_Next_Endpoint
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Started  : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then TLS_Client.Session.State
                               (Drv.Slots (Slot_Idx).TLS_Sess) =
                                 TLS_Client.Types.State_Closed,
          Post   => State_Valid (Drv);

   procedure Try_Flush_Tx
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Failed   : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.Slots (Slot_Idx).State = Slot_Exchanging,
          Post   => State_Valid (Drv);

   procedure Drive_Exchange_Read
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.Slots (Slot_Idx).State = Slot_Exchanging,
          Post   => State_Valid (Drv);

   --  Persistent multiplexed HTTP/2 connection pool I/O shell helpers.
   procedure H2_Close_Conn_Transport
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_H2 (Drv, H_Idx),
          Post   => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).Core.State = H2C_Unused;

   procedure H2_Fail_Conn
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index;
      Err   : Client_Status)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_H2 (Drv, H_Idx),
          Post   => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).Core.State = H2C_Unused;

   procedure H2_Try_Flush_Tx
     (Drv    : in out Driver_State;
      H_Idx  : H2_Pool_Index;
      Failed : out Boolean)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).Core.State in
                               H2C_Open | H2C_Draining,
          Post   => State_Valid (Drv);

   procedure H2_Apply_Actions
     (Drv     : in out Driver_State;
      H_Idx   : H2_Pool_Index;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : out Boolean)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure H2_Enter_Open
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_H2 (Drv, H_Idx)
                    and then (if Drv.H2_Pool (H_Idx).Core.Use_TLS then
                                TLS_Client.Session.State
                                  (Drv.H2_Pool (H_Idx).TLS_Sess) =
                                    TLS_Client.Types.State_Established
                              else
                                TLS_Client.Session.State
                                  (Drv.H2_Pool (H_Idx).TLS_Sess) =
                                    TLS_Client.Types.State_Closed),
          Post   => State_Valid (Drv);

   procedure H2_Drive_TLS_Handshake
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).Core.State =
                               H2C_TLS_Handshaking,
          Post   => State_Valid (Drv);

   procedure H2_Start_Connected
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).FD >= 0
                    and then TLS_Client.Session.State
                               (Drv.H2_Pool (H_Idx).TLS_Sess) =
                                 TLS_Client.Types.State_Closed,
          Post   => State_Valid (Drv);

   procedure H2_Try_Connect_Next
     (Drv     : in out Driver_State;
      H_Idx   : H2_Pool_Index;
      Started : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then TLS_Client.Session.State
                               (Drv.H2_Pool (H_Idx).TLS_Sess) =
                                 TLS_Client.Types.State_Closed,
          Post   => State_Valid (Drv);

   procedure H2_Drive_Read
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then Drv.H2_Pool (H_Idx).Core.State in
                               H2C_Open | H2C_Draining,
          Post   => State_Valid (Drv);

   procedure H2_Step_Conn
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index;
      Rev   : Interfaces.C.short)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure H2_Submit_To_Pool
     (Drv          : in out Driver_State;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Addrs        : POSIX.DNS_Address_List;
      Req          : Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Outbound_Body_Len_Type;
      Req_Body_Idx : Body_Pool_Index;
      Timeout_Ms   : Positive;
      CA_File      : String;
      Accepted     : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv)
                    and then CA_File'Length <= Max_CA_Len
                    and then (Req_Body_Idx > 0
                              or else Req_Body_Len <= Req_Body'Length),
          Post   => State_Valid (Drv);

   function To_Poll_Mask (I : Poll_Interest) return Interfaces.C.short is
   begin
      case I is
         when Poll_None       => return 0;
         when Poll_Read       => return POSIX.POLLIN;
         when Poll_Write      => return POSIX.POLLOUT;
         when Poll_Read_Write => return 5;
      end case;
   end To_Poll_Mask;

   procedure Invalidate_DNS
     (Cache : in out DNS_Cache_Table.Cache_Table;
      Host  : Bounded_Host)
   is
      DNS_Key : TTL_Cache.Types.Cache_Key;
      Key_OK  : Boolean;
      Removed : Boolean;
   begin
      if not Is_Valid_Host (Host) then
         return;
      end if;
      TTL_Cache.Types.Make_Key_From_String
        (Unbracket_Host (Host), DNS_Key, Key_OK);
      if Key_OK then
         DNS_Cache_Table.Delete (Cache, DNS_Key, Removed);
         pragma Unreferenced (Removed);
      end if;
   end Invalidate_DNS;

   procedure Close_Idle_Entry (E : in out Idle_Conn_Entry) is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if TLS_Client.Session.State (E.TLS_Sess) /=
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
     (Idle_Pool : in out Idle_Conn_Array;
      Host      : Bounded_Host;
      Port      : Port_Number;
      Use_TLS   : Boolean;
      CA_File   : String;
      CA_Len    : CA_Len_Type;
      FD        : out POSIX.FD_Type;
      TLS_Sess  : out TLS_Client.Session.Client_Session;
      Found     : out Boolean)
   is
      Now_S : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
   begin
      FD    := POSIX.Invalid_FD;
      TLS_Client.Session.Init_Session (TLS_Sess);
      Found := False;
      for I in Idle_Pool'Range loop
         pragma Loop_Invariant
           (for all K in Idle_Pool'Range => Idle_Entry_Valid (Idle_Pool (K)));
         pragma Loop_Invariant (TLS_Client.Session.Valid_Session (TLS_Sess));
         pragma Loop_Invariant
           (if Found and then Use_TLS then
              TLS_Client.Session.State (TLS_Sess) =
                TLS_Client.Types.State_Established
            else
              TLS_Client.Session.State (TLS_Sess) =
                TLS_Client.Types.State_Closed);
         if Idle_Pool (I).Occupied then
            if Is_Idle_Expired
                 (Idle_Pool (I).Occupied, Now_S,
                  Idle_Pool (I).Last_Used, Idle_TTL_S)
            then
               Close_Idle_Entry (Idle_Pool (I));
            elsif not Found
              and then Idle_Pool (I).Use_TLS = Use_TLS
              and then Same_Host_Port_TLS
                         (Idle_Pool (I).Host, Idle_Pool (I).Port,
                          Idle_Pool (I).Use_TLS,
                          Idle_Pool (I).CA_File, Idle_Pool (I).CA_Len,
                          Host, Port, Use_TLS, CA_File, CA_Len)
            then
               FD                := Idle_Pool (I).FD;
               Idle_Pool (I).FD  := POSIX.Invalid_FD;
               if Idle_Pool (I).Use_TLS then
                  TLS_Sess := Idle_Pool (I).TLS_Sess;
                  TLS_Client.Session.Init_Session (Idle_Pool (I).TLS_Sess);
               end if;
               Idle_Pool (I).Use_TLS  := False;
               Idle_Pool (I).Occupied := False;
               Found                  := True;
            end if;
         end if;
      end loop;
   end Pop_Idle_Conn;

   procedure Park_Idle_Conn
     (Idle_Pool : in out Idle_Conn_Array;
      FD        : in out POSIX.FD_Type;
      Use_TLS   : in out Boolean;
      TLS_Sess  : in out TLS_Client.Session.Client_Session;
      Host      : Bounded_Host;
      Port      : Port_Number;
      CA_File   : String;
      CA_Len    : CA_Len_Type)
   is
      Now_S    : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      Slot_Idx : Positive := Idle_Pool'First;
      Oldest   : Integer_64 := Integer_64'Last;
      Has_Free : Boolean := False;
   begin
      if FD < 0 then
         return;
      end if;
      for I in Idle_Pool'Range loop
         pragma Loop_Invariant (Slot_Idx in Idle_Pool'Range);
         if not Idle_Pool (I).Occupied then
            Slot_Idx := I;
            Has_Free := True;
            exit;
         elsif Idle_Pool (I).Last_Used < Oldest then
            Oldest   := Idle_Pool (I).Last_Used;
            Slot_Idx := I;
         end if;
      end loop;
      if not Has_Free and then Idle_Pool (Slot_Idx).Occupied then
         Close_Idle_Entry (Idle_Pool (Slot_Idx));
      end if;
      Idle_Pool (Slot_Idx).Occupied  := True;
      Idle_Pool (Slot_Idx).FD        := FD;
      Idle_Pool (Slot_Idx).Use_TLS   := Use_TLS;
      if Use_TLS then
         Idle_Pool (Slot_Idx).TLS_Sess := TLS_Sess;
         TLS_Client.Session.Init_Session (TLS_Sess);
      else
         TLS_Client.Session.Init_Session (Idle_Pool (Slot_Idx).TLS_Sess);
      end if;
      Idle_Pool (Slot_Idx).Host      := Host;
      Idle_Pool (Slot_Idx).Port      := Port;
      Idle_Pool (Slot_Idx).CA_File   := [others => ' '];
      Idle_Pool (Slot_Idx).CA_Len    := CA_Len;
      if CA_Len > 0 then
         Idle_Pool (Slot_Idx).CA_File (1 .. CA_Len) :=
           CA_File (CA_File'First .. CA_File'First + (CA_Len - 1));
      end if;
      Idle_Pool (Slot_Idx).Last_Used := Now_S;
      FD      := POSIX.Invalid_FD;
      Use_TLS := False;
   end Park_Idle_Conn;

   procedure Reset_Outbound_Slot
     (S         : in out Outbound_Slot;
      Body_Pool : in out Body_Pool_Array)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => S.Tx_Sent <= S.Tx_Len
                    and then TLS_Client.Session.Valid_Session (S.TLS_Sess)
                    and then HTTP_Client.Session.Exchange_Valid (S.Exch),
          Post   => Outbound_Slot_Valid (S)
                    and then S.State = Slot_Unused;

   procedure Reset_Outbound_Slot
     (S         : in out Outbound_Slot;
      Body_Pool : in out Body_Pool_Array)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if TLS_Client.Session.State (S.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (S.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      POSIX.Close_FD (S.FD);
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (S.DNS_TCP_FDs (QT));
      end loop;
      H2_Pool_Machine.Free_Body_Buf (Body_Pool, S.Req_Body_Idx);
      H2_Pool_Machine.Free_Body_Buf (Body_Pool, S.Resp_Body_Idx);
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
   end Reset_Outbound_Slot;

   procedure Close_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
   begin
      Reset_Outbound_Slot (Drv.Slots (Slot_Idx), Drv.Body_Pool);
   end Close_Slot;

   procedure Release_Slot_DNS
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
   begin
      DNS_Coordinator.Release_Sub_Queries
        (Drv.DNS_State, Drv.Slots (Slot_Idx).DNS_Job);
      for QT in DNS_Resolver.Types.Query_Type loop
         POSIX.Close_FD (Drv.Slots (Slot_Idx).DNS_TCP_FDs (QT));
      end loop;
      Drv.Slots (Slot_Idx).DNS_Job.Active := False;
   end Release_Slot_DNS;

   procedure Ensure_DNS_UDP_Socket
     (NS_List : in out HTTP2_Webserver.DNS_Local.Nameserver_List;
      Search  : in out HTTP2_Webserver.DNS_Local.Search_Domain_List;
      UDP_FDs : in out DNS_UDP_FD_Array;
      NS_Idx  : HTTP2_Webserver.DNS_Local.Nameserver_Index;
      OK      : out Boolean)
   is
   begin
      OK := False;
      if NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (NS_List, Search);
      end if;
      if NS_Idx > NS_List.Count then
         return;
      end if;
      if UDP_FDs (NS_Idx) >= 0 then
         OK := True;
         return;
      end if;
      POSIX.Open_UDP_Endpoint_Non_Blocking
        (NS_List.Items (NS_Idx), UDP_FDs (NS_Idx), OK);
   end Ensure_DNS_UDP_Socket;

   procedure Run_Slot_DNS_Attempt
     (DNS_Job     : in out HTTP2_Webserver.DNS_Coordinator.DNS_Job_Core;
      DNS_TCP_FDs : in out DNS_TCP_FD_Array;
      DNS_State   : in out DNS_Resolver.Client.Resolver_State;
      DNS_NS_List : in out HTTP2_Webserver.DNS_Local.Nameserver_List;
      DNS_Search  : in out HTTP2_Webserver.DNS_Local.Search_Domain_List;
      DNS_UDP_FDs : in out DNS_UDP_FD_Array;
      DNS_Next_ID : in out Interfaces.Unsigned_16;
      Started     : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => POSIX.OS_Runtime),
          Pre    => DNS_Resolver.Client.Slots_Well_Formed (DNS_State)
                    and then HTTP2_Webserver.DNS_Local.Search_Domains_Valid
                               (DNS_Search),
          Post   => DNS_Resolver.Client.Slots_Well_Formed (DNS_State)
                    and then HTTP2_Webserver.DNS_Local.Search_Domains_Valid
                               (DNS_Search);

   procedure Run_Slot_DNS_Attempt
     (DNS_Job     : in out HTTP2_Webserver.DNS_Coordinator.DNS_Job_Core;
      DNS_TCP_FDs : in out DNS_TCP_FD_Array;
      DNS_State   : in out DNS_Resolver.Client.Resolver_State;
      DNS_NS_List : in out HTTP2_Webserver.DNS_Local.Nameserver_List;
      DNS_Search  : in out HTTP2_Webserver.DNS_Local.Search_Domain_List;
      DNS_UDP_FDs : in out DNS_UDP_FD_Array;
      DNS_Next_ID : in out Interfaces.Unsigned_16;
      Started     : out Boolean)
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
         POSIX.Close_FD (DNS_TCP_FDs (QT));
      end loop;

      if DNS_NS_List.Count = 0 then
         POSIX.Load_Resolv_Conf (DNS_NS_List, DNS_Search);
      end if;
      if DNS_NS_List.Count = 0
        or else DNS_Job.Cand_Idx > DNS_Job.Cands.Count
      then
         DNS_Coordinator.Release_Sub_Queries (DNS_State, DNS_Job);
         DNS_Job.Active := False;
         return;
      end if;

      --  Skip any nameserver whose UDP socket cannot be opened (e.g. IPv6 NS
      --  in an IPv4-only container).
      loop
         pragma Loop_Invariant
           (DNS_Resolver.Client.Slots_Well_Formed (DNS_State));
         pragma Loop_Invariant
           (HTTP2_Webserver.DNS_Local.Search_Domains_Valid (DNS_Search));
         Ensure_DNS_UDP_Socket
           (DNS_NS_List, DNS_Search, DNS_UDP_FDs, DNS_Job.NS_Idx, UDP_OK);
         exit when UDP_OK;
         if DNS_Job.NS_Idx >= DNS_NS_List.Count then
            DNS_Coordinator.Release_Sub_Queries (DNS_State, DNS_Job);
            DNS_Job.Active := False;
            return;
         end if;
         DNS_Job.NS_Idx := DNS_Job.NS_Idx + 1;
      end loop;

      DNS_Coordinator.Prepare_UDP_Attempt
        (Resolver    => DNS_State,
         Job         => DNS_Job,
         Next_ID     => DNS_Next_ID,
         Now_Ms      => Now_Ms,
         Packets     => Packets,
         Packet_Lens => Lens,
         Prepared    => Prepared,
         Any_Ready   => Any_Ready);

      if Any_Ready and then DNS_UDP_FDs (DNS_Job.NS_Idx) >= 0 then
         declare
            UDP_FD : constant POSIX.FD_Type := DNS_UDP_FDs (DNS_Job.NS_Idx);
         begin
            for QT in DNS_Resolver.Types.Query_Type loop
               pragma Loop_Invariant
                 (DNS_Resolver.Client.Slots_Well_Formed (DNS_State));
               if Prepared (QT) then
                  POSIX.Send_UDP_Non_Blocking
                    (UDP_FD, Packets (QT), Lens (QT), S_OK);
                  if S_OK then
                     Any_Sent := True;
                  else
                     DNS_Coordinator.On_UDP_Send_Failed
                       (DNS_State, DNS_Job, QT);
                  end if;
               end if;
            end loop;
         end;
      end if;

      DNS_Job.Active := Any_Sent;
      Started        := Any_Sent;
   end Run_Slot_DNS_Attempt;

   procedure Start_Slot_DNS_Attempt
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Started  : out Boolean)
   is
   begin
      Run_Slot_DNS_Attempt
        (DNS_Job     => Drv.Slots (Slot_Idx).DNS_Job,
         DNS_TCP_FDs => Drv.Slots (Slot_Idx).DNS_TCP_FDs,
         DNS_State   => Drv.DNS_State,
         DNS_NS_List => Drv.DNS_NS_List,
         DNS_Search  => Drv.DNS_Search,
         DNS_UDP_FDs => Drv.DNS_UDP_FDs,
         DNS_Next_ID => Drv.DNS_Next_ID,
         Started     => Started);
   end Start_Slot_DNS_Attempt;

   procedure Begin_Slot_DNS_TCP
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      QT       : DNS_Resolver.Types.Query_Type)
   is
      NS_Ep   : POSIX.Resolved_Endpoint := POSIX.Empty_Endpoint;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      POSIX.Close_FD (Drv.Slots (Slot_Idx).DNS_TCP_FDs (QT));

      if Drv.Slots (Slot_Idx).DNS_Job.NS_Idx > Drv.DNS_NS_List.Count then
         DNS_Coordinator.On_Sub_TCP_Error
           (Drv.DNS_State, Drv.Slots (Slot_Idx).DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      declare
         Idx : constant DNS_Local.Nameserver_Index :=
           Drv.Slots (Slot_Idx).DNS_Job.NS_Idx;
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
           (NS_Ep, NS.Port, Drv.Slots (Slot_Idx).DNS_TCP_FDs (QT),
            In_Prog, Conn_OK);
      end;

      if not Conn_OK then
         DNS_Coordinator.On_Sub_TCP_Error
           (Drv.DNS_State, Drv.Slots (Slot_Idx).DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
         return;
      end if;

      Drv.Slots (Slot_Idx).DNS_Job.Subs (QT).TCP_Connecting := In_Prog;
   end Begin_Slot_DNS_TCP;

   procedure Evaluate_Slot_DNS
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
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
      Use_H2      : constant Boolean := Drv.Slots (Slot_Idx).Use_H2_After_DNS;
   begin
      if Drv.Slots (Slot_Idx).State /= Slot_Resolving_DNS then
         return;
      end if;

      DNS_Coordinator.Evaluate_Job
        (Resolver        => Drv.DNS_State,
         Job             => Drv.Slots (Slot_Idx).DNS_Job,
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
               POSIX.Close_FD (Drv.Slots (Slot_Idx).DNS_TCP_FDs (QT));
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
            if (not Merged.Has_Min_TTL or else Merged.Min_TTL > 0)
              and then Is_Valid_Host (Drv.Slots (Slot_Idx).Req.Host)
            then
               declare
                  Host_Str : constant String :=
                    Unbracket_Host (Drv.Slots (Slot_Idx).Req.Host);
                  P_Stat   : TTL_Cache.Types.Put_Status;
               begin
                  Now_Sec := POSIX.Current_Monotonic_Seconds;
                  TTL_Cache.Types.Make_Key_From_String
                    (Host_Str, DNS_Key, Key_OK);
                  if Key_OK and then TTL_Sec > 0 then
                     DNS_Cache_Table.Put
                       (Drv.DNS_Cache, DNS_Key, Addrs,
                        Now_Sec, TTL_Sec, P_Stat);
                     pragma Unreferenced (P_Stat);
                  end if;
               end;
            end if;

            if Use_H2 then
               declare
                  HTTP_Conn   : constant Positive :=
                    Drv.Slots (Slot_Idx).HTTP_Conn;
                  Stream_ID   : constant HTTP2.Types.Non_Zero_Stream_ID :=
                    Drv.Slots (Slot_Idx).Stream_ID;
                  Request_Tag : constant Request_Tag_Type :=
                    Drv.Slots (Slot_Idx).Request_Tag;
                  Head_Only   : constant Boolean :=
                    Drv.Slots (Slot_Idx).Head_Only;
                  Req_Copy    : constant Request_Spec :=
                    Drv.Slots (Slot_Idx).Req;
                  Body_Len    : constant Outbound_Body_Len_Type :=
                    Drv.Slots (Slot_Idx).Req_Body_Len;
                  Body_Idx    : constant Body_Pool_Index :=
                    Drv.Slots (Slot_Idx).Req_Body_Idx;
                  CA_Len      : constant CA_Len_Type :=
                    Drv.Slots (Slot_Idx).CA_Len;
                  CA_Copy     : constant String :=
                    Drv.Slots (Slot_Idx).CA_File (1 .. CA_Len);
                  Timeout_Ms  : constant Positive :=
                    Drv.Slots (Slot_Idx).Timeout_Ms;
                  H2_Acc      : Boolean;
               begin
                  Drv.Slots (Slot_Idx).Req_Body_Idx := 0;
                  Close_Slot (Drv, Slot_Idx);
                  if Body_Len = 0 or else Body_Idx > 0 then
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
                  else
                     H2_Acc := False;
                  end if;
                  if not H2_Acc then
                     if Body_Idx > 0 then
                        Drv.Body_Pool (Body_Idx).In_Use := False;
                     end if;
                     Enqueue_Error_Reply_Direct
                       (Drv, HTTP_Conn, Stream_ID, Request_Tag, Head_Only,
                        False, Status_Protocol_Error);
                  end if;
               end;
               return;
            end if;

            Drv.Slots (Slot_Idx).Addrs    := Addrs;
            Drv.Slots (Slot_Idx).Addr_Idx := 1;
            Try_Connect_Next_Endpoint (Drv, Slot_Idx, Started);
            if not Started then
               Invalidate_DNS (Drv.DNS_Cache, Drv.Slots (Slot_Idx).Req.Host);
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
            end if;
            return;

         when DNS_Next_NS =>
            Start_Slot_DNS_Attempt (Drv, Slot_Idx, Started);
            if Started then
               return;
            end if;
            if Drv.Slots (Slot_Idx).DNS_Job.Cand_Idx <
                 Drv.Slots (Slot_Idx).DNS_Job.Cands.Count
            then
               Drv.Slots (Slot_Idx).DNS_Job.Cand_Idx :=
                 Drv.Slots (Slot_Idx).DNS_Job.Cand_Idx + 1;
               Drv.Slots (Slot_Idx).DNS_Job.NS_Idx   := 1;
               Drv.Slots (Slot_Idx).DNS_Job.Active   := True;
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

      Release_Slot_DNS (Drv, Slot_Idx);
      Complete_Slot_Error
        (Drv, Slot_Idx, Was_Timeout, Status_Protocol_Error);
   end Evaluate_Slot_DNS;

   procedure Step_DNS_UDP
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
      Target_Idx    : Natural;
      Target_QT     : DNS_Resolver.Types.Query_Type :=
        DNS_Resolver.Types.Query_A;
      Found_Sub     : Boolean;
      Need_Open_TCP : Boolean;
      Need_Eval     : Boolean;
   begin
      if Drv.DNS_UDP_FDs (NS_Idx) < 0 then
         return;
      end if;

      for Round in 1 .. 32 loop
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
            Target_Idx := 0;
            for I in Drv.Slots'Range loop
               pragma Loop_Invariant (Target_Idx = 0);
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

   procedure Step_Slot_DNS_TCP_IO
     (S         : in out Outbound_Slot;
      Resolver  : in out DNS_Resolver.Client.Resolver_State;
      QT        : DNS_Resolver.Types.Query_Type;
      Rev       : Interfaces.C.short;
      Need_Fail : out Boolean;
      Need_Eval : out Boolean)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => Outbound_Slot_Valid (S)
                    and then DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post   => Outbound_Slot_Valid (S)
                    and then DNS_Resolver.Client.Slots_Well_Formed (Resolver);

   procedure Step_Slot_DNS_TCP_IO
     (S         : in out Outbound_Slot;
      Resolver  : in out DNS_Resolver.Client.Resolver_State;
      QT        : DNS_Resolver.Types.Query_Type;
      Rev       : Interfaces.C.short;
      Need_Fail : out Boolean;
      Need_Eval : out Boolean)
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
   begin
      Need_Fail := False;
      Need_Eval := False;

      if S.State /= Slot_Resolving_DNS
        or else S.DNS_Job.Subs (QT).State /= DNS_Coordinator.Sub_In_Flight
        or else S.DNS_TCP_FDs (QT) < 0
      then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL)
        or else POSIX.Event_Set (Rev, POSIX.POLLERR)
      then
         Need_Fail := True;
         return;
      end if;

      if S.DNS_Job.Subs (QT).TCP_Connecting then
         POSIX.Check_Connect_Complete (S.DNS_TCP_FDs (QT), Conn_OK);
         if not Conn_OK then
            Need_Fail := True;
            return;
         end if;
         S.DNS_Job.Subs (QT).TCP_Connecting := False;
      end if;

      if S.DNS_Job.Subs (QT).TCP_Len <= S.DNS_Job.Subs (QT).TCP_Buf'Length
        and then S.DNS_Job.Subs (QT).TCP_Sent < S.DNS_Job.Subs (QT).TCP_Len
      then
         POSIX.Write_DNS_Non_Blocking
           (S.DNS_TCP_FDs (QT),
            S.DNS_Job.Subs (QT).TCP_Buf
              (S.DNS_Job.Subs (QT).TCP_Sent + 1 ..
                 S.DNS_Job.Subs (QT).TCP_Len),
            S.DNS_Job.Subs (QT).TCP_Len - S.DNS_Job.Subs (QT).TCP_Sent,
            Sent, WBlock, IO_OK);
         if not IO_OK then
            Need_Fail := True;
            return;
         end if;
         if not WBlock and then Sent > 0 then
            S.DNS_Job.Subs (QT).TCP_Sent :=
              S.DNS_Job.Subs (QT).TCP_Sent + Sent;
         end if;
         if S.DNS_Job.Subs (QT).TCP_Sent < S.DNS_Job.Subs (QT).TCP_Len then
            return;
         end if;
      end if;

      if (POSIX.Event_Set (Rev, POSIX.POLLIN)
          or else POSIX.Event_Set (Rev, POSIX.POLLHUP))
        and then S.DNS_TCP_FDs (QT) >= 0
      then
         POSIX.Read_DNS_Non_Blocking
           (S.DNS_TCP_FDs (QT), Rx_Buf, Got, EOF_F, WBlock, IO_OK);
         if not IO_OK or else (EOF_F and then Got = 0) then
            Need_Fail := True;
            return;
         end if;

         if not WBlock and then Got > 0 then
            DNS_Coordinator.On_Sub_TCP_Data
              (Resolver       => Resolver,
               Job            => S.DNS_Job,
               QT             => QT,
               Input          => Rx_Buf (1 .. Got),
               Need_Close_TCP => Need_Close_TCP,
               Need_Eval      => Need_Eval);
            if Need_Close_TCP then
               POSIX.Close_FD (S.DNS_TCP_FDs (QT));
            end if;
         end if;
      end if;
   end Step_Slot_DNS_TCP_IO;

   procedure Step_DNS_TCP
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      QT       : DNS_Resolver.Types.Query_Type;
      Rev      : Interfaces.C.short)
   is
      Need_Fail : Boolean;
      Need_Eval : Boolean;
   begin
      Step_Slot_DNS_TCP_IO
        (S         => Drv.Slots (Slot_Idx),
         Resolver  => Drv.DNS_State,
         QT        => QT,
         Rev       => Rev,
         Need_Fail => Need_Fail,
         Need_Eval => Need_Eval);
      if Need_Fail then
         POSIX.Close_FD (Drv.Slots (Slot_Idx).DNS_TCP_FDs (QT));
         DNS_Coordinator.On_Sub_TCP_Error
           (Drv.DNS_State, Drv.Slots (Slot_Idx).DNS_Job, QT);
         Evaluate_Slot_DNS (Drv, Slot_Idx);
      elsif Need_Eval then
         Evaluate_Slot_DNS (Drv, Slot_Idx);
      end if;
   end Step_DNS_TCP;

   procedure Enqueue_Error_Reply_Direct
     (Drv         : in out Driver_State;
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

   procedure Complete_Slot_Error
     (Drv       : in out Driver_State;
      Slot_Idx  : Slot_Index;
      Timed_Out : Boolean;
      Err       : Client_Status)
   is
      H_Conn : constant Positive := Drv.Slots (Slot_Idx).HTTP_Conn;
      SID    : constant HTTP2.Types.Non_Zero_Stream_ID :=
        Drv.Slots (Slot_Idx).Stream_ID;
      R_Tag  : constant Request_Tag_Type := Drv.Slots (Slot_Idx).Request_Tag;
      H_Only : constant Boolean := Drv.Slots (Slot_Idx).Head_Only;
   begin
      Close_Slot (Drv, Slot_Idx);
      Enqueue_Error_Reply_Direct
        (Drv, H_Conn, SID, R_Tag, H_Only, Timed_Out, Err);
   end Complete_Slot_Error;

   procedure Complete_Slot_Success
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
      Resp_Head : constant Response_Head :=
        HTTP_Client.Session.Get_Response_Head (Drv.Slots (Slot_Idx).Exch);
   begin
      H2_Pool_Machine.Enqueue_Success_Reply
        (Drv.Reply_Q, Drv.Body_Pool,
         Drv.Slots (Slot_Idx).HTTP_Conn,
         Drv.Slots (Slot_Idx).Stream_ID,
         Drv.Slots (Slot_Idx).Request_Tag,
         Drv.Slots (Slot_Idx).Head_Only,
         Resp_Head,
         Drv.Slots (Slot_Idx).Resp_Body_Idx,
         Drv.Slots (Slot_Idx).Resp_Body_Len);
      if Drv.Slots (Slot_Idx).Actual_Proto = Proto_HTTP_1_1
        and then not Resp_Head.Connection_Close
        and then Drv.Slots (Slot_Idx).FD >= 0
        and then (not Drv.Slots (Slot_Idx).Use_TLS
                  or else TLS_Client.Session.State
                            (Drv.Slots (Slot_Idx).TLS_Sess) =
                              TLS_Client.Types.State_Established)
      then
         Park_Idle_Conn
           (Drv.Idle_Pool,
            Drv.Slots (Slot_Idx).FD,
            Drv.Slots (Slot_Idx).Use_TLS,
            Drv.Slots (Slot_Idx).TLS_Sess,
            Drv.Slots (Slot_Idx).Req.Host,
            Drv.Slots (Slot_Idx).Req.Port,
            Drv.Slots (Slot_Idx).CA_File,
            Drv.Slots (Slot_Idx).CA_Len);
      end if;
      Close_Slot (Drv, Slot_Idx);
   end Complete_Slot_Success;

   procedure Begin_Protocol_Exchange
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Proto    : Protocol_Version)
   is
      St     : Client_Status;
      Failed : Boolean;
      Out_L  : Natural;
   begin
      Drv.Slots (Slot_Idx).Actual_Proto := Proto;
      HTTP_Client.Session.Initialize (Drv.Slots (Slot_Idx).Exch, Proto, St);
      if St /= Status_OK then
         Complete_Slot_Error (Drv, Slot_Idx, False, St);
         return;
      end if;

      if Drv.Slots (Slot_Idx).Req_Body_Len > 0
        and then Drv.Slots (Slot_Idx).Req_Body_Idx > 0
      then
         HTTP_Client.Session.Begin_Request
           (Exch     => Drv.Slots (Slot_Idx).Exch,
            Req      => Drv.Slots (Slot_Idx).Req,
            Req_Body => Drv.Body_Pool (Drv.Slots (Slot_Idx).Req_Body_Idx).Data
                          (1 .. Drv.Slots (Slot_Idx).Req_Body_Len),
            Out_Buf  => Drv.Slots (Slot_Idx).Tx_Buf,
            Out_Len  => Out_L,
            Status   => St);
      elsif Drv.Slots (Slot_Idx).Req_Body_Len = 0 then
         HTTP_Client.Session.Begin_Request
           (Exch     => Drv.Slots (Slot_Idx).Exch,
            Req      => Drv.Slots (Slot_Idx).Req,
            Req_Body => Empty_Body_Buf (1 .. 0),
            Out_Buf  => Drv.Slots (Slot_Idx).Tx_Buf,
            Out_Len  => Out_L,
            Status   => St);
      else
         St    := Status_Invalid_Request;
         Out_L := 0;
      end if;
      if St /= Status_OK or else Out_L > Tx_Len_Type'Last then
         Complete_Slot_Error (Drv, Slot_Idx, False, St);
         return;
      end if;

      Drv.Slots (Slot_Idx).Tx_Len        := Out_L;
      Drv.Slots (Slot_Idx).Tx_Sent       := 0;
      Drv.Slots (Slot_Idx).Resp_Body_Len := 0;
      Drv.Slots (Slot_Idx).State         := Slot_Exchanging;
      Try_Flush_Tx (Drv, Slot_Idx, Failed);
      pragma Unreferenced (Failed);
   end Begin_Protocol_Exchange;

   procedure Drive_TLS_Handshake
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
      TLS_Stat : TLS_Client.Types.Status_Code;
      Neg_ALPN : TLS_Client.Types.Negotiated_ALPN;
      Proto    : Protocol_Version;
   begin
      TLS_Client.Session.Handshake (Drv.Slots (Slot_Idx).TLS_Sess, TLS_Stat);
      case Classify_TLS_Status (TLS_Stat) is
         when TLS_Done =>
            Drv.Slots (Slot_Idx).TLS_Want_Read  := False;
            Drv.Slots (Slot_Idx).TLS_Want_Write := False;
            TLS_Client.Session.Get_Negotiated_ALPN
              (Drv.Slots (Slot_Idx).TLS_Sess, Neg_ALPN, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK
              and then Neg_ALPN = TLS_Client.Types.Negotiated_H2
            then
               Proto := Proto_HTTP_2;
            elsif Drv.Slots (Slot_Idx).Proto_Pref = Force_HTTP_2 then
               Proto := Proto_HTTP_2;
            else
               Proto := Proto_HTTP_1_1;
            end if;
            Begin_Protocol_Exchange (Drv, Slot_Idx, Proto);
         when TLS_Want_Read =>
            Drv.Slots (Slot_Idx).TLS_Want_Read  := True;
            Drv.Slots (Slot_Idx).TLS_Want_Write := False;
         when TLS_Want_Write =>
            Drv.Slots (Slot_Idx).TLS_Want_Read  := False;
            Drv.Slots (Slot_Idx).TLS_Want_Write := True;
         when TLS_Failed =>
            Complete_Slot_Error (Drv, Slot_Idx, False, Status_Protocol_Error);
      end case;
   end Drive_TLS_Handshake;

   procedure Start_Connected_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      if Drv.Slots (Slot_Idx).Use_TLS then
         if not Is_Valid_Host (Drv.Slots (Slot_Idx).Req.Host) then
            Complete_Slot_Error
              (Drv, Slot_Idx, False, Status_Invalid_Request);
            return;
         end if;
         declare
            Host_Str : constant String :=
              Unbracket_Host (Drv.Slots (Slot_Idx).Req.Host);
            CA_Str   : constant String :=
              Drv.Slots (Slot_Idx).CA_File (1 .. Drv.Slots (Slot_Idx).CA_Len);
         begin
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str)
              or else not TLS_Client.Types.Is_Valid_CA_Path (CA_Str)
            then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Invalid_Request);
               return;
            end if;
            TLS_Client.Session.Open
              (S           => Drv.Slots (Slot_Idx).TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD
                                (Drv.Slots (Slot_Idx).FD),
               Server_Name => Host_Str,
               CA_File     => CA_Str,
               Status      => TLS_Stat,
               ALPN        => To_ALPN (Drv.Slots (Slot_Idx).Proto_Pref));
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            end if;
            Drv.Slots (Slot_Idx).State := Slot_TLS_Handshaking;
            Drive_TLS_Handshake (Drv, Slot_Idx);
         end;
      else
         Begin_Protocol_Exchange
           (Drv, Slot_Idx,
            (if Drv.Slots (Slot_Idx).Proto_Pref = Force_HTTP_2
             then Proto_HTTP_2
             else Proto_HTTP_1_1));
      end if;
   end Start_Connected_Slot;

   procedure Try_Connect_Next_Endpoint
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Started  : out Boolean)
   is
      FD      : POSIX.FD_Type;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      Started := False;
      while Drv.Slots (Slot_Idx).Addr_Idx <= Drv.Slots (Slot_Idx).Addrs.Count
      loop
         pragma Loop_Invariant (State_Valid (Drv));
         pragma Loop_Invariant
           (TLS_Client.Session.State (Drv.Slots (Slot_Idx).TLS_Sess) =
              TLS_Client.Types.State_Closed);
         POSIX.Connect_Endpoint_Non_Blocking
           (Drv.Slots (Slot_Idx).Addrs.Items (Drv.Slots (Slot_Idx).Addr_Idx),
            Drv.Slots (Slot_Idx).Req.Port, FD, In_Prog, Conn_OK);
         if Conn_OK then
            Drv.Slots (Slot_Idx).FD := FD;
            if In_Prog then
               Drv.Slots (Slot_Idx).State := Slot_Connecting;
            else
               Start_Connected_Slot (Drv, Slot_Idx);
            end if;
            Started := True;
            return;
         end if;
         Drv.Slots (Slot_Idx).Addr_Idx := Drv.Slots (Slot_Idx).Addr_Idx + 1;
      end loop;
   end Try_Connect_Next_Endpoint;

   procedure Retry_Stale_Idle_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Retried  : out Boolean)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid_Except_Slot (Drv, Slot_Idx),
          Post   => State_Valid_Except_Slot (Drv, Slot_Idx)
                    and then (if Retried then State_Valid (Drv));

   procedure Retry_Stale_Idle_Slot
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Retried  : out Boolean)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      Retried := False;
      if not Drv.Slots (Slot_Idx).Reused_Idle_Conn
        or else Drv.Slots (Slot_Idx).Resp_Body_Len > 0
      then
         return;
      end if;
      if TLS_Client.Session.State (Drv.Slots (Slot_Idx).TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (Drv.Slots (Slot_Idx).TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      POSIX.Close_FD (Drv.Slots (Slot_Idx).FD);
      Drv.Slots (Slot_Idx).State            := Slot_Connecting;
      Drv.Slots (Slot_Idx).Reused_Idle_Conn := False;
      Drv.Slots (Slot_Idx).Tx_Len           := 0;
      Drv.Slots (Slot_Idx).Tx_Sent          := 0;
      Try_Connect_Next_Endpoint (Drv, Slot_Idx, Retried);
      if not Retried then
         Invalidate_DNS (Drv.DNS_Cache, Drv.Slots (Slot_Idx).Req.Host);
      end if;
   end Retry_Stale_Idle_Slot;

   type Flush_Step_Result is
     (Flush_Continue, Flush_Done, Flush_Retry_Or_Fail, Flush_Hard_Fail);

   procedure Flush_Slot_Tx_Loop
     (S      : in out Outbound_Slot;
      Result : out Flush_Step_Result)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Outbound_Slot_Valid (S)
                    and then S.State = Slot_Exchanging,
          Post   => S.Tx_Sent <= S.Tx_Len
                    and then TLS_Client.Session.Valid_Session (S.TLS_Sess)
                    and then HTTP_Client.Session.Exchange_Valid (S.Exch)
                    and then (if Result in Flush_Continue | Flush_Done then
                                Outbound_Slot_Valid (S));

   procedure Flush_Slot_Tx_Loop
     (S      : in out Outbound_Slot;
      Result : out Flush_Step_Result)
   is
      TLS_Tx    : TLS_Client.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size) := [others => 0];
      TLS_Stat  : TLS_Client.Types.Status_Code;
      Sent      : Natural;
      WBlock    : Boolean;
      IO_OK     : Boolean;
      Rem_Bytes : Natural;
   begin
      while S.Tx_Sent < S.Tx_Len loop
         pragma Loop_Invariant (Outbound_Slot_Valid (S));
         pragma Loop_Invariant (S.State = Slot_Exchanging);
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
                  Result           := Flush_Done;
                  return;
               when TLS_Want_Write =>
                  S.TLS_Want_Read  := False;
                  S.TLS_Want_Write := True;
                  Result           := Flush_Done;
                  return;
               when TLS_Failed =>
                  Result := Flush_Retry_Or_Fail;
                  return;
            end case;
         else
            if S.FD < 0 then
               Result := Flush_Hard_Fail;
               return;
            end if;
            POSIX.Write_Non_Blocking
              (S.FD, S.Tx_Buf (S.Tx_Sent + 1 .. S.Tx_Len),
               Rem_Bytes, Sent, WBlock, IO_OK);
            if not IO_OK then
               Result := Flush_Retry_Or_Fail;
               return;
            elsif WBlock or else Sent = 0 then
               Result := Flush_Done;
               return;
            else
               S.Tx_Sent := S.Tx_Sent + Sent;
            end if;
         end if;
      end loop;

      S.Tx_Len  := 0;
      S.Tx_Sent := 0;
      Result    := Flush_Done;
   end Flush_Slot_Tx_Loop;

   procedure Try_Flush_Tx
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index;
      Failed   : out Boolean)
   is
      Res     : Flush_Step_Result;
      Retried : Boolean;
   begin
      Failed := False;
      Flush_Slot_Tx_Loop (Drv.Slots (Slot_Idx), Res);
      case Res is
         when Flush_Continue | Flush_Done =>
            null;
         when Flush_Retry_Or_Fail =>
            Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
            if not Retried then
               Failed := True;
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
            end if;
         when Flush_Hard_Fail =>
            Failed := True;
            Complete_Slot_Error (Drv, Slot_Idx, False, Status_Protocol_Error);
      end case;
   end Try_Flush_Tx;

   procedure Append_Slot_Tx_Ctrl
     (S        : in out Outbound_Slot;
      Ctrl_Buf : HTTP2.Types.Octet_Array;
      Ctrl_Len : Natural;
      Appended : out Boolean)
     with Global => null,
          Pre    => Outbound_Slot_Valid (S)
                    and then Ctrl_Len <= Ctrl_Buf'Length,
          Post   => Outbound_Slot_Valid (S)
                    and then S.State = S.State'Old;

   procedure Append_Slot_Tx_Ctrl
     (S        : in out Outbound_Slot;
      Ctrl_Buf : HTTP2.Types.Octet_Array;
      Ctrl_Len : Natural;
      Appended : out Boolean)
   is
      Rem_Tx : constant Natural := S.Tx_Len - S.Tx_Sent;
   begin
      Appended := False;
      if Ctrl_Len > 0 and then Ctrl_Len <= S.Tx_Buf'Length - Rem_Tx then
         if S.Tx_Sent > 0 then
            for I in 1 .. Rem_Tx loop
               S.Tx_Buf (I) := S.Tx_Buf (S.Tx_Sent + I);
            end loop;
            S.Tx_Len  := Rem_Tx;
            S.Tx_Sent := 0;
         end if;
         for I in 1 .. Ctrl_Len loop
            S.Tx_Buf (S.Tx_Len + I) := Ctrl_Buf (Ctrl_Buf'First + (I - 1));
         end loop;
         S.Tx_Len := S.Tx_Len + Ctrl_Len;
         Appended := True;
      end if;
   end Append_Slot_Tx_Ctrl;

   procedure Feed_Slot_Response_Chunk
     (S         : in out Outbound_Slot;
      Body_Pool : in out Body_Pool_Array;
      Input     : HTTP2.Types.Octet_Array;
      Ctrl_Buf  : out HTTP2.Types.Octet_Array;
      Ctrl_Len  : out Natural;
      Status    : out Client_Status;
      No_Buf    : out Boolean)
     with Global => null,
          Pre    => Outbound_Slot_Valid (S)
                    and then Input'Length <= 16_384
                    and then Ctrl_Buf'Length >=
                               HTTP_Client.Session.Min_Out_Buffer_Size,
          Post   => Outbound_Slot_Valid (S)
                    and then S.State = S.State'Old
                    and then Ctrl_Len <= Ctrl_Buf'Length;

   procedure Feed_Slot_Response_Chunk
     (S         : in out Outbound_Slot;
      Body_Pool : in out Body_Pool_Array;
      Input     : HTTP2.Types.Octet_Array;
      Ctrl_Buf  : out HTTP2.Types.Octet_Array;
      Ctrl_Len  : out Natural;
      Status    : out Client_Status;
      No_Buf    : out Boolean)
   is
      B_Len : Natural;
   begin
      Ctrl_Buf := [others => 0];
      Ctrl_Len := 0;
      Status   := Status_Need_More_Data;
      No_Buf   := False;
      if S.Resp_Body_Idx = 0 then
         H2_Pool_Machine.Alloc_Body_Buf (Body_Pool, S.Resp_Body_Idx);
         if S.Resp_Body_Idx = 0 then
            No_Buf := True;
            return;
         end if;
      end if;
      B_Len := S.Resp_Body_Len;
      HTTP_Client.Session.Feed_Response
        (Exch     => S.Exch,
         Input    => Input,
         Body_Buf => Body_Pool (S.Resp_Body_Idx).Data,
         Body_Len => B_Len,
         Out_Buf  => Ctrl_Buf,
         Out_Len  => Ctrl_Len,
         Status   => Status);
      if B_Len <= Outbound_Body_Len_Type'Last then
         S.Resp_Body_Len := B_Len;
      end if;
   end Feed_Slot_Response_Chunk;

   type Read_Chunk_Status is
     (Read_Data, Read_EOF, Read_Would_Block, Read_Retry_Or_Fail,
      Read_Hard_Fail);

   procedure Read_Slot_Transport_Chunk
     (S      : in out Outbound_Slot;
      Rx_Buf : out HTTP2.Types.Octet_Array;
      N_Read : out Natural;
      Status : out Read_Chunk_Status)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => Outbound_Slot_Valid (S)
                    and then S.State = Slot_Exchanging
                    and then Rx_Buf'First = 1
                    and then Rx_Buf'Length = 16_384,
          Post   => S.Tx_Sent <= S.Tx_Len
                    and then TLS_Client.Session.Valid_Session (S.TLS_Sess)
                    and then HTTP_Client.Session.Exchange_Valid (S.Exch)
                    and then S.State = Slot_Exchanging
                    and then N_Read <= Rx_Buf'Length
                    and then (if Status in Read_Data
                                         | Read_EOF
                                         | Read_Would_Block
                              then Outbound_Slot_Valid (S));

   procedure Read_Slot_Transport_Chunk
     (S      : in out Outbound_Slot;
      Rx_Buf : out HTTP2.Types.Octet_Array;
      N_Read : out Natural;
      Status : out Read_Chunk_Status)
   is
      TLS_Rx   : TLS_Client.Types.Octet_Array (1 .. 16_384);
      TLS_Stat : TLS_Client.Types.Status_Code;
      EOF_Flag : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
   begin
      Rx_Buf := [others => 0];
      N_Read := 0;
      if S.Use_TLS then
         TLS_Client.Session.Read (S.TLS_Sess, TLS_Rx, N_Read, TLS_Stat);
         if TLS_Stat = TLS_Client.Types.Status_OK then
            for I in 1 .. N_Read loop
               Rx_Buf (I) := TLS_Rx (I);
            end loop;
            S.TLS_Want_Read  := False;
            S.TLS_Want_Write := False;
            Status           := Read_Data;
         elsif TLS_Stat = TLS_Client.Types.Status_EOF then
            N_Read := 0;
            Status := Read_EOF;
         elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
            S.TLS_Want_Read  := True;
            S.TLS_Want_Write := False;
            Status           := Read_Would_Block;
         elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
            S.TLS_Want_Read  := False;
            S.TLS_Want_Write := True;
            Status           := Read_Would_Block;
         else
            N_Read := 0;
            Status := Read_Retry_Or_Fail;
         end if;
      else
         if S.FD < 0 then
            Status := Read_Hard_Fail;
            return;
         end if;
         POSIX.Read_Non_Blocking
           (S.FD, Rx_Buf, N_Read, EOF_Flag, WBlock, IO_OK);
         if not IO_OK then
            N_Read := 0;
            Status := Read_Hard_Fail;
         elsif WBlock then
            N_Read := 0;
            Status := Read_Would_Block;
         elsif EOF_Flag then
            N_Read := 0;
            Status := Read_EOF;
         else
            Status := Read_Data;
         end if;
      end if;
   end Read_Slot_Transport_Chunk;

   procedure Drive_Exchange_Read
     (Drv      : in out Driver_State;
      Slot_Idx : Slot_Index)
   is
      Rx_Buf   : HTTP2.Types.Octet_Array (1 .. 16_384);
      Ctrl_Buf : HTTP2.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size);
      Ctrl_Len : Natural;
      N_Read   : Natural;
      R_Stat   : Read_Chunk_Status;
      St       : Client_Status;
      Failed   : Boolean;
      Retried  : Boolean;
   begin
      loop
         pragma Loop_Invariant (State_Valid (Drv));
         exit when Drv.Slots (Slot_Idx).State /= Slot_Exchanging;

         Read_Slot_Transport_Chunk
           (Drv.Slots (Slot_Idx), Rx_Buf, N_Read, R_Stat);
         case R_Stat is
            when Read_Would_Block =>
               return;
            when Read_Retry_Or_Fail =>
               Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
               if not Retried then
                  Complete_Slot_Error
                    (Drv, Slot_Idx, False, Status_Protocol_Error);
               end if;
               return;
            when Read_Hard_Fail =>
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Protocol_Error);
               return;
            when Read_EOF =>
               Retry_Stale_Idle_Slot (Drv, Slot_Idx, Retried);
               if Retried then
                  return;
               end if;
               HTTP_Client.Session.Feed_EOF (Drv.Slots (Slot_Idx).Exch, St);
               if St = Status_OK then
                  Complete_Slot_Success (Drv, Slot_Idx);
               else
                  Complete_Slot_Error (Drv, Slot_Idx, False, St);
               end if;
               return;
            when Read_Data =>
               if N_Read = 0 then
                  exit;
               end if;
         end case;

         declare
            No_Buf : Boolean;
         begin
            Feed_Slot_Response_Chunk
              (S         => Drv.Slots (Slot_Idx),
               Body_Pool => Drv.Body_Pool,
               Input     => Rx_Buf (1 .. N_Read),
               Ctrl_Buf  => Ctrl_Buf,
               Ctrl_Len  => Ctrl_Len,
               Status    => St,
               No_Buf    => No_Buf);
            if No_Buf then
               Complete_Slot_Error
                 (Drv, Slot_Idx, False, Status_Buffer_Too_Small);
               return;
            end if;
         end;

         if Ctrl_Len > 0 then
            declare
               Appended : Boolean;
            begin
               Append_Slot_Tx_Ctrl
                 (Drv.Slots (Slot_Idx), Ctrl_Buf, Ctrl_Len, Appended);
               if Appended then
                  Try_Flush_Tx (Drv, Slot_Idx, Failed);
                  if Failed then
                     return;
                  end if;
               end if;
            end;
         end if;

         if St = Status_OK then
            Complete_Slot_Success (Drv, Slot_Idx);
            return;
         elsif St /= Status_Need_More_Data then
            Complete_Slot_Error (Drv, Slot_Idx, False, St);
            return;
         end if;
      end loop;
   end Drive_Exchange_Read;

   --  ========================================================================
   --  Persistent Multiplexed HTTP/2 (h2c & TLS) Connection Pool (Thin Shell)
   --  ========================================================================

   procedure Reset_H2_Conn_Entry
     (H         : in out H2_Conn_Slot;
      Body_Pool : in out Body_Pool_Array)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => H2_Pool_Machine.Core_Well_Formed (H.Core)
                    and then TLS_Client.Session.Valid_Session (H.TLS_Sess),
          Post   => H2_Slot_Valid (H)
                    and then H.Core.State = H2C_Unused;

   procedure Reset_H2_Conn_Entry
     (H         : in out H2_Conn_Slot;
      Body_Pool : in out Body_Pool_Array)
   is
      Close_St : TLS_Client.Types.Status_Code;
   begin
      if TLS_Client.Session.State (H.TLS_Sess) /=
          TLS_Client.Types.State_Closed
      then
         TLS_Client.Session.Close (H.TLS_Sess, Close_St);
         pragma Unreferenced (Close_St);
      end if;
      POSIX.Close_FD (H.FD);
      H.TLS_Want_Read  := False;
      H.TLS_Want_Write := False;
      H.Addrs          := POSIX.Empty_DNS_List;
      H.Addr_Idx       := 1;
      H2_Pool_Machine.Reset_Conn_Core (H.Core, Body_Pool);
   end Reset_H2_Conn_Entry;

   procedure H2_Close_Conn_Transport
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
   is
   begin
      Reset_H2_Conn_Entry (Drv.H2_Pool (H_Idx), Drv.Body_Pool);
   end H2_Close_Conn_Transport;

   procedure Fail_And_Reset_H2_Conn_Entry
     (H         : in out H2_Conn_Slot;
      Body_Pool : in out Body_Pool_Array;
      Reply_Q   : in out HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_State;
      Err       : Client_Status)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => H2_Pool_Machine.Core_Well_Formed (H.Core)
                    and then TLS_Client.Session.Valid_Session (H.TLS_Sess)
                    and then H2_Pool_Machine.Reply_Queue_Valid (Reply_Q),
          Post   => H2_Slot_Valid (H)
                    and then H.Core.State = H2C_Unused
                    and then H2_Pool_Machine.Reply_Queue_Valid (Reply_Q);

   procedure Fail_And_Reset_H2_Conn_Entry
     (H         : in out H2_Conn_Slot;
      Body_Pool : in out Body_Pool_Array;
      Reply_Q   : in out HTTP2_Webserver.H2_Pool_Machine.Reply_Queue_State;
      Err       : Client_Status)
   is
   begin
      H2_Pool_Machine.Fail_All_Streams_And_Reset
        (H.Core, Body_Pool, Reply_Q, Err);
      Reset_H2_Conn_Entry (H, Body_Pool);
   end Fail_And_Reset_H2_Conn_Entry;

   procedure H2_Fail_Conn
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index;
      Err   : Client_Status)
   is
      Host : constant Bounded_Host := Drv.H2_Pool (H_Idx).Core.Host;
   begin
      Fail_And_Reset_H2_Conn_Entry
        (Drv.H2_Pool (H_Idx), Drv.Body_Pool, Drv.Reply_Q, Err);
      Invalidate_DNS (Drv.DNS_Cache, Host);
   end H2_Fail_Conn;

   procedure Flush_H2_Conn_Tx_Loop
     (H      : in out H2_Conn_Slot;
      Failed : out Boolean)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => H2_Slot_Valid (H)
                    and then H.Core.State in H2C_Open | H2C_Draining,
          Post   => H2_Pool_Machine.Core_Well_Formed (H.Core)
                    and then TLS_Client.Session.Valid_Session (H.TLS_Sess)
                    and then (if not Failed then H2_Slot_Valid (H));

   procedure Flush_H2_Conn_Tx_Loop
     (H      : in out H2_Conn_Slot;
      Failed : out Boolean)
   is
      TLS_Tx    : TLS_Client.Types.Octet_Array (1 .. 65_536) := [others => 0];
      TLS_Stat  : TLS_Client.Types.Status_Code;
      Sent      : Natural;
      WBlock    : Boolean;
      IO_OK     : Boolean;
      Rem_Bytes : Natural;
   begin
      Failed := False;
      while H.Core.Tx_Sent < H.Core.Tx_Len loop
         pragma Loop_Invariant (H2_Slot_Valid (H));
         pragma Loop_Invariant (H.Core.State in H2C_Open | H2C_Draining);
         Rem_Bytes := H.Core.Tx_Len - H.Core.Tx_Sent;
         if H.Core.Use_TLS then
            for I in 1 .. Rem_Bytes loop
               TLS_Tx (I) := H.Core.Tx_Buf (H.Core.Tx_Sent + I);
            end loop;
            TLS_Client.Session.Write
              (H.TLS_Sess, TLS_Tx (1 .. Rem_Bytes), Sent, TLS_Stat);
            case Classify_TLS_Status (TLS_Stat) is
               when TLS_Done =>
                  H2_Pool_Machine.Advance_Tx_Sent (H.Core, Sent);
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
                  return;
            end case;
         else
            if H.FD < 0 then
               Failed := True;
               return;
            end if;
            POSIX.Write_Non_Blocking
              (H.FD, H.Core.Tx_Buf (H.Core.Tx_Sent + 1 .. H.Core.Tx_Len),
               Rem_Bytes, Sent, WBlock, IO_OK);
            if not IO_OK then
               Failed := True;
               return;
            elsif WBlock or else Sent = 0 then
               return;
            else
               H2_Pool_Machine.Advance_Tx_Sent (H.Core, Sent);
            end if;
         end if;
      end loop;
   end Flush_H2_Conn_Tx_Loop;

   procedure H2_Try_Flush_Tx
     (Drv    : in out Driver_State;
      H_Idx  : H2_Pool_Index;
      Failed : out Boolean)
   is
   begin
      Flush_H2_Conn_Tx_Loop (Drv.H2_Pool (H_Idx), Failed);
      if Failed then
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
      end if;
   end H2_Try_Flush_Tx;

   procedure H2_Apply_Actions
     (Drv     : in out Driver_State;
      H_Idx   : H2_Pool_Index;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : out Boolean)
   is
   begin
      Failed := False;
      if Actions.Need_Invalidate_DNS then
         Invalidate_DNS (Drv.DNS_Cache, Drv.H2_Pool (H_Idx).Core.Host);
      end if;
      if Actions.Need_Fail_Conn then
         Failed := True;
         H2_Fail_Conn (Drv, H_Idx, Actions.Fail_Err);
         return;
      end if;
      if Actions.Need_Close_Conn then
         H2_Close_Conn_Transport (Drv, H_Idx);
         return;
      end if;
      if Actions.Need_Flush_Tx
        and then Drv.H2_Pool (H_Idx).Core.State in H2C_Open | H2C_Draining
        and then Drv.H2_Pool (H_Idx).Core.Tx_Sent <
                   Drv.H2_Pool (H_Idx).Core.Tx_Len
      then
         H2_Try_Flush_Tx (Drv, H_Idx, Failed);
      end if;
   end H2_Apply_Actions;

   procedure H2_Enter_Open
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
   is
      Now_S   : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
   begin
      H2_Pool_Machine.Enter_Open
        (H       => Drv.H2_Pool (H_Idx).Core,
         Pool    => Drv.Body_Pool,
         Q       => Drv.Reply_Q,
         Now_S   => Now_S,
         Actions => Actions);
      if Actions.Need_Fail_Conn then
         H2_Fail_Conn (Drv, H_Idx, Actions.Fail_Err);
         return;
      end if;
      H2_Apply_Actions (Drv, H_Idx, Actions, Failed);
      pragma Unreferenced (Failed);
   end H2_Enter_Open;

   procedure H2_Drive_TLS_Handshake
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
   is
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      TLS_Client.Session.Handshake (Drv.H2_Pool (H_Idx).TLS_Sess, TLS_Stat);
      case Classify_TLS_Status (TLS_Stat) is
         when TLS_Done =>
            Drv.H2_Pool (H_Idx).TLS_Want_Read  := False;
            Drv.H2_Pool (H_Idx).TLS_Want_Write := False;
            H2_Enter_Open (Drv, H_Idx);
         when TLS_Want_Read =>
            Drv.H2_Pool (H_Idx).TLS_Want_Read  := True;
            Drv.H2_Pool (H_Idx).TLS_Want_Write := False;
         when TLS_Want_Write =>
            Drv.H2_Pool (H_Idx).TLS_Want_Read  := False;
            Drv.H2_Pool (H_Idx).TLS_Want_Write := True;
         when TLS_Failed =>
            H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
      end case;
   end H2_Drive_TLS_Handshake;

   procedure H2_Start_Connected
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
   is
      TLS_Stat : TLS_Client.Types.Status_Code;
   begin
      if Drv.H2_Pool (H_Idx).Core.Use_TLS then
         if not Is_Valid_Host (Drv.H2_Pool (H_Idx).Core.Host) then
            H2_Fail_Conn (Drv, H_Idx, Status_Invalid_Request);
            return;
         end if;
         declare
            Host_Str : constant String :=
              Unbracket_Host (Drv.H2_Pool (H_Idx).Core.Host);
            CA_Str   : constant String :=
              Drv.H2_Pool (H_Idx).Core.CA_File
                (1 .. Drv.H2_Pool (H_Idx).Core.CA_Len);
         begin
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str)
              or else not TLS_Client.Types.Is_Valid_CA_Path (CA_Str)
            then
               H2_Fail_Conn (Drv, H_Idx, Status_Invalid_Request);
               return;
            end if;
            TLS_Client.Session.Open
              (S           => Drv.H2_Pool (H_Idx).TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD
                                (Drv.H2_Pool (H_Idx).FD),
               Server_Name => Host_Str,
               CA_File     => CA_Str,
               Status      => TLS_Stat,
               ALPN        => TLS_Client.Types.ALPN_H2);
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
            H2_Pool_Machine.Set_Pre_Open_State
              (Drv.H2_Pool (H_Idx).Core, H2C_TLS_Handshaking);
            H2_Drive_TLS_Handshake (Drv, H_Idx);
         end;
      else
         H2_Enter_Open (Drv, H_Idx);
      end if;
   end H2_Start_Connected;

   procedure H2_Try_Connect_Next
     (Drv     : in out Driver_State;
      H_Idx   : H2_Pool_Index;
      Started : out Boolean)
   is
      FD      : POSIX.FD_Type;
      In_Prog : Boolean;
      Conn_OK : Boolean;
   begin
      Started := False;
      while Drv.H2_Pool (H_Idx).Addr_Idx <= Drv.H2_Pool (H_Idx).Addrs.Count
      loop
         pragma Loop_Invariant (State_Valid (Drv));
         pragma Loop_Invariant
           (TLS_Client.Session.State (Drv.H2_Pool (H_Idx).TLS_Sess) =
              TLS_Client.Types.State_Closed);
         POSIX.Connect_Endpoint_Non_Blocking
           (Drv.H2_Pool (H_Idx).Addrs.Items (Drv.H2_Pool (H_Idx).Addr_Idx),
            Drv.H2_Pool (H_Idx).Core.Port, FD, In_Prog, Conn_OK);
         if Conn_OK then
            Drv.H2_Pool (H_Idx).FD := FD;
            if In_Prog then
               H2_Pool_Machine.Set_Pre_Open_State
                 (Drv.H2_Pool (H_Idx).Core, H2C_Connecting);
            else
               H2_Start_Connected (Drv, H_Idx);
            end if;
            Started := True;
            return;
         end if;
         Drv.H2_Pool (H_Idx).Addr_Idx := Drv.H2_Pool (H_Idx).Addr_Idx + 1;
      end loop;
   end H2_Try_Connect_Next;

   procedure H2_Drive_Read
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index)
   is
      Rx_Tmp   : HTTP2.Types.Octet_Array (1 .. 16_384) := [others => 0];
      TLS_Rx   : TLS_Client.Types.Octet_Array (1 .. 16_384);
      TLS_Stat : TLS_Client.Types.Status_Code;
      N_Read   : Natural;
      EOF_Flag : Boolean;
      WBlock   : Boolean;
      IO_OK    : Boolean;
      Overflow : Boolean;
      Now_S    : Integer_64;
      Actions  : H2_Pool_Machine.H2_Step_Actions;
      Failed   : Boolean;
   begin
      loop
         pragma Loop_Invariant (State_Valid (Drv));
         exit when Drv.H2_Pool (H_Idx).Core.State not in
                     H2C_Open | H2C_Draining;
         if Drv.H2_Pool (H_Idx).Core.Use_TLS then
            TLS_Client.Session.Read
              (Drv.H2_Pool (H_Idx).TLS_Sess, TLS_Rx, N_Read, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               for I in 1 .. N_Read loop
                  Rx_Tmp (I) := TLS_Rx (I);
               end loop;
               EOF_Flag                           := False;
               WBlock                             := False;
               Drv.H2_Pool (H_Idx).TLS_Want_Read  := False;
               Drv.H2_Pool (H_Idx).TLS_Want_Write := False;
            elsif TLS_Stat = TLS_Client.Types.Status_EOF then
               N_Read   := 0;
               EOF_Flag := True;
               WBlock   := False;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Read then
               Drv.H2_Pool (H_Idx).TLS_Want_Read  := True;
               Drv.H2_Pool (H_Idx).TLS_Want_Write := False;
               return;
            elsif TLS_Stat = TLS_Client.Types.Status_Want_Write then
               Drv.H2_Pool (H_Idx).TLS_Want_Read  := False;
               Drv.H2_Pool (H_Idx).TLS_Want_Write := True;
               return;
            else
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
         else
            if Drv.H2_Pool (H_Idx).FD < 0 then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
            POSIX.Read_Non_Blocking
              (Drv.H2_Pool (H_Idx).FD, Rx_Tmp, N_Read, EOF_Flag, WBlock,
               IO_OK);
            if not IO_OK then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
         end if;

         exit when WBlock;

         if EOF_Flag then
            Invalidate_DNS (Drv.DNS_Cache, Drv.H2_Pool (H_Idx).Core.Host);
            if H2_Pool_Machine.Active_Stream_Count
                 (Drv.H2_Pool (H_Idx).Core) = 0
            then
               H2_Close_Conn_Transport (Drv, H_Idx);
            else
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
            end if;
            return;
         elsif N_Read > 0 then
            H2_Pool_Machine.Append_Rx_Bytes
              (Drv.H2_Pool (H_Idx).Core, Rx_Tmp, N_Read, Overflow);
            if Overflow then
               H2_Fail_Conn (Drv, H_Idx, Status_Buffer_Too_Small);
               return;
            end if;
            Now_S := POSIX.Current_Monotonic_Seconds;
            H2_Pool_Machine.Process_Frames
              (H       => Drv.H2_Pool (H_Idx).Core,
               Pool    => Drv.Body_Pool,
               Q       => Drv.Reply_Q,
               Now_S   => Now_S,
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
     (Drv   : in out Driver_State;
      H_Idx : H2_Pool_Index;
      Rev   : Interfaces.C.short)
   is
      Conn_OK : Boolean;
      Started : Boolean;
      Failed  : Boolean;
   begin
      if Drv.H2_Pool (H_Idx).Core.State = H2C_Unused then
         return;
      end if;

      if POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
         H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
         return;
      end if;

      case Drv.H2_Pool (H_Idx).Core.State is
         when H2C_Connecting =>
            if Drv.H2_Pool (H_Idx).FD < 0 then
               H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               return;
            end if;
            POSIX.Check_Connect_Complete (Drv.H2_Pool (H_Idx).FD, Conn_OK);
            if Conn_OK then
               H2_Start_Connected (Drv, H_Idx);
            else
               POSIX.Close_FD (Drv.H2_Pool (H_Idx).FD);
               if Drv.H2_Pool (H_Idx).Addr_Idx <= POSIX.Max_DNS_Endpoints then
                  Drv.H2_Pool (H_Idx).Addr_Idx :=
                    Drv.H2_Pool (H_Idx).Addr_Idx + 1;
               end if;
               H2_Try_Connect_Next (Drv, H_Idx, Started);
               if not Started then
                  Invalidate_DNS
                    (Drv.DNS_Cache, Drv.H2_Pool (H_Idx).Core.Host);
                  H2_Fail_Conn (Drv, H_Idx, Status_Protocol_Error);
               end if;
            end if;

         when H2C_TLS_Handshaking =>
            H2_Drive_TLS_Handshake (Drv, H_Idx);

         when H2C_Open | H2C_Draining =>
            if Drv.H2_Pool (H_Idx).Core.Tx_Sent <
                 Drv.H2_Pool (H_Idx).Core.Tx_Len
              and then (POSIX.Event_Set (Rev, POSIX.POLLOUT)
                        or else Drv.H2_Pool (H_Idx).TLS_Want_Read)
            then
               H2_Try_Flush_Tx (Drv, H_Idx, Failed);
            else
               Failed := False;
            end if;

            if not Failed
              and then Drv.H2_Pool (H_Idx).Core.State in
                         H2C_Open | H2C_Draining
              and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                        or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
                        or else POSIX.Event_Set (Rev, POSIX.POLLERR)
                        or else Drv.H2_Pool (H_Idx).TLS_Want_Write)
            then
               H2_Drive_Read (Drv, H_Idx);
            end if;

         when H2C_Unused =>
            null;
      end case;
   end H2_Step_Conn;

   procedure Init_H2_Conn_Entry
     (H       : in out H2_Conn_Slot;
      Host    : Bounded_Host;
      Port    : Port_Number;
      Use_TLS : Boolean;
      CA_File : String;
      Now_S   : Integer_64;
      Addrs   : POSIX.DNS_Address_List)
     with Global => null,
          Pre    => H2_Slot_Valid (H)
                    and then CA_File'Length <= Max_CA_Len,
          Post   => H2_Slot_Valid (H)
                    and then TLS_Client.Session.State (H.TLS_Sess) =
                               TLS_Client.Types.State_Closed;

   procedure Init_H2_Conn_Entry
     (H       : in out H2_Conn_Slot;
      Host    : Bounded_Host;
      Port    : Port_Number;
      Use_TLS : Boolean;
      CA_File : String;
      Now_S   : Integer_64;
      Addrs   : POSIX.DNS_Address_List)
   is
   begin
      H2_Pool_Machine.Init_New_Conn_Core
        (H       => H.Core,
         Host    => Host,
         Port    => Port,
         Use_TLS => Use_TLS,
         CA_File => CA_File,
         Now_S   => Now_S);
      H.Addrs          := Addrs;
      H.Addr_Idx       := 1;
      H.FD             := POSIX.Invalid_FD;
      H.TLS_Want_Read  := False;
      H.TLS_Want_Write := False;
      TLS_Client.Session.Init_Session (H.TLS_Sess);
   end Init_H2_Conn_Entry;

   procedure H2_Select_Pool_Slot
     (H2_Pool   : in out H2_Conn_Array;
      Body_Pool : in out Body_Pool_Array;
      Host      : Bounded_Host;
      Port      : Port_Number;
      Use_TLS   : Boolean;
      CA_File   : String;
      Found     : out Boolean;
      H_Idx     : out H2_Pool_Index;
      S_Idx     : out H2_Pool_Machine.H2_Stream_Index;
      Reused    : out Boolean)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => (for all I in H2_Pool'Range =>
                       H2_Slot_Valid (H2_Pool (I)))
                    and then CA_File'Length <= Max_CA_Len,
          Post   => (for all I in H2_Pool'Range =>
                       H2_Slot_Valid (H2_Pool (I)));

   procedure H2_Select_Pool_Slot
     (H2_Pool   : in out H2_Conn_Array;
      Body_Pool : in out Body_Pool_Array;
      Host      : Bounded_Host;
      Port      : Port_Number;
      Use_TLS   : Boolean;
      CA_File   : String;
      Found     : out Boolean;
      H_Idx     : out H2_Pool_Index;
      S_Idx     : out H2_Pool_Machine.H2_Stream_Index;
      Reused    : out Boolean)
   is
      Pick_H  : Natural := 0;
      Pick_S  : Natural := 1;
      Free_H  : Natural := 0;
      Evict_H : Natural := 0;
      Oldest  : Integer_64 := Integer_64'Last;
   begin
      Found  := False;
      H_Idx  := 1;
      S_Idx  := 1;
      Reused := False;

      for I in H2_Pool'Range loop
         pragma Loop_Invariant (Pick_H = 0);
         pragma Loop_Invariant (Free_H = 0 or else Free_H in H2_Pool_Index);
         pragma Loop_Invariant (Evict_H = 0 or else Evict_H in H2_Pool_Index);
         if H2_Pool (I).Core.State = H2C_Unused then
            if Free_H = 0 then
               Free_H := I;
            end if;
         elsif H2_Pool (I).Core.State in H2C_Connecting
                                       | H2C_TLS_Handshaking
                                       | H2C_Open
           and then Same_Host_Port_TLS
                      (H2_Pool (I).Core.Host, H2_Pool (I).Core.Port,
                       H2_Pool (I).Core.Use_TLS,
                       H2_Pool (I).Core.CA_File,
                       H2_Pool (I).Core.CA_Len,
                       Host, Port, Use_TLS, CA_File, CA_File'Length)
           and then H2_Pool (I).Core.Next_Stream_ID <
                      HTTP2.Types.Stream_ID'Last - 4
         then
            for J in H2_Pool (I).Core.Streams'Range loop
               pragma Loop_Invariant (Pick_H = 0);
               if not H2_Pool (I).Core.Streams (J).Active then
                  Pick_H := I;
                  Pick_S := J;
                  Reused := True;
                  exit;
               end if;
            end loop;
            exit when Pick_H /= 0;
         elsif H2_Pool (I).Core.State = H2C_Open
           and then H2_Pool_Machine.Active_Stream_Count
                      (H2_Pool (I).Core) = 0
           and then H2_Pool (I).Core.Last_Used < Oldest
         then
            Oldest  := H2_Pool (I).Core.Last_Used;
            Evict_H := I;
         end if;
      end loop;

      if Pick_H = 0 then
         if Free_H /= 0 then
            Pick_H := Free_H;
         elsif Evict_H /= 0 then
            Reset_H2_Conn_Entry (H2_Pool (Evict_H), Body_Pool);
            Pick_H := Evict_H;
         else
            return;
         end if;
         Pick_S := 1;
      end if;

      H_Idx := Pick_H;
      S_Idx := H2_Pool_Machine.H2_Stream_Index (Pick_S);
      Found := True;
   end H2_Select_Pool_Slot;

   procedure H2_Submit_To_Pool
     (Drv          : in out Driver_State;
      HTTP_Conn    : Positive;
      Stream_ID    : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag  : Request_Tag_Type;
      Head_Only    : Boolean;
      Addrs        : POSIX.DNS_Address_List;
      Req          : Request_Spec;
      Req_Body     : HTTP2.Types.Octet_Array;
      Req_Body_Len : Outbound_Body_Len_Type;
      Req_Body_Idx : Body_Pool_Index;
      Timeout_Ms   : Positive;
      CA_File      : String;
      Accepted     : out Boolean)
   is
      Use_TLS : constant Boolean := (Req.Scheme = Scheme_HTTPS);
      Found   : Boolean;
      H_Idx   : H2_Pool_Index;
      S_Idx   : H2_Pool_Machine.H2_Stream_Index;
      Reused  : Boolean;
      Started : Boolean;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
      Own_Idx : Body_Pool_Index := 0;
      Now_Ms  : Unsigned_64;
      Now_S   : Integer_64;
   begin
      Accepted := False;

      H2_Select_Pool_Slot
        (H2_Pool   => Drv.H2_Pool,
         Body_Pool => Drv.Body_Pool,
         Host      => Req.Host,
         Port      => Req.Port,
         Use_TLS   => Use_TLS,
         CA_File   => CA_File,
         Found     => Found,
         H_Idx     => H_Idx,
         S_Idx     => S_Idx,
         Reused    => Reused);
      if not Found then
         return;
      end if;

      if Req_Body_Len > 0 then
         if Req_Body_Idx > 0 then
            Own_Idx := Req_Body_Idx;
         else
            H2_Pool_Machine.Alloc_Body_Buf (Drv.Body_Pool, Own_Idx);
            if Own_Idx = 0 then
               return;
            end if;
            for I in 1 .. Req_Body_Len loop
               Drv.Body_Pool (Own_Idx).Data (I) :=
                 Req_Body (Req_Body'First + (I - 1));
            end loop;
         end if;
      end if;

      Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
      H2_Pool_Machine.Init_Stream_Slot
        (H             => Drv.H2_Pool (H_Idx).Core,
         S_Idx         => S_Idx,
         HTTP_Conn     => HTTP_Conn,
         Req_Stream_ID => Stream_ID,
         Request_Tag   => Request_Tag,
         Head_Only     => Head_Only,
         Reused_Conn   => Reused,
         Req           => Req,
         Req_Body_Idx  => Own_Idx,
         Req_Body_Len  => Req_Body_Len,
         Deadline_Ms   => Server_Logic.Compute_Deadline_Ms
                            (Now_Ms, Timeout_Ms));
      pragma Assert
        (for all I in Drv.H2_Pool'Range => H2_Slot_Valid (Drv.H2_Pool (I)));

      if Reused then
         if Drv.H2_Reuse_Cnt < Natural'Last then
            Drv.H2_Reuse_Cnt := Drv.H2_Reuse_Cnt + 1;
         end if;
         if Drv.H2_Pool (H_Idx).Core.State = H2C_Open then
            Now_S := POSIX.Current_Monotonic_Seconds;
            H2_Pool_Machine.Queue_Stream_Request
              (H       => Drv.H2_Pool (H_Idx).Core,
               S_Idx   => S_Idx,
               Pool    => Drv.Body_Pool,
               Q       => Drv.Reply_Q,
               Now_S   => Now_S,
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

      Now_S := POSIX.Current_Monotonic_Seconds;
      Init_H2_Conn_Entry
        (H       => Drv.H2_Pool (H_Idx),
         Host    => Req.Host,
         Port    => Req.Port,
         Use_TLS => Use_TLS,
         CA_File => CA_File,
         Now_S   => Now_S,
         Addrs   => Addrs);

      H2_Try_Connect_Next (Drv, H_Idx, Started);
      if not Started then
         Invalidate_DNS (Drv.DNS_Cache, Drv.H2_Pool (H_Idx).Core.Host);
         Reset_H2_Conn_Entry (Drv.H2_Pool (H_Idx), Drv.Body_Pool);
         return;
      end if;

      Accepted := True;
   end H2_Submit_To_Pool;

   --  ========================================================================
   --  Public Driver Lifecycle
   --  ========================================================================

   procedure Initialize_State
     (Drv             : in out Driver_State;
      DNS_TTL_Seconds : Positive)
     with Global => (In_Out => POSIX.OS_Runtime),
          Post   => State_Valid (Drv);

   procedure Initialize_State
     (Drv             : in out Driver_State;
      DNS_TTL_Seconds : Positive)
   is
      DNS_Cfg  : constant DNS_Resolver.Client.Resolver_Config :=
        (UDP_Timeout_Ms    => 750,
         TCP_Timeout_Ms    => 3_000,
         Max_UDP_Retries   => 1,
         Recursion_Desired => True);
      Seed_Buf : PG_Wire.Types.Octet_Array (1 .. 2);
      Rand_OK  : Boolean;
   begin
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
         pragma Loop_Invariant
           (for all K in Drv.Slots'First .. I - 1 =>
              Outbound_Slot_Valid (Drv.Slots (K)));
         TLS_Client.Session.Init_Session (Drv.Slots (I).TLS_Sess);
         declare
            Init_St : Client_Status;
         begin
            HTTP_Client.Session.Initialize
              (Drv.Slots (I).Exch, Proto_HTTP_1_1, Init_St);
            pragma Unreferenced (Init_St);
         end;
         Drv.Slots (I).State         := Slot_Unused;
         Drv.Slots (I).Use_TLS       := False;
         Drv.Slots (I).Tx_Len        := 0;
         Drv.Slots (I).Tx_Sent       := 0;
         Drv.Slots (I).FD            := POSIX.Invalid_FD;
         Drv.Slots (I).Req_Body_Idx  := 0;
         Drv.Slots (I).Resp_Body_Idx := 0;
         for QT in DNS_Resolver.Types.Query_Type loop
            Drv.Slots (I).DNS_TCP_FDs (QT) := POSIX.Invalid_FD;
         end loop;
      end loop;
      for I in Drv.Idle_Pool'Range loop
         pragma Loop_Invariant
           (for all K in Drv.Idle_Pool'First .. I - 1 =>
              Idle_Entry_Valid (Drv.Idle_Pool (K)));
         TLS_Client.Session.Init_Session (Drv.Idle_Pool (I).TLS_Sess);
         Drv.Idle_Pool (I).Occupied := False;
         Drv.Idle_Pool (I).Use_TLS  := False;
         Drv.Idle_Pool (I).FD       := POSIX.Invalid_FD;
      end loop;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant
           (for all K in Drv.H2_Pool'First .. I - 1 =>
              H2_Slot_Valid (Drv.H2_Pool (K)));
         TLS_Client.Session.Init_Session (Drv.H2_Pool (I).TLS_Sess);
         Drv.H2_Pool (I).FD := POSIX.Invalid_FD;
         H2_Pool_Machine.Reset_Conn_Core (Drv.H2_Pool (I).Core, Drv.Body_Pool);
      end loop;
      Drv.H2_Reuse_Cnt  := 0;
      Drv.Reply_Q.Head  := 1;
      Drv.Reply_Q.Count := 0;
   end Initialize_State;

   procedure Initialize
     (Drv             : out Driver_Access;
      DNS_TTL_Seconds : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S)
   is
   begin
      Drv := new Driver_State;
      Initialize_State (Drv.all, DNS_TTL_Seconds);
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
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      Drv.DNS_NS_List := Nameservers;
      Drv.DNS_Search  := Search_Domains;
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

   function In_Flight_Count
     (Drv : access constant Driver_State) return Natural
   is
      Count : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (Count <= I - 1);
         if Drv.Slots (I).State /= Slot_Unused then
            Count := Count + 1;
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant
           (Count <= Max_Slots + (I - 1) * H2_Pool_Machine.Max_H2_Streams);
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            Count := Count +
              H2_Pool_Machine.Active_Stream_Count (Drv.H2_Pool (I).Core);
         end if;
      end loop;
      return Count;
   end In_Flight_Count;

   function DNS_Cache_Count
     (Drv : access constant Driver_State) return Natural
   is
   begin
      if Drv = null then
         return 0;
      end if;
      return DNS_Cache_Table.Active_Count (Drv.DNS_Cache);
   end DNS_Cache_Count;

   function H2_Pool_Active_Count
     (Drv : access constant Driver_State) return Natural
   is
      Cnt : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (Cnt <= I - 1);
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end H2_Pool_Active_Count;

   function H2_Pool_Reuse_Count
     (Drv : access constant Driver_State) return Natural
   is
   begin
      if Drv = null then
         return 0;
      end if;
      return Drv.H2_Reuse_Cnt;
   end H2_Pool_Reuse_Count;

   function Idle_Pool_Count
     (Drv : access constant Driver_State) return Natural
   is
      Cnt : Natural := 0;
   begin
      if Drv = null then
         return 0;
      end if;
      for I in Drv.Idle_Pool'Range loop
         pragma Loop_Invariant (Cnt <= I - 1);
         if Drv.Idle_Pool (I).Occupied then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Idle_Pool_Count;

   procedure Init_Slot_For_DNS
     (S           : in out Outbound_Slot;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Out_Req     : Request_Spec;
      Body_Idx    : Body_Pool_Index;
      Body_Len    : Outbound_Body_Len_Type;
      Proto_Pref  : Outbound_Protocol_Pref;
      CA_File     : String;
      Deadline_Ms : Unsigned_64;
      Timeout_Ms  : Positive;
      Use_H2      : Boolean;
      Cands       : DNS_Local.Candidate_Name_List)
     with Global => null,
          Pre    => Outbound_Slot_Valid (S)
                    and then CA_File'Length <= Max_CA_Len,
          Post   => Outbound_Slot_Valid (S);

   procedure Init_Slot_For_DNS
     (S           : in out Outbound_Slot;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Out_Req     : Request_Spec;
      Body_Idx    : Body_Pool_Index;
      Body_Len    : Outbound_Body_Len_Type;
      Proto_Pref  : Outbound_Protocol_Pref;
      CA_File     : String;
      Deadline_Ms : Unsigned_64;
      Timeout_Ms  : Positive;
      Use_H2      : Boolean;
      Cands       : DNS_Local.Candidate_Name_List)
   is
   begin
      TLS_Client.Session.Init_Session (S.TLS_Sess);
      S.State            := Slot_Resolving_DNS;
      S.HTTP_Conn        := HTTP_Conn;
      S.Stream_ID        := Stream_ID;
      S.Request_Tag      := Request_Tag;
      S.Head_Only        := Head_Only;
      S.Addrs            := POSIX.Empty_DNS_List;
      S.Addr_Idx         := 1;
      S.FD               := POSIX.Invalid_FD;
      S.Use_TLS          := (Out_Req.Scheme = Scheme_HTTPS);
      S.TLS_Want_Read    := False;
      S.TLS_Want_Write   := False;
      S.Req              := Out_Req;
      S.Req_Body_Idx     := Body_Idx;
      S.Req_Body_Len     := Body_Len;
      S.Resp_Body_Idx    := 0;
      S.Resp_Body_Len    := 0;
      S.Proto_Pref       := Proto_Pref;
      S.CA_File          := [others => ' '];
      S.CA_Len           := CA_File'Length;
      if CA_File'Length > 0 then
         S.CA_File (1 .. CA_File'Length) := CA_File;
      end if;
      S.Deadline_Ms      := Deadline_Ms;
      S.Timeout_Ms       := Timeout_Ms;
      S.Reused_Idle_Conn := False;
      S.Use_H2_After_DNS := Use_H2;
      DNS_Coordinator.Init_Job (S.DNS_Job, Cands);
   end Init_Slot_For_DNS;

   procedure Init_Slot_For_Connect
     (S           : in out Outbound_Slot;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Addrs       : POSIX.DNS_Address_List;
      Out_Req     : Request_Spec;
      Body_Idx    : Body_Pool_Index;
      Body_Len    : Outbound_Body_Len_Type;
      Proto_Pref  : Outbound_Protocol_Pref;
      CA_File     : String;
      Deadline_Ms : Unsigned_64)
     with Global => null,
          Pre    => Outbound_Slot_Valid (S)
                    and then S.State = Slot_Unused
                    and then CA_File'Length <= Max_CA_Len,
          Post   => Outbound_Slot_Valid (S)
                    and then S.State = Slot_Unused
                    and then TLS_Client.Session.State (S.TLS_Sess) =
                               TLS_Client.Types.State_Closed;

   procedure Init_Slot_For_Connect
     (S           : in out Outbound_Slot;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Addrs       : POSIX.DNS_Address_List;
      Out_Req     : Request_Spec;
      Body_Idx    : Body_Pool_Index;
      Body_Len    : Outbound_Body_Len_Type;
      Proto_Pref  : Outbound_Protocol_Pref;
      CA_File     : String;
      Deadline_Ms : Unsigned_64)
   is
   begin
      TLS_Client.Session.Init_Session (S.TLS_Sess);
      S.HTTP_Conn        := HTTP_Conn;
      S.Stream_ID        := Stream_ID;
      S.Request_Tag      := Request_Tag;
      S.Head_Only        := Head_Only;
      S.Addrs            := Addrs;
      S.Addr_Idx         := 1;
      S.FD               := POSIX.Invalid_FD;
      S.Use_TLS          := (Out_Req.Scheme = Scheme_HTTPS);
      S.TLS_Want_Read    := False;
      S.TLS_Want_Write   := False;
      S.Req              := Out_Req;
      S.Req_Body_Idx     := Body_Idx;
      S.Req_Body_Len     := Body_Len;
      S.Resp_Body_Idx    := 0;
      S.Resp_Body_Len    := 0;
      S.Proto_Pref       := Proto_Pref;
      S.CA_File          := [others => ' '];
      S.CA_Len           := CA_File'Length;
      if CA_File'Length > 0 then
         S.CA_File (1 .. CA_File'Length) := CA_File;
      end if;
      S.Deadline_Ms      := Deadline_Ms;
      S.Reused_Idle_Conn := False;
   end Init_Slot_For_Connect;

   procedure Submit_Request_State
     (Drv               : in out Driver_State;
      HTTP_Conn         : Positive;
      Stream_ID         : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag       : Request_Tag_Type;
      Head_Only         : Boolean;
      Req               : HTTP_Client.Types.Request_Spec;
      Req_Body          : HTTP2.Types.Octet_Array;
      Req_Body_Len      : Natural;
      Proto_Pref        : Outbound_Protocol_Pref;
      Timeout_Ms        : Positive;
      CA_File           : String;
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context;
      Accepted          : out Boolean;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv) and then Req_Body_Len <= Req_Body'Length,
          Post   => State_Valid (Drv);

   procedure Attach_Idle_Conn_To_Slot
     (S        : in out Outbound_Slot;
      Idle_FD  : POSIX.FD_Type;
      Idle_TLS : TLS_Client.Session.Client_Session)
     with Global => null,
          Pre    => Outbound_Slot_Valid (S)
                    and then TLS_Client.Session.Valid_Session (Idle_TLS)
                    and then (if S.Use_TLS then
                                TLS_Client.Session.State (Idle_TLS) =
                                  TLS_Client.Types.State_Established),
          Post   => S.Tx_Sent <= S.Tx_Len
                    and then TLS_Client.Session.Valid_Session (S.TLS_Sess)
                    and then HTTP_Client.Session.Exchange_Valid (S.Exch)
                    and then (if S.Use_TLS then
                                TLS_Client.Session.State (S.TLS_Sess) =
                                  TLS_Client.Types.State_Established
                              else
                                TLS_Client.Session.State (S.TLS_Sess) =
                                  TLS_Client.Types.State_Closed);

   procedure Attach_Idle_Conn_To_Slot
     (S        : in out Outbound_Slot;
      Idle_FD  : POSIX.FD_Type;
      Idle_TLS : TLS_Client.Session.Client_Session)
   is
   begin
      S.FD := Idle_FD;
      if S.Use_TLS then
         S.TLS_Sess := Idle_TLS;
      end if;
      S.Reused_Idle_Conn := True;
   end Attach_Idle_Conn_To_Slot;

   procedure Submit_Request_State
     (Drv               : in out Driver_State;
      HTTP_Conn         : Positive;
      Stream_ID         : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag       : Request_Tag_Type;
      Head_Only         : Boolean;
      Req               : HTTP_Client.Types.Request_Spec;
      Req_Body          : HTTP2.Types.Octet_Array;
      Req_Body_Len      : Natural;
      Proto_Pref        : Outbound_Protocol_Pref;
      Timeout_Ms        : Positive;
      CA_File           : String;
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context;
      Accepted          : out Boolean;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate)
   is
      Out_Req   : Request_Spec := Req;
      Free_Idx  : Natural := 0;
      DNS_Key   : TTL_Cache.Types.Cache_Key;
      Key_OK    : Boolean;
      Now_Sec   : Integer_64;
      Now_Ms    : Unsigned_64;
      Addrs     : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Look_Stat : TTL_Cache.Types.Lookup_Status;
      Res_OK    : Boolean;
      Started   : Boolean;
      Use_H2    : Boolean := (Proto_Pref = Force_HTTP_2);
   begin
      Accepted := False;
      if not Is_Valid_Request (Out_Req)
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
            Span_Bytes : Traceparent.Span_ID_Bytes := [others => 0];
            Rand_OK    : Boolean := False;
            TP_OK      : Boolean;
            TS_OK      : Boolean;
         begin
            if not Has_Header (Out_Req.Headers, "traceparent") then
               declare
                  Rand_Raw : PG_Wire.Types.Octet_Array
                    (1 .. Traceparent.Span_ID_Bytes_Len);
               begin
                  POSIX.Read_Random_Bytes (Rand_Raw, Rand_OK);
                  if Rand_OK then
                     for I in 1 .. Traceparent.Span_ID_Bytes_Len loop
                        Span_Bytes (I) := HTTP2.Types.Octet (Rand_Raw (I));
                     end loop;
                  end if;
               end;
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
                  pragma Loop_Invariant (Free_Idx = 0);
                  if Drv.Slots (I).State = Slot_Unused then
                     Free_Idx := I;
                     exit;
                  end if;
               end loop;
               if Free_Idx = 0 then
                  return;
               end if;

               declare
                  Slot_I    : constant Slot_Index := Free_Idx;
                  Cands     : DNS_Local.Candidate_Name_List;
                  Body_Idx  : Body_Pool_Index := 0;
                  DNS_Start : Boolean;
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
                     H2_Pool_Machine.Alloc_Body_Buf (Drv.Body_Pool, Body_Idx);
                     if Body_Idx = 0 then
                        return;
                     end if;
                     for I in 1 .. Req_Body_Len loop
                        Drv.Body_Pool (Body_Idx).Data (I) :=
                          Req_Body (Req_Body'First + (I - 1));
                     end loop;
                  end if;

                  Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
                  Init_Slot_For_DNS
                    (S           => Drv.Slots (Slot_I),
                     HTTP_Conn   => HTTP_Conn,
                     Stream_ID   => Stream_ID,
                     Request_Tag => Request_Tag,
                     Head_Only   => Head_Only,
                     Out_Req     => Out_Req,
                     Body_Idx    => Body_Idx,
                     Body_Len    => Req_Body_Len,
                     Proto_Pref  => Proto_Pref,
                     CA_File     => CA_File,
                     Deadline_Ms =>
                       Server_Logic.Compute_Deadline_Ms (Now_Ms, Timeout_Ms),
                     Timeout_Ms  => Timeout_Ms,
                     Use_H2      => Use_H2,
                     Cands       => Cands);

                  Start_Slot_DNS_Attempt (Drv, Slot_I, DNS_Start);
                  if not DNS_Start then
                     Close_Slot (Drv, Slot_I);
                     return;
                  end if;
                  Accepted := True;
                  return;
               end;
            end if;
         end if;
      end;

      if Use_H2 then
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
            Req_Body_Idx => 0,
            Timeout_Ms   => Timeout_Ms,
            CA_File      => CA_File,
            Accepted     => Accepted);
         return;
      end if;

      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (Free_Idx = 0);
         if Drv.Slots (I).State = Slot_Unused then
            Free_Idx := I;
            exit;
         end if;
      end loop;
      if Free_Idx = 0 then
         return;
      end if;

      declare
         Slot_I   : constant Slot_Index := Free_Idx;
         Body_Idx : Body_Pool_Index := 0;
      begin
         if Req_Body_Len > 0 then
            H2_Pool_Machine.Alloc_Body_Buf (Drv.Body_Pool, Body_Idx);
            if Body_Idx = 0 then
               return;
            end if;
            for I in 1 .. Req_Body_Len loop
               Drv.Body_Pool (Body_Idx).Data (I) :=
                 Req_Body (Req_Body'First + (I - 1));
            end loop;
         end if;

         Now_Ms := Unsigned_64 (POSIX.Current_Monotonic_Ms);
         Init_Slot_For_Connect
           (S           => Drv.Slots (Slot_I),
            HTTP_Conn   => HTTP_Conn,
            Stream_ID   => Stream_ID,
            Request_Tag => Request_Tag,
            Head_Only   => Head_Only,
            Addrs       => Addrs,
            Out_Req     => Out_Req,
            Body_Idx    => Body_Idx,
            Body_Len    => Req_Body_Len,
            Proto_Pref  => Proto_Pref,
            CA_File     => CA_File,
            Deadline_Ms =>
              Server_Logic.Compute_Deadline_Ms (Now_Ms, Timeout_Ms));

         --  Try persistent HTTP/1.1 keep-alive pool (both cleartext and TLS).
         declare
            Idle_FD    : POSIX.FD_Type;
            Idle_TLS   : TLS_Client.Session.Client_Session;
            Found_Idle : Boolean;
            P_Host     : constant Bounded_Host := Drv.Slots (Slot_I).Req.Host;
            P_Port     : constant Port_Number := Drv.Slots (Slot_I).Req.Port;
            P_TLS      : constant Boolean := Drv.Slots (Slot_I).Use_TLS;
            P_CA       : constant String := Drv.Slots (Slot_I).CA_File;
            P_CAL      : constant CA_Len_Type := Drv.Slots (Slot_I).CA_Len;
         begin
            Pop_Idle_Conn
              (Drv.Idle_Pool, P_Host, P_Port, P_TLS, P_CA, P_CAL,
               Idle_FD, Idle_TLS, Found_Idle);
            if Found_Idle then
               Attach_Idle_Conn_To_Slot
                 (Drv.Slots (Slot_I), Idle_FD, Idle_TLS);
               Begin_Protocol_Exchange (Drv, Slot_I, Proto_HTTP_1_1);
               Accepted := True;
               return;
            end if;
         end;

         Try_Connect_Next_Endpoint (Drv, Slot_I, Started);
         if not Started then
            Invalidate_DNS (Drv.DNS_Cache, Drv.Slots (Slot_I).Req.Host);
            Close_Slot (Drv, Slot_I);
            return;
         end if;
      end;

      Accepted := True;
   end Submit_Request_State;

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
   begin
      if Drv = null then
         Accepted := False;
         return;
      end if;
      Submit_Request_State
        (Drv.all, HTTP_Conn, Stream_ID, Request_Tag, Head_Only,
         Req, Req_Body, Req_Body_Len, Proto_Pref, Timeout_Ms,
         CA_File, Parent_Trace, Accepted, Parent_Tracestate);
   end Submit_Request;

   procedure Cancel_For_Stream_State
     (Drv       : in out Driver_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Cancel_For_Stream_State
     (Drv       : in out Driver_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Need_Tx : Boolean;
      Failed  : Boolean;
   begin
      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).HTTP_Conn = HTTP_Conn
           and then Drv.Slots (I).Stream_ID = Stream_ID
         then
            Release_Slot_DNS (Drv, I);
            Close_Slot (Drv, I);
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         H2_Pool_Machine.Cancel_Streams
           (H         => Drv.H2_Pool (I).Core,
            Pool      => Drv.Body_Pool,
            HTTP_Conn => HTTP_Conn,
            Match_SID => True,
            Stream_ID => Stream_ID,
            Need_Tx   => Need_Tx);
         if Need_Tx
           and then Drv.H2_Pool (I).Core.State in H2C_Open | H2C_Draining
         then
            H2_Try_Flush_Tx (Drv, I, Failed);
            exit when Failed;
         end if;
      end loop;
   end Cancel_For_Stream_State;

   procedure Cancel_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
   begin
      if Drv = null then
         return;
      end if;
      Cancel_For_Stream_State (Drv.all, HTTP_Conn, Stream_ID);
   end Cancel_For_Stream;

   procedure Cancel_For_HTTP_Connection_State
     (Drv       : in out Driver_State;
      HTTP_Conn : Positive)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Cancel_For_HTTP_Connection_State
     (Drv       : in out Driver_State;
      HTTP_Conn : Positive)
   is
      Need_Tx : Boolean;
      Failed  : Boolean;
   begin
      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).HTTP_Conn = HTTP_Conn
         then
            Release_Slot_DNS (Drv, I);
            Close_Slot (Drv, I);
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         H2_Pool_Machine.Cancel_Streams
           (H         => Drv.H2_Pool (I).Core,
            Pool      => Drv.Body_Pool,
            HTTP_Conn => HTTP_Conn,
            Match_SID => False,
            Stream_ID => 1,
            Need_Tx   => Need_Tx);
         if Need_Tx
           and then Drv.H2_Pool (I).Core.State in H2C_Open | H2C_Draining
         then
            H2_Try_Flush_Tx (Drv, I, Failed);
            exit when Failed;
         end if;
      end loop;
   end Cancel_For_HTTP_Connection_State;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
   begin
      if Drv = null then
         return;
      end if;
      Cancel_For_HTTP_Connection_State (Drv.all, HTTP_Conn);
   end Cancel_For_HTTP_Connection;

   procedure Take_Completed_Reply_State
     (Drv   : in out Driver_State;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply)
     with Global => null,
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Take_Completed_Reply_State
     (Drv   : in out Driver_State;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply)
   is
   begin
      Found := False;
      Reply :=
        (HTTP_Conn     => 1,
         Stream_ID     => 1,
         Request_Tag   => 0,
         Head_Only     => False,
         Outcome       =>
           (Succeeded  => False,
            Timed_Out  => False,
            Client_Err => Status_OK,
            Resp_Head  => Empty_Response_Head),
         Resp_Body     => [others => 0],
         Resp_Body_Len => 0);
      if Drv.Reply_Q.Count = 0 then
         return;
      end if;
      declare
         H : constant Positive := Drv.Reply_Q.Head;
         Q : Queued_HTTP_Reply renames Drv.Reply_Q.Replies (H);
      begin
         Reply.HTTP_Conn     := Q.Meta.HTTP_Conn;
         Reply.Stream_ID     := Q.Meta.Stream_ID;
         Reply.Request_Tag   := Q.Meta.Request_Tag;
         Reply.Head_Only     := Q.Meta.Head_Only;
         Reply.Outcome       := Q.Meta.Outcome;
         Reply.Resp_Body_Len := Q.Meta.Resp_Body_Len;
         if Q.Meta.Resp_Body_Len > 0
           and then Q.Meta.Resp_Body_Len <= Reply.Resp_Body'Length
           and then Q.Resp_Body_Idx > 0
         then
            for I in 1 .. Q.Meta.Resp_Body_Len loop
               Reply.Resp_Body (I) :=
                 Drv.Body_Pool (Q.Resp_Body_Idx).Data (I);
            end loop;
         end if;
      end;
      H2_Pool_Machine.Consume_Completed_Reply (Drv.Reply_Q, Drv.Body_Pool);
      Found := True;
   end Take_Completed_Reply_State;

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_HTTP_Reply)
   is
   begin
      if Drv = null then
         Found := False;
         Reply :=
           (HTTP_Conn     => 1,
            Stream_ID     => 1,
            Request_Tag   => 0,
            Head_Only     => False,
            Outcome       =>
              (Succeeded  => False,
               Timed_Out  => False,
               Client_Err => Status_OK,
               Resp_Head  => Empty_Response_Head),
            Resp_Body     => [others => 0],
            Resp_Body_Len => 0);
         return;
      end if;
      Take_Completed_Reply_State (Drv.all, Found, Reply);
   end Take_Completed_Reply;

   procedure Peek_Completed_Reply_Meta
     (Drv       : access constant Driver_State;
      Found     : out Boolean;
      Reply     : out Completed_HTTP_Reply_Meta;
      Has_Bytes : out Boolean)
   is
   begin
      Reply :=
        (HTTP_Conn     => 1,
         Stream_ID     => 1,
         Request_Tag   => 0,
         Head_Only     => False,
         Outcome       =>
           (Succeeded  => False,
            Timed_Out  => False,
            Client_Err => Status_OK,
            Resp_Head  => Empty_Response_Head),
         Resp_Body_Len => 0);
      if Drv = null or else Drv.Reply_Q.Count = 0 then
         Found     := False;
         Has_Bytes := False;
         return;
      end if;
      declare
         H : constant Positive := Drv.Reply_Q.Head;
         Q : Queued_HTTP_Reply renames Drv.Reply_Q.Replies (H);
      begin
         Reply     := Q.Meta;
         Has_Bytes := (Q.Meta.Resp_Body_Len > 0 and then Q.Resp_Body_Idx > 0);
      end;
      Found := True;
   end Peek_Completed_Reply_Meta;

   function Peek_Completed_Reply_Bytes
     (Drv : access constant Driver_State)
      return access constant Outbound_Body_Buffer
   is
   begin
      if Drv.Reply_Q.Count > 0
        and then Drv.Reply_Q.Head in 1 .. Max_Reply_Cap
      then
         declare
            Idx : constant Body_Pool_Index :=
              Drv.Reply_Q.Replies (Drv.Reply_Q.Head).Resp_Body_Idx;
         begin
            if Idx > 0 then
               return Drv.Body_Pool (Idx).Data'Access;
            end if;
         end;
      end if;
      return null;
   end Peek_Completed_Reply_Bytes;

   procedure Consume_Completed_Reply_State (Drv : in out Driver_State)
     with Global => null,
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Consume_Completed_Reply_State (Drv : in out Driver_State) is
   begin
      H2_Pool_Machine.Consume_Completed_Reply (Drv.Reply_Q, Drv.Body_Pool);
   end Consume_Completed_Reply_State;

   procedure Consume_Completed_Reply (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      Consume_Completed_Reply_State (Drv.all);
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
      if Drv = null then
         return;
      end if;

      if DNS_Resolver.Client.Active_Count (Drv.DNS_State) > 0 then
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
                 HTTP2.Types.Octet (DNS_UDP_Map_Base + N);
               Last := Count;
            end if;
         end loop;
      end if;

      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
         if Drv.Slots (I).State = Slot_Resolving_DNS then
            for QT in DNS_Resolver.Types.Query_Type loop
               pragma Loop_Invariant
                 (Count <= FDs'Length and then Last = Count);
               declare
                  Int : constant Poll_Interest :=
                    DNS_Coordinator.Sub_TCP_Poll_Interest
                      (Drv.Slots (I).DNS_Job.Subs (QT),
                       Drv.Slots (I).DNS_TCP_FDs (QT) /= POSIX.Invalid_FD);
                  Tag : constant Positive :=
                    (if QT = DNS_Resolver.Types.Query_A
                     then DNS_TCP_A_Map_Base + I
                     else DNS_TCP_AAAA_Map_Base + I);
               begin
                  if Int /= Poll_None and then Count < FDs'Length then
                     Mask  := To_Poll_Mask (Int);
                     Count := Count + 1;
                     FDs (FDs'First + (Count - 1)) :=
                       (FD      => Drv.Slots (I).DNS_TCP_FDs (QT),
                        Events  => Mask,
                        Revents => 0);
                     Map_Idx (Map_Idx'First + (Count - 1)) :=
                       HTTP2.Types.Octet (Tag);
                     Last := Count;
                  end if;
               end;
            end loop;
         elsif Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).FD /= POSIX.Invalid_FD
         then
            Mask := To_Poll_Mask
              (Slot_Poll_Interest
                 (Drv.Slots (I).State,
                  Drv.Slots (I).Tx_Sent < Drv.Slots (I).Tx_Len,
                  Drv.Slots (I).TLS_Want_Write));

            if Count < FDs'Length then
               Count := Count + 1;
               FDs (FDs'First + (Count - 1)) :=
                 (FD => Drv.Slots (I).FD, Events => Mask, Revents => 0);
               Map_Idx (Map_Idx'First + (Count - 1)) := HTTP2.Types.Octet (I);
               Last := Count;
            end if;
         end if;
      end loop;

      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (Count <= FDs'Length and then Last = Count);
         if Drv.H2_Pool (I).Core.State /= H2C_Unused
           and then Drv.H2_Pool (I).FD /= POSIX.Invalid_FD
         then
            Mask := To_Poll_Mask
              (H2_Poll_Interest
                 (Drv.H2_Pool (I).Core.State,
                  Drv.H2_Pool (I).Core.Tx_Sent < Drv.H2_Pool (I).Core.Tx_Len,
                  Drv.H2_Pool (I).TLS_Want_Write));

            if Count < FDs'Length then
               Count := Count + 1;
               FDs (FDs'First + (Count - 1)) :=
                 (FD => Drv.H2_Pool (I).FD, Events => Mask, Revents => 0);
               Map_Idx (Map_Idx'First + (Count - 1)) :=
                 HTTP2.Types.Octet (H2_Map_Base + I);
               Last := Count;
            end if;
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
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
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
      use type Interfaces.C.short;
      Raw_Idx  : Natural;
      Slot_Idx : Slot_Index;
      Rev      : Interfaces.C.short;
      Conn_OK  : Boolean;
      Started  : Boolean;
      Failed   : Boolean;
   begin
      if Last < First then
         return;
      end if;

      for P in First .. Last loop
         pragma Loop_Invariant (State_Valid (Drv));
         Rev := FDs (FDs'First + (P - 1)).Revents;
         if Rev /= 0 then
            Raw_Idx := Natural (Map (Map'First + (P - 1)));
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
               if Drv.Slots (Slot_Idx).State /= Slot_Unused then
                  if POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
                     Complete_Slot_Error
                       (Drv, Slot_Idx, False, Status_Protocol_Error);
                  else
                     case Drv.Slots (Slot_Idx).State is
                        when Slot_Connecting =>
                           if Drv.Slots (Slot_Idx).FD < 0 then
                              Complete_Slot_Error
                                (Drv, Slot_Idx, False, Status_Protocol_Error);
                           else
                              POSIX.Check_Connect_Complete
                                (Drv.Slots (Slot_Idx).FD, Conn_OK);
                              if Conn_OK then
                                 Start_Connected_Slot (Drv, Slot_Idx);
                              else
                                 POSIX.Close_FD (Drv.Slots (Slot_Idx).FD);
                                 if Drv.Slots (Slot_Idx).Addr_Idx <=
                                      POSIX.Max_DNS_Endpoints
                                 then
                                    Drv.Slots (Slot_Idx).Addr_Idx :=
                                      Drv.Slots (Slot_Idx).Addr_Idx + 1;
                                 end if;
                                 Try_Connect_Next_Endpoint
                                   (Drv, Slot_Idx, Started);
                                 if not Started then
                                    Invalidate_DNS
                                      (Drv.DNS_Cache,
                                       Drv.Slots (Slot_Idx).Req.Host);
                                    Complete_Slot_Error
                                      (Drv, Slot_Idx, False,
                                       Status_Protocol_Error);
                                 end if;
                              end if;
                           end if;

                        when Slot_TLS_Handshaking =>
                           Drive_TLS_Handshake (Drv, Slot_Idx);

                        when Slot_Exchanging =>
                           if Drv.Slots (Slot_Idx).Tx_Sent <
                                Drv.Slots (Slot_Idx).Tx_Len
                             and then (POSIX.Event_Set (Rev, POSIX.POLLOUT)
                                       or else
                                         Drv.Slots (Slot_Idx).TLS_Want_Read)
                           then
                              Try_Flush_Tx (Drv, Slot_Idx, Failed);
                           else
                              Failed := False;
                           end if;

                           if not Failed
                             and then Drv.Slots (Slot_Idx).State =
                                        Slot_Exchanging
                             and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                                       or else POSIX.Event_Set
                                                 (Rev, POSIX.POLLHUP)
                                       or else POSIX.Event_Set
                                                 (Rev, POSIX.POLLERR)
                                       or else
                                         Drv.Slots (Slot_Idx).TLS_Want_Write)
                           then
                              Drive_Exchange_Read (Drv, Slot_Idx);
                           end if;

                        when Slot_Unused | Slot_Resolving_DNS =>
                           null;
                     end case;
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
      if Drv = null then
         return;
      end if;
      Step_State (Drv.all, FDs, First, Last, Map);
   end Step;

   procedure Check_Timeouts_State (Drv : in out Driver_State)
     with Global => (Input  => POSIX.Monotonic_Clock,
                     In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Check_Timeouts_State (Drv : in out Driver_State) is
      Now_Ms  : constant Unsigned_64 := POSIX.Current_Monotonic_Ms;
      Now_S   : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
      Actions : H2_Pool_Machine.H2_Step_Actions;
      Failed  : Boolean;
   begin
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
               pragma Loop_Invariant (State_Valid (Drv));
               DNS_Resolver.Client.On_Tick
                 (Drv.DNS_State, Now_Ms, T_H, Act, Retry_B, Retry_L);
               exit when Act = DNS_Resolver.Client.Action_None;

               Hit_I := 0;
               for I in Drv.Slots'Range loop
                  pragma Loop_Invariant (Hit_I = 0);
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
                     if Drv.DNS_UDP_FDs (NS_I) >= 0
                       and then Retry_L <= Retry_B'Length
                     then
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
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Slots (I).State /= Slot_Unused
           and then Server_Logic.Is_Deadline_Expired
                      (True, Now_Ms, Drv.Slots (I).Deadline_Ms)
         then
            if Drv.Slots (I).State = Slot_Connecting then
               Invalidate_DNS (Drv.DNS_Cache, Drv.Slots (I).Req.Host);
            elsif Drv.Slots (I).State = Slot_Resolving_DNS then
               Release_Slot_DNS (Drv, I);
            end if;
            Complete_Slot_Error (Drv, I, True, Status_Protocol_Error);
         end if;
      end loop;

      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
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
   end Check_Timeouts_State;

   procedure Check_Timeouts (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      Check_Timeouts_State (Drv.all);
   end Check_Timeouts;

   function Next_Timeout_Ms
     (Drv        : access constant Driver_State;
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

   procedure Shutdown_And_Close_All_State (Drv : in out Driver_State)
     with Global => (In_Out => (POSIX.OS_Runtime,
                                TLS_Client.Shim.TLS_Runtime)),
          Pre    => State_Valid (Drv),
          Post   => State_Valid (Drv);

   procedure Shutdown_And_Close_All_State (Drv : in out Driver_State) is
   begin
      for I in Drv.Slots'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Slots (I).State /= Slot_Unused then
            Release_Slot_DNS (Drv, I);
            Close_Slot (Drv, I);
         end if;
      end loop;
      for N in DNS_Local.Nameserver_Index loop
         POSIX.Close_FD (Drv.DNS_UDP_FDs (N));
      end loop;
      for I in Drv.Idle_Pool'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.Idle_Pool (I).Occupied then
            Close_Idle_Entry (Drv.Idle_Pool (I));
         end if;
      end loop;
      for I in Drv.H2_Pool'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         if Drv.H2_Pool (I).Core.State /= H2C_Unused then
            H2_Close_Conn_Transport (Drv, I);
         end if;
      end loop;
      for I in Drv.Reply_Q.Replies'Range loop
         pragma Loop_Invariant (State_Valid (Drv));
         H2_Pool_Machine.Free_Body_Buf
           (Drv.Body_Pool, Drv.Reply_Q.Replies (I).Resp_Body_Idx);
      end loop;
      Drv.Reply_Q.Count := 0;
   end Shutdown_And_Close_All_State;

   procedure Shutdown_And_Close_All (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      Shutdown_And_Close_All_State (Drv.all);
   end Shutdown_And_Close_All;

   procedure Free_Driver is new Ada.Unchecked_Deallocation
     (Object => Driver_State, Name => Driver_Access);

   procedure Free (Drv : in out Driver_Access) is
   begin
      Free_Driver (Drv);
   end Free;

end HTTP2_Webserver.HTTP_Client_Driver;
