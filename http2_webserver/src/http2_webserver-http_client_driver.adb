--  Implementation of HTTP2_Webserver.HTTP_Client_Driver (SPARK_Mode => Off).

with Interfaces.C;
with TTL_Cache.Types;

package body HTTP2_Webserver.HTTP_Client_Driver
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP_Client.Types;
   use HTTP2_Webserver.Workflow;
   use type TLS_Client.Types.Status_Code;
   use type TLS_Client.Types.Session_State;
   use type TLS_Client.Types.Negotiated_ALPN;
   use type TTL_Cache.Types.Lookup_Status;
   use type POSIX.FD_Type;

   function To_ALPN (P : Outbound_Protocol_Pref)
     return TLS_Client.Types.ALPN_Preference;
   procedure Invalidate_DNS
     (Drv  : Driver_Access;
      Host : Bounded_Host);
   procedure Pop_Idle_Conn
     (Drv   : Driver_Access;
      Host  : Bounded_Host;
      Port  : Port_Number;
      FD    : out POSIX.FD_Type;
      Found : out Boolean);
   procedure Park_Idle_Conn
     (Drv  : Driver_Access;
      FD   : in out POSIX.FD_Type;
      Host : Bounded_Host;
      Port : Port_Number);
   procedure Close_Slot (S : in out Outbound_Slot);
   procedure Enqueue_Reply
     (Drv   : Driver_Access;
      Reply : Completed_HTTP_Reply);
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

   procedure Pop_Idle_Conn
     (Drv   : Driver_Access;
      Host  : Bounded_Host;
      Port  : Port_Number;
      FD    : out POSIX.FD_Type;
      Found : out Boolean)
   is
      Now_S : constant Integer_64 := POSIX.Current_Monotonic_Seconds;
   begin
      FD    := POSIX.Invalid_FD;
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
                  POSIX.Close_FD (E.FD);
                  E.Occupied := False;
               elsif not Found
                 and then E.Port = Port
                 and then E.Host.Length = Host.Length
                 and then E.Host.Data (1 .. E.Host.Length) =
                            Host.Data (1 .. Host.Length)
               then
                  FD         := E.FD;
                  E.FD       := POSIX.Invalid_FD;
                  E.Occupied := False;
                  Found      := True;
               end if;
            end if;
         end;
      end loop;
   end Pop_Idle_Conn;

   procedure Park_Idle_Conn
     (Drv  : Driver_Access;
      FD   : in out POSIX.FD_Type;
      Host : Bounded_Host;
      Port : Port_Number)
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
         POSIX.Close_FD (Drv.Idle_Pool (Slot_Idx).FD);
      end if;
      Drv.Idle_Pool (Slot_Idx) :=
        (Occupied  => True,
         FD        => FD,
         Host      => Host,
         Port      => Port,
         Last_Used => Now_S);
      FD := POSIX.Invalid_FD;
   end Park_Idle_Conn;

   procedure Close_Slot (S : in out Outbound_Slot) is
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
      S.State          := Slot_Unused;
      S.Use_TLS        := False;
      S.TLS_Want_Read  := False;
      S.TLS_Want_Write := False;
      S.Tx_Len         := 0;
      S.Tx_Sent        := 0;
      S.Resp_Body_Len    := 0;
      S.Reused_Idle_Conn := False;
      S.Addrs            := POSIX.Empty_DNS_List;
      S.Addr_Idx       := 1;
   end Close_Slot;

   procedure Enqueue_Reply
     (Drv   : Driver_Access;
      Reply : Completed_HTTP_Reply)
   is
      Tail : Positive;
   begin
      if Drv.Reply_Count >= Max_Reply_Cap then
         return;
      end if;
      Tail := ((Drv.Reply_Head - 1 + Drv.Reply_Count) mod Max_Reply_Cap) + 1;
      Drv.Replies (Tail) := Reply;
      Drv.Reply_Count    := Drv.Reply_Count + 1;
   end Enqueue_Reply;

   procedure Complete_Slot_Error
     (Drv       : Driver_Access;
      Slot_Idx  : Positive;
      Timed_Out : Boolean;
      Err       : Client_Status)
   is
      S     : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Reply : Completed_HTTP_Reply;
   begin
      Reply.HTTP_Conn     := S.HTTP_Conn;
      Reply.Stream_ID     := S.Stream_ID;
      Reply.Request_Tag   := S.Request_Tag;
      Reply.Head_Only     := S.Head_Only;
      Reply.Outcome       :=
        (Succeeded  => False,
         Timed_Out  => Timed_Out,
         Client_Err => Err,
         Resp_Head  => Empty_Response_Head);
      Reply.Resp_Body_Len := 0;
      Close_Slot (S);
      Enqueue_Reply (Drv, Reply);
   end Complete_Slot_Error;

   procedure Complete_Slot_Success
     (Drv      : Driver_Access;
      Slot_Idx : Positive)
   is
      S     : Outbound_Slot renames Drv.Slots (Slot_Idx);
      Reply : Completed_HTTP_Reply;
   begin
      Reply.HTTP_Conn     := S.HTTP_Conn;
      Reply.Stream_ID     := S.Stream_ID;
      Reply.Request_Tag   := S.Request_Tag;
      Reply.Head_Only     := S.Head_Only;
      Reply.Outcome       :=
        (Succeeded  => True,
         Timed_Out  => False,
         Client_Err => Status_OK,
         Resp_Head  => HTTP_Client.Session.Get_Response_Head (S.Exch));
      Reply.Resp_Body_Len := S.Resp_Body_Len;
      for I in 1 .. S.Resp_Body_Len loop
         Reply.Resp_Body (I) := S.Resp_Body (I);
      end loop;
      if not S.Use_TLS
        and then S.Proto_Pref /= Force_HTTP_2
        and then not Reply.Outcome.Resp_Head.Connection_Close
        and then S.FD /= POSIX.Invalid_FD
      then
         Park_Idle_Conn (Drv, S.FD, S.Req.Host, S.Req.Port);
      end if;
      Close_Slot (S);
      Enqueue_Reply (Drv, Reply);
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
      HTTP_Client.Session.Initialize (S.Exch, Proto, St);
      if St /= Status_OK then
         Complete_Slot_Error (Drv, Slot_Idx, False, St);
         return;
      end if;

      HTTP_Client.Session.Begin_Request
        (Exch     => S.Exch,
         Req      => S.Req,
         Req_Body => S.Req_Body (1 .. S.Req_Body_Len),
         Out_Buf  => S.Tx_Buf,
         Out_Len  => S.Tx_Len,
         Status   => St);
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
               if S.Reused_Idle_Conn and then S.Resp_Body_Len = 0 then
                  declare
                     Started : Boolean;
                  begin
                     POSIX.Close_FD (S.FD);
                     S.Reused_Idle_Conn := False;
                     S.Tx_Len           := 0;
                     S.Tx_Sent          := 0;
                     Try_Connect_Next_Endpoint (Drv, Slot_Idx, Started);
                     if Started then
                        return;
                     end if;
                     Invalidate_DNS (Drv, S.Req.Host);
                  end;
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
            if S.Reused_Idle_Conn and then S.Resp_Body_Len = 0 then
               declare
                  Started : Boolean;
               begin
                  POSIX.Close_FD (S.FD);
                  S.Reused_Idle_Conn := False;
                  S.Tx_Len           := 0;
                  S.Tx_Sent          := 0;
                  Try_Connect_Next_Endpoint (Drv, Slot_Idx, Started);
                  if Started then
                     return;
                  end if;
                  Invalidate_DNS (Drv, S.Req.Host);
               end;
            end if;
            HTTP_Client.Session.Feed_EOF (S.Exch, St);
            if St = Status_OK then
               Complete_Slot_Success (Drv, Slot_Idx);
            else
               Complete_Slot_Error (Drv, Slot_Idx, False, St);
            end if;
            return;
         elsif N_Read > 0 then
            HTTP_Client.Session.Feed_Response
              (Exch     => S.Exch,
               Input    => Rx_Buf (1 .. N_Read),
               Body_Buf => S.Resp_Body,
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

   procedure Initialize
     (Drv             : out Driver_Access;
      DNS_TTL_Seconds : Positive :=
        HTTP2_Webserver.Config.Default_Outbound_DNS_TTL_S)
   is
   begin
      Drv := new Driver_State;
      Drv.DNS_TTL_S := DNS_TTL_Seconds;
      DNS_Cache_Table.Initialize (Drv.DNS_Cache);
      for I in Drv.Slots'Range loop
         TLS_Client.Session.Init_Session (Drv.Slots (I).TLS_Sess);
         Drv.Slots (I).State := Slot_Unused;
         Drv.Slots (I).FD    := POSIX.Invalid_FD;
      end loop;
      for I in Drv.Idle_Pool'Range loop
         Drv.Idle_Pool (I).Occupied := False;
         Drv.Idle_Pool (I).FD       := POSIX.Invalid_FD;
      end loop;
      Drv.Reply_Head  := 1;
      Drv.Reply_Count := 0;
   end Initialize;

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
      return Count;
   end In_Flight_Count;

   function DNS_Cache_Count (Drv : Driver_Access) return Natural is
   begin
      if Drv = null then
         return 0;
      end if;
      return DNS_Cache_Table.Active_Count (Drv.DNS_Cache);
   end DNS_Cache_Count;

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
      Accepted     : out Boolean)
   is
      Free_Idx  : Natural := 0;
      DNS_Key   : TTL_Cache.Types.Cache_Key;
      Key_OK    : Boolean;
      Now_Sec   : Integer_64;
      Addrs     : POSIX.DNS_Address_List := POSIX.Empty_DNS_List;
      Look_Stat : TTL_Cache.Types.Lookup_Status;
      Res_OK    : Boolean;
      Started   : Boolean;
   begin
      Accepted := False;
      if Drv = null
        or else not Is_Valid_Request (Req)
        or else Req_Body_Len > Req_Body'Length
        or else Req_Body_Len >
          HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
        or else Req.Body_Len /= Req_Body_Len
        or else CA_File'Length > Max_CA_Len
      then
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

      --  Dual-stack DNS lookup via monotonic TTL_Cache.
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
            if not Res_OK or else Addrs.Count = 0 then
               return;
            end if;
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
         end if;
      end;

      declare
         S : Outbound_Slot renames Drv.Slots (Free_Idx);
      begin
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
         S.Req            := Req;
         S.Req_Body_Len   := Req_Body_Len;
         for I in 1 .. Req_Body_Len loop
            S.Req_Body (I) := Req_Body (Req_Body'First + I - 1);
         end loop;
         S.Proto_Pref := Proto_Pref;
         S.CA_File    := [others => ' '];
         S.CA_Len     := CA_File'Length;
         if CA_File'Length > 0 then
            S.CA_File (1 .. CA_File'Length) := CA_File;
         end if;
         S.Deadline := Clock + Milliseconds (Timeout_Ms);
         S.Reused_Idle_Conn := False;
         TLS_Client.Session.Init_Session (S.TLS_Sess);

         if not S.Use_TLS and then S.Proto_Pref /= Force_HTTP_2 then
            declare
               Idle_FD    : POSIX.FD_Type;
               Found_Idle : Boolean;
            begin
               Pop_Idle_Conn
                 (Drv, S.Req.Host, S.Req.Port, Idle_FD, Found_Idle);
               if Found_Idle then
                  S.FD               := Idle_FD;
                  S.Reused_Idle_Conn := True;
                  Begin_Protocol_Exchange (Drv, Free_Idx, Proto_HTTP_1_1);
                  Accepted := True;
                  return;
               end if;
            end;
         end if;

         Try_Connect_Next_Endpoint (Drv, Free_Idx, Started);
         if not Started then
            Invalidate_DNS (Drv, S.Req.Host);
            Close_Slot (S);
            return;
         end if;
      end;

      Accepted := True;
   end Submit_Request;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Drv.Slots (I).HTTP_Conn = HTTP_Conn
         then
            Close_Slot (Drv.Slots (I));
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
      Reply           := Drv.Replies (Drv.Reply_Head);
      Drv.Reply_Head  := (Drv.Reply_Head mod Max_Reply_Cap) + 1;
      Drv.Reply_Count := Drv.Reply_Count - 1;
      Found           := True;
   end Take_Completed_Reply;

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

      for I in Drv.Slots'Range loop
         declare
            S : Outbound_Slot renames Drv.Slots (I);
         begin
            if S.State /= Slot_Unused and then S.FD /= POSIX.Invalid_FD then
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
                  when Slot_Unused =>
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
   end Append_Poll_FDs;

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
   is
      use type Interfaces.C.short;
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
            Slot_Idx := Positive (Map (P));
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
                              --  Fallback to next resolved endpoint if any.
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

                        when Slot_Unused =>
                           null;
                     end case;
                  end if;
               end if;
            end;
         end if;
      end loop;
   end Step;

   procedure Check_Timeouts (Drv : Driver_Access) is
      Now : constant Time := Clock;
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused
           and then Now >= Drv.Slots (I).Deadline
         then
            if Drv.Slots (I).State = Slot_Connecting then
               Invalidate_DNS (Drv, Drv.Slots (I).Req.Host);
            end if;
            Complete_Slot_Error (Drv, I, True, Status_Protocol_Error);
         end if;
      end loop;
   end Check_Timeouts;

   procedure Shutdown_And_Close_All (Drv : Driver_Access) is
   begin
      if Drv = null then
         return;
      end if;
      for I in Drv.Slots'Range loop
         if Drv.Slots (I).State /= Slot_Unused then
            Close_Slot (Drv.Slots (I));
         end if;
      end loop;
      for I in Drv.Idle_Pool'Range loop
         if Drv.Idle_Pool (I).Occupied then
            POSIX.Close_FD (Drv.Idle_Pool (I).FD);
            Drv.Idle_Pool (I).Occupied := False;
         end if;
      end loop;
   end Shutdown_And_Close_All;

end HTTP2_Webserver.HTTP_Client_Driver;
