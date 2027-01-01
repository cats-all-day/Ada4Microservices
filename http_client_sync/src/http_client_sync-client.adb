--  Implementation of HTTP_Client_Sync.Client (SPARK_Mode => On).

with Interfaces;
with HTTP_Client.Session;
with TLS_Client.Types;
with TLS_Client.Session;
with TTL_Cache.Types;

package body HTTP_Client_Sync.Client
  with SPARK_Mode => On
is
   use Interfaces;
   use HTTP_Client.Types;
   use type TLS_Client.Types.Status_Code;
   use type TLS_Client.Types.Session_State;
   use type TLS_Client.Types.Negotiated_ALPN;
   use type TTL_Cache.Types.Lookup_Status;
   use type HTTP_Client_Sync.POSIX.FD_Type;

   function Compute_Deadline_Ms
     (Now_Ms     : Unsigned_64;
      Timeout_Ms : Positive) return Unsigned_64
     with Global => null;

   function Remaining_Ms
     (Now_Ms      : Unsigned_64;
      Deadline_Ms : Unsigned_64) return Natural
     with Global => null;

   function Compute_Deadline_Ms
     (Now_Ms     : Unsigned_64;
      Timeout_Ms : Positive) return Unsigned_64
   is
      Delta_Ms : constant Unsigned_64 := Unsigned_64 (Timeout_Ms);
   begin
      if Unsigned_64'Last - Now_Ms >= Delta_Ms then
         return Now_Ms + Delta_Ms;
      end if;
      return Unsigned_64'Last;
   end Compute_Deadline_Ms;

   function Remaining_Ms
     (Now_Ms      : Unsigned_64;
      Deadline_Ms : Unsigned_64) return Natural
   is
      Diff : Unsigned_64;
   begin
      if Now_Ms >= Deadline_Ms then
         return 0;
      end if;
      Diff := Deadline_Ms - Now_Ms;
      if Diff > Unsigned_64 (Natural'Last) then
         return Natural'Last;
      end if;
      return Natural (Diff);
   end Remaining_Ms;

   procedure Initialize (C : out Sync_Client) is
   begin
      DNS_Cache_Table.Initialize (C.DNS_Cache);
   end Initialize;

   procedure Clear_DNS_Cache (C : in out Sync_Client) is
   begin
      DNS_Cache_Table.Clear (C.DNS_Cache);
   end Clear_DNS_Cache;

   procedure Execute
     (C             : in out Sync_Client;
      Req           : HTTP_Client.Types.Request_Spec;
      Req_Body      : HTTP_Client.Types.Octet_Array;
      Cfg           : Client_Config;
      Resp_Head     : out HTTP_Client.Types.Response_Head;
      Resp_Body     : out HTTP_Client.Types.Octet_Array;
      Resp_Body_Len : out Natural;
      Net_Status    : out Transport_Status;
      Proto_Status  : out HTTP_Client.Types.Client_Status)
   is
      Start_Ms    : constant Unsigned_64 := POSIX.Current_Monotonic_Ms;
      Deadline_Ms : constant Unsigned_64 :=
        Compute_Deadline_Ms (Start_Ms, Cfg.Timeout_Ms);
      CA_Str      : constant String := Cfg.CA_File (1 .. Cfg.CA_File_Len);
      DNS_Key     : TTL_Cache.Types.Cache_Key;
      Key_OK      : Boolean;
      Now_Sec     : Interfaces.Integer_64;
      Addrs       : DNS_Address_List := Empty_DNS_List;
      Look_Stat   : TTL_Cache.Types.Lookup_Status;
      Res_OK      : Boolean;
      FD          : POSIX.FD_Type := POSIX.Invalid_FD;
      In_Prog     : Boolean;
      Conn_OK     : Boolean;
      Connected   : Boolean := False;
      Use_TLS     : constant Boolean := (Req.Scheme = Scheme_HTTPS);
      TLS_Sess    : TLS_Client.Session.Client_Session;
      TLS_Stat    : TLS_Client.Types.Status_Code;
      Neg_ALPN    : TLS_Client.Types.Negotiated_ALPN;
      Proto       : Protocol_Version;
      Exch        : HTTP_Client.Session.Client_Exchange;
      Out_Buf     : Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size);
      Out_Len     : Natural;
      Rx_Chunk    : Octet_Array (1 .. 16_384) := [others => 0];
      TLS_Rx      : TLS_Client.Types.Octet_Array (1 .. 16_384);
      TLS_Tx      : TLS_Client.Types.Octet_Array
        (1 .. HTTP_Client.Session.Min_Out_Buffer_Size) := [others => 0];
      Rem_Ms      : Natural;
      Now_Ms      : Unsigned_64;
      Readable    : Boolean;
      Writable    : Boolean;
      Hangup_Err  : Boolean;
      Timed_Out   : Boolean;
      Poll_OK     : Boolean;
      Got_Bytes   : Natural;
      EOF_Flag    : Boolean;
      Would_Block : Boolean;
      IO_OK       : Boolean;

      procedure Cleanup
        with Global => (Input  => (Use_TLS, FD, TLS_Sess),
                        In_Out => (POSIX.POSIX_Runtime,
                                   TLS_Client.Shim.TLS_Runtime)),
             Pre    => TLS_Client.Session.Valid_Session (TLS_Sess);

      procedure Write_All
        (Data : Octet_Array;
         Len  : Natural;
         Stat : out Transport_Status)
        with Global => (Input  => (Deadline_Ms, Use_TLS, FD,
                                   POSIX.Monotonic_Clock),
                        In_Out => (TLS_Sess, TLS_Tx,
                                   POSIX.POSIX_Runtime,
                                   TLS_Client.Shim.TLS_Runtime)),
             Pre    => FD >= 0
                       and then Len <= Data'Length
                       and then Len <= TLS_Tx'Length
                       and then TLS_Client.Session.Valid_Session (TLS_Sess)
                       and then (if Use_TLS then
                                   TLS_Client.Session.State (TLS_Sess) =
                                     TLS_Client.Types.State_Established),
             Post   => TLS_Client.Session.Valid_Session (TLS_Sess)
                       and then (if Use_TLS and then Stat = Transport_OK then
                                   TLS_Client.Session.State (TLS_Sess) =
                                     TLS_Client.Types.State_Established);

      procedure Cleanup is
         Local_FD   : POSIX.FD_Type := FD;
         Local_Sess : TLS_Client.Session.Client_Session := TLS_Sess;
         Close_St   : TLS_Client.Types.Status_Code;
      begin
         pragma Warnings (Off, "is set by * but not used after the call");
         if Use_TLS
           and then TLS_Client.Session.State (Local_Sess) /=
             TLS_Client.Types.State_Closed
         then
            TLS_Client.Session.Close (Local_Sess, Close_St);
            pragma Unreferenced (Close_St);
         end if;
         POSIX.Close_FD (Local_FD);
         pragma Warnings (On, "is set by * but not used after the call");
      end Cleanup;

      procedure Write_All
        (Data : Octet_Array;
         Len  : Natural;
         Stat : out Transport_Status)
      is
         Sent       : Natural := 0;
         Chunk_Sent : Natural;
         Wait_R     : Boolean;
         Wait_W     : Boolean;
         W_TLS_Stat : TLS_Client.Types.Status_Code;
         W_Now_Ms   : Unsigned_64;
         W_Rem_Ms   : Natural;
         W_R, W_W, W_H, W_TO, W_POK : Boolean;
         W_WB, W_IO : Boolean;
         Rem_Len    : Natural;
      begin
         Stat := Transport_OK;
         while Sent < Len loop
            pragma Loop_Invariant (Sent < Len);
            pragma Loop_Invariant
              (TLS_Client.Session.Valid_Session (TLS_Sess));
            pragma Loop_Invariant
              (if Use_TLS then
                 TLS_Client.Session.State (TLS_Sess) =
                   TLS_Client.Types.State_Established);

            Rem_Len := Len - Sent;
            if Use_TLS then
               for I in 1 .. Rem_Len loop
                  pragma Loop_Invariant (I in 1 .. Rem_Len);
                  TLS_Tx (I) := Data (Data'First + Sent + I - 1);
               end loop;
               TLS_Client.Session.Write
                 (TLS_Sess, TLS_Tx (1 .. Rem_Len), Chunk_Sent, W_TLS_Stat);
               if W_TLS_Stat = TLS_Client.Types.Status_OK then
                  Sent := Sent + Chunk_Sent;
               elsif TLS_Client.Types.Is_Retryable (W_TLS_Stat) then
                  W_Now_Ms := POSIX.Current_Monotonic_Ms;
                  W_Rem_Ms := Remaining_Ms (W_Now_Ms, Deadline_Ms);
                  if W_Rem_Ms = 0 then
                     Stat := Transport_Timeout;
                     return;
                  end if;
                  Wait_R := (W_TLS_Stat = TLS_Client.Types.Status_Want_Read);
                  Wait_W := (W_TLS_Stat = TLS_Client.Types.Status_Want_Write);
                  POSIX.Poll_Single
                    (FD, Wait_R, Wait_W, W_Rem_Ms,
                     W_R, W_W, W_H, W_TO, W_POK);
                  if not W_POK
                    or else (W_H and then not W_R and then not W_W)
                  then
                     Stat := Transport_IO_Error;
                     return;
                  elsif W_TO then
                     Stat := Transport_Timeout;
                     return;
                  end if;
               else
                  Stat := Transport_TLS_Error;
                  return;
               end if;
            else
               POSIX.Write_Non_Blocking
                 (FD, Data (Data'First + Sent .. Data'First + Len - 1),
                  Rem_Len, Chunk_Sent, W_WB, W_IO);
               if not W_IO then
                  Stat := Transport_IO_Error;
                  return;
               elsif W_WB then
                  W_Now_Ms := POSIX.Current_Monotonic_Ms;
                  W_Rem_Ms := Remaining_Ms (W_Now_Ms, Deadline_Ms);
                  if W_Rem_Ms = 0 then
                     Stat := Transport_Timeout;
                     return;
                  end if;
                  POSIX.Poll_Single
                    (FD, False, True, W_Rem_Ms,
                     W_R, W_W, W_H, W_TO, W_POK);
                  if not W_POK
                    or else (W_H and then not W_R and then not W_W)
                  then
                     Stat := Transport_IO_Error;
                     return;
                  elsif W_TO then
                     Stat := Transport_Timeout;
                     return;
                  end if;
               else
                  Sent := Sent + Chunk_Sent;
               end if;
            end if;
         end loop;
      end Write_All;

   begin
      Resp_Head     := Empty_Response_Head;
      Resp_Body     := [others => 0];
      Resp_Body_Len := 0;
      Net_Status    := Transport_Invalid_Request;
      Proto_Status  := Status_Invalid_Request;
      TLS_Client.Session.Init_Session (TLS_Sess);

      if not Is_Valid_Request (Req)
        or else Req.Body_Len /= Req_Body'Length
        or else Req_Body'Length > 16_384
        or else Resp_Body'Length > 1_048_576
      then
         return;
      end if;

      --  1. Dual-stack DNS resolution with monotonic TTL_Cache lookup.
      declare
         Host_Str : constant String := Unbracket_Host (Req.Host);
      begin
         Now_Sec := POSIX.Current_Monotonic_Seconds;
         TTL_Cache.Types.Make_Key_From_String (Host_Str, DNS_Key, Key_OK);
         if Key_OK then
            DNS_Cache_Table.Get
              (C.DNS_Cache, DNS_Key, Now_Sec, Addrs, Look_Stat);
         else
            Look_Stat := TTL_Cache.Types.Lookup_Miss_Not_Found;
         end if;

         if Look_Stat /= TTL_Cache.Types.Lookup_Hit or else Addrs.Count = 0
         then
            POSIX.Resolve_Host (Host_Str, Addrs, Res_OK);
            if not Res_OK or else Addrs.Count = 0 then
               Net_Status := Transport_DNS_Error;
               return;
            end if;
            if Key_OK then
               declare
                  Put_Stat : TTL_Cache.Types.Put_Status;
               begin
                  DNS_Cache_Table.Put
                    (C.DNS_Cache, DNS_Key, Addrs,
                     Now_Sec, Interfaces.Integer_64 (Cfg.DNS_TTL_Seconds),
                     Put_Stat);
                  pragma Unreferenced (Put_Stat);
               end;
            end if;
         end if;

         --  2. Non-blocking dual-stack TCP connect trying endpoints in order.
         for I in 1 .. Addrs.Count loop
            pragma Loop_Invariant (not Connected);
            pragma Loop_Invariant (FD = POSIX.Invalid_FD);
            pragma Loop_Invariant
              (TLS_Client.Session.Valid_Session (TLS_Sess));
            pragma Loop_Invariant
              (TLS_Client.Session.State (TLS_Sess) =
                 TLS_Client.Types.State_Closed);

            POSIX.Connect_Endpoint_Non_Blocking
              (Addrs.Items (I), Req.Port, FD, In_Prog, Conn_OK);
            if Conn_OK then
               if not In_Prog then
                  Connected := True;
                  exit;
               end if;
               Now_Ms := POSIX.Current_Monotonic_Ms;
               Rem_Ms := Remaining_Ms (Now_Ms, Deadline_Ms);
               if Rem_Ms = 0 then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               POSIX.Poll_Single
                 (FD, False, True, Rem_Ms,
                  Readable, Writable, Hangup_Err, Timed_Out, Poll_OK);
               if Timed_Out then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               if Poll_OK
                 and then (Writable or else Readable or else Hangup_Err)
               then
                  POSIX.Check_Connect_Complete (FD, Conn_OK);
                  if Conn_OK then
                     Connected := True;
                     exit;
                  end if;
               end if;
               POSIX.Close_FD (FD);
            end if;
         end loop;

         if not Connected or else FD < 0 then
            Cleanup;
            Net_Status := Transport_Connect_Error;
            return;
         end if;

         --  3. Optional TLS handshake with ALPN negotiation.
         if Use_TLS then
            if not TLS_Client.Types.Is_Valid_Server_Name (Host_Str)
              or else not TLS_Client.Types.Is_Valid_CA_Path (CA_Str)
            then
               Cleanup;
               Net_Status := Transport_Invalid_Request;
               return;
            end if;

            TLS_Client.Session.Open
              (S           => TLS_Sess,
               FD          => TLS_Client.Types.Valid_Socket_FD (FD),
               Server_Name => Host_Str,
               CA_File     => CA_Str,
               Status      => TLS_Stat,
               ALPN        => To_ALPN (Cfg.Protocol));
            if TLS_Stat /= TLS_Client.Types.Status_OK then
               Cleanup;
               Net_Status := Transport_TLS_Error;
               return;
            end if;

            loop
               pragma Loop_Invariant (FD >= 0);
               pragma Loop_Invariant
                 (TLS_Client.Session.Valid_Session (TLS_Sess));
               pragma Loop_Invariant
                 (TLS_Client.Session.State (TLS_Sess) =
                    TLS_Client.Types.State_Handshaking);

               TLS_Client.Session.Handshake (TLS_Sess, TLS_Stat);
               exit when TLS_Stat = TLS_Client.Types.Status_OK;
               if not TLS_Client.Types.Is_Retryable (TLS_Stat) then
                  Cleanup;
                  Net_Status := Transport_TLS_Error;
                  return;
               end if;
               Now_Ms := POSIX.Current_Monotonic_Ms;
               Rem_Ms := Remaining_Ms (Now_Ms, Deadline_Ms);
               if Rem_Ms = 0 then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               POSIX.Poll_Single
                 (FD,
                  TLS_Stat = TLS_Client.Types.Status_Want_Read,
                  TLS_Stat = TLS_Client.Types.Status_Want_Write,
                  Rem_Ms,
                  Readable, Writable, Hangup_Err, Timed_Out, Poll_OK);
               if not Poll_OK
                 or else (Hangup_Err and then not Readable
                          and then not Writable)
               then
                  Cleanup;
                  Net_Status := Transport_TLS_Error;
                  return;
               elsif Timed_Out then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
            end loop;

            TLS_Client.Session.Get_Negotiated_ALPN
              (TLS_Sess, Neg_ALPN, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK
              and then Neg_ALPN = TLS_Client.Types.Negotiated_H2
            then
               Proto := Proto_HTTP_2;
            elsif Cfg.Protocol = Force_HTTP_2 then
               Proto := Proto_HTTP_2;
            else
               Proto := Proto_HTTP_1_1;
            end if;
         else
            Proto := (if Cfg.Protocol = Force_HTTP_2 then Proto_HTTP_2
                      else Proto_HTTP_1_1);
         end if;
      end;

      --  4. Initialize Sans-I/O HTTP_Client.Session and send request.
      HTTP_Client.Session.Initialize (Exch, Proto, Proto_Status);
      if Proto_Status /= Status_OK then
         Cleanup;
         Net_Status := Transport_Protocol_Error;
         return;
      end if;

      HTTP_Client.Session.Begin_Request
        (Exch, Req, Req_Body, Out_Buf, Out_Len, Proto_Status);
      if Proto_Status /= Status_OK then
         Cleanup;
         Net_Status := Transport_Protocol_Error;
         return;
      end if;

      Write_All (Out_Buf, Out_Len, Net_Status);
      if Net_Status /= Transport_OK then
         Cleanup;
         return;
      end if;

      --  5. Drive response read/feed loop until complete, EOF, or timeout.
      loop
         pragma Loop_Invariant (FD >= 0);
         pragma Loop_Invariant (Resp_Body_Len <= Resp_Body'Length);
         pragma Loop_Invariant (TLS_Client.Session.Valid_Session (TLS_Sess));
         pragma Loop_Invariant
           (if Use_TLS then
              TLS_Client.Session.State (TLS_Sess) =
                TLS_Client.Types.State_Established);
         pragma Loop_Invariant
           (HTTP_Client.Session.Exchange_Valid (Exch));

         if Use_TLS then
            TLS_Client.Session.Read (TLS_Sess, TLS_Rx, Got_Bytes, TLS_Stat);
            if TLS_Stat = TLS_Client.Types.Status_OK then
               for I in 1 .. Got_Bytes loop
                  pragma Loop_Invariant (I in 1 .. Got_Bytes);
                  Rx_Chunk (I) := TLS_Rx (I);
               end loop;
               EOF_Flag    := False;
               Would_Block := False;
            elsif TLS_Stat = TLS_Client.Types.Status_EOF then
               Got_Bytes   := 0;
               EOF_Flag    := True;
               Would_Block := False;
            elsif TLS_Client.Types.Is_Retryable (TLS_Stat) then
               Now_Ms := POSIX.Current_Monotonic_Ms;
               Rem_Ms := Remaining_Ms (Now_Ms, Deadline_Ms);
               if Rem_Ms = 0 then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               POSIX.Poll_Single
                 (FD,
                  TLS_Stat = TLS_Client.Types.Status_Want_Read,
                  TLS_Stat = TLS_Client.Types.Status_Want_Write,
                  Rem_Ms,
                  Readable, Writable, Hangup_Err, Timed_Out, Poll_OK);
               if not Poll_OK
                 or else (Hangup_Err and then not Readable
                          and then not Writable)
               then
                  Cleanup;
                  Net_Status := Transport_IO_Error;
                  return;
               elsif Timed_Out then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               Would_Block := True;
               EOF_Flag    := False;
               Got_Bytes   := 0;
            else
               Cleanup;
               Net_Status := Transport_TLS_Error;
               return;
            end if;
         else
            POSIX.Read_Non_Blocking
              (FD, Rx_Chunk, Got_Bytes, EOF_Flag, Would_Block, IO_OK);
            if not IO_OK then
               Cleanup;
               Net_Status := Transport_IO_Error;
               return;
            elsif Would_Block then
               Now_Ms := POSIX.Current_Monotonic_Ms;
               Rem_Ms := Remaining_Ms (Now_Ms, Deadline_Ms);
               if Rem_Ms = 0 then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
               POSIX.Poll_Single
                 (FD, True, False, Rem_Ms,
                  Readable, Writable, Hangup_Err, Timed_Out, Poll_OK);
               if not Poll_OK
                 or else (Hangup_Err and then not Readable
                          and then not Writable)
               then
                  Cleanup;
                  Net_Status := Transport_IO_Error;
                  return;
               elsif Timed_Out then
                  Cleanup;
                  Net_Status := Transport_Timeout;
                  return;
               end if;
            end if;
         end if;

         if not Would_Block then
            if EOF_Flag then
               HTTP_Client.Session.Feed_EOF (Exch, Proto_Status);
               if Proto_Status = Status_OK then
                  Resp_Head  := HTTP_Client.Session.Get_Response_Head (Exch);
                  Net_Status := Transport_OK;
               else
                  Net_Status := Transport_Protocol_Error;
               end if;
               Cleanup;
               return;
            elsif Got_Bytes > 0 then
               HTTP_Client.Session.Feed_Response
                 (Exch     => Exch,
                  Input    => Rx_Chunk (1 .. Got_Bytes),
                  Body_Buf => Resp_Body,
                  Body_Len => Resp_Body_Len,
                  Out_Buf  => Out_Buf,
                  Out_Len  => Out_Len,
                  Status   => Proto_Status);

               if Out_Len > 0 then
                  Write_All (Out_Buf, Out_Len, Net_Status);
                  if Net_Status /= Transport_OK then
                     Cleanup;
                     return;
                  end if;
               end if;

               if Proto_Status = Status_OK then
                  Resp_Head  := HTTP_Client.Session.Get_Response_Head (Exch);
                  Net_Status := Transport_OK;
                  Cleanup;
                  return;
               elsif Proto_Status /= Status_Need_More_Data then
                  Net_Status := Transport_Protocol_Error;
                  Cleanup;
                  return;
               end if;
            end if;
         end if;
      end loop;
   end Execute;

end HTTP_Client_Sync.Client;
