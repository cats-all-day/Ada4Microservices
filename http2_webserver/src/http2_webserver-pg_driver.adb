--  Implementation of HTTP2_Webserver.PG_Driver (SPARK_Mode => Off).

with Interfaces.C;
with PG_Wire.Codec;
with PG_Wire.Crypto;
with PG_Wire.Backend;
with PG_Wire.Frontend;
with PG_Pooler.Wire;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Logger;

package body HTTP2_Webserver.PG_Driver
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP2_Webserver.Config;
   use type PG_Wire.Types.Auth_Kind;
   use type PG_Wire.Types.Error_Kind;
   use type PG_Wire.Auth.SASL_Mechanism;
   use type PG_Wire.Backend.Backend_Message_Kind;
   use type PG_Wire.Session.Session_Phase;
   use type PG_Pooler.Types.Pool_Error;
   use type PG_Pooler.Types.Client_Action_Kind;
   use type PG_Pooler.Types.Client_State;
   use type PG_Pooler.Types.Backend_Action_Kind;
   use type PG_Pooler.Wire.Frontend_Message_Kind;
   use type POSIX.FD_Type;

   Reconnect_Backoff : constant Time_Span := Milliseconds (500);

   procedure Enqueue_Error_Reply
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String);

   procedure Enqueue_Success_Reply
     (Drv            : Driver_Access;
      Q_Idx          : Positive;
      In_Transaction : Boolean := False;
      Tx_Failed      : Boolean := False);

   procedure Append_Tx
     (B    : in out Backend_Slot;
      Data : PG_Wire.Types.Octet_Array;
      Len  : Natural;
      OK   : out Boolean);

   procedure Shift_Bytes
     (Buf   : in out PG_Wire.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural);

   procedure Flush_Backend_Tx
     (Drv   : Driver_Access;
      B_Idx : Positive);

   procedure Find_Backend_By_Server
     (Drv    : Driver_Access;
      Server : PG_Pooler.Types.Server_Id;
      Found  : out Boolean;
      B_Idx  : out Positive);

   procedure Find_Query_By_Client
     (Drv    : Driver_Access;
      Client : PG_Pooler.Types.Client_Id;
      Found  : out Boolean;
      Q_Idx  : out Positive);

   procedure Free_Query_Slot
     (Drv   : Driver_Access;
      Q_Idx : Positive);

   procedure Drop_Backend
     (Drv   : Driver_Access;
      B_Idx : Positive);

   procedure Start_Backend_Connect
     (Drv   : Driver_Access;
      B_Idx : Positive);

   procedure Send_Startup_Packet
     (Drv   : Driver_Access;
      B_Idx : Positive;
      OK    : out Boolean);

   procedure Pump_Client_Frames
     (Drv   : Driver_Access;
      Q_Idx : Positive);

   procedure Process_Auth_Frame
     (Drv     : Driver_Access;
      B_Idx   : Positive;
      Kind    : PG_Wire.Backend.Backend_Message_Kind;
      Payload : PG_Wire.Types.Octet_Array;
      OK      : out Boolean);

   procedure Process_Backend_Rx
     (Drv   : Driver_Access;
      B_Idx : Positive);

   procedure Enqueue_Error_Reply
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String)
   is
      N : constant Natural := Natural'Min (Code'Length, 32);
   begin
      if Drv.Reply_Count >= Max_Reply_Cap then
         return;
      end if;

      declare
         R : Completed_Reply renames Drv.Replies (Drv.Reply_Tail);
      begin
         R.HTTP_Conn      := HTTP_Conn;
         R.Stream_ID      := Stream_ID;
         R.Query_Tag      := Query_Tag;
         R.Head_Only      := Head_Only;
         R.Service_Error  := True;
         R.In_Transaction := False;
         R.Tx_Failed      := False;
         R.HTTP_Status    := Status;
         R.Error_Code     := [others => ' '];
         R.Error_Len      := N;
         for I in 0 .. N - 1 loop
            R.Error_Code (1 + I) := Code (Code'First + I);
         end loop;
         R.Resp_Len := 0;
      end;

      Drv.Reply_Tail := (if Drv.Reply_Tail = Max_Reply_Cap
                         then 1 else Drv.Reply_Tail + 1);
      Drv.Reply_Count := Drv.Reply_Count + 1;
   end Enqueue_Error_Reply;

   procedure Enqueue_Success_Reply
     (Drv            : Driver_Access;
      Q_Idx          : Positive;
      In_Transaction : Boolean := False;
      Tx_Failed      : Boolean := False)
   is
      Q : Query_Slot renames Drv.Queries (Q_Idx);
   begin
      if Q.Orphaned or else Drv.Reply_Count >= Max_Reply_Cap then
         return;
      end if;

      if Q.Resp_Overflow then
         Enqueue_Error_Reply
           (Drv, Q.HTTP_Conn, Q.Stream_ID, Q.Query_Tag, Q.Head_Only,
            HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_response_too_large");
         return;
      end if;

      Drv.Replies (Drv.Reply_Tail).HTTP_Conn      := Q.HTTP_Conn;
      Drv.Replies (Drv.Reply_Tail).Stream_ID      := Q.Stream_ID;
      Drv.Replies (Drv.Reply_Tail).Query_Tag      := Q.Query_Tag;
      Drv.Replies (Drv.Reply_Tail).Head_Only      := Q.Head_Only;
      Drv.Replies (Drv.Reply_Tail).Service_Error  := False;
      Drv.Replies (Drv.Reply_Tail).In_Transaction := In_Transaction;
      Drv.Replies (Drv.Reply_Tail).Tx_Failed      := Tx_Failed;
      Drv.Replies (Drv.Reply_Tail).HTTP_Status    :=
        HTTP2_Router.Types.Status_200_OK;
      Drv.Replies (Drv.Reply_Tail).Error_Len      := 0;
      Drv.Replies (Drv.Reply_Tail).Resp_Len       := Q.Resp_Len;
      if Q.Resp_Len > 0 then
         Drv.Replies (Drv.Reply_Tail).Resp_Buf (1 .. Q.Resp_Len) :=
           Q.Resp_Buf (1 .. Q.Resp_Len);
      end if;

      Drv.Reply_Tail := (if Drv.Reply_Tail = Max_Reply_Cap
                         then 1 else Drv.Reply_Tail + 1);
      Drv.Reply_Count := Drv.Reply_Count + 1;
   end Enqueue_Success_Reply;

   procedure Append_Tx
     (B    : in out Backend_Slot;
      Data : PG_Wire.Types.Octet_Array;
      Len  : Natural;
      OK   : out Boolean)
   is
   begin
      if Len = 0 then
         OK := True;
         return;
      end if;
      if Len > Max_PG_Buf - B.Tx_Len then
         OK := False;
         return;
      end if;
      for I in 0 .. Len - 1 loop
         B.Tx_Buf (B.Tx_Len + 1 + I) := Data (Data'First + I);
      end loop;
      B.Tx_Len := B.Tx_Len + Len;
      OK := True;
   end Append_Tx;

   procedure Shift_Bytes
     (Buf   : in out PG_Wire.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
   is
      Rem_Len : Natural;
   begin
      if Count = 0 then
         return;
      end if;
      if Count >= Len then
         Len := 0;
         return;
      end if;
      Rem_Len := Len - Count;
      for I in 1 .. Rem_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := Rem_Len;
   end Shift_Bytes;

   procedure Flush_Backend_Tx
     (Drv   : Driver_Access;
      B_Idx : Positive)
   is
      B       : Backend_Slot renames Drv.Backends (B_Idx);
      Written : Natural;
      WBlock  : Boolean;
      OK      : Boolean;
   begin
      while B.FD /= POSIX.Invalid_FD and then B.Tx_Len > 0 loop
         POSIX.Write_PG_Non_Blocking
           (B.FD, B.Tx_Buf, B.Tx_Len, Written, WBlock, OK);
         if not OK then
            Drop_Backend (Drv, B_Idx);
            return;
         end if;
         exit when WBlock or else Written = 0;
         Shift_Bytes (B.Tx_Buf, B.Tx_Len, Written);
      end loop;
   end Flush_Backend_Tx;

   procedure Find_Backend_By_Server
     (Drv    : Driver_Access;
      Server : PG_Pooler.Types.Server_Id;
      Found  : out Boolean;
      B_Idx  : out Positive)
   is
   begin
      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Backends (I).Registered
           and then Drv.Backends (I).Pool_Server = Server
         then
            Found := True;
            B_Idx := I;
            return;
         end if;
      end loop;
      Found := False;
      B_Idx := 1;
   end Find_Backend_By_Server;

   procedure Find_Query_By_Client
     (Drv    : Driver_Access;
      Client : PG_Pooler.Types.Client_Id;
      Found  : out Boolean;
      Q_Idx  : out Positive)
   is
   begin
      for I in 1 .. Max_PG_Clients loop
         if Drv.Queries (I).Active
           and then Drv.Queries (I).Registered
           and then Drv.Queries (I).PG_Client = Client
         then
            Found := True;
            Q_Idx := I;
            return;
         end if;
      end loop;
      Found := False;
      Q_Idx := 1;
   end Find_Query_By_Client;

   procedure Free_Query_Slot
     (Drv   : Driver_Access;
      Q_Idx : Positive)
   is
      Q       : Query_Slot renames Drv.Queries (Q_Idx);
      Tainted : Boolean;
      S_Id    : PG_Pooler.Types.Server_Id;
      B_Found : Boolean;
      B_Idx   : Positive;
   begin
      if Q.Registered then
         PG_Pooler.Pool.Disconnect_Client
           (Drv.Pool, Q.PG_Client, Tainted, S_Id);
         Q.Registered := False;
         if Tainted then
            Find_Backend_By_Server (Drv, S_Id, B_Found, B_Idx);
            if B_Found then
               Drop_Backend (Drv, B_Idx);
            end if;
         end if;
      end if;
      Q.Active        := False;
      Q.Orphaned      := False;
      Q.In_Tx         := False;
      Q.Waiting_Reply := False;
      Q.Req_Len       := 0;
      Q.Req_Offset    := 0;
      Q.Resp_Len      := 0;
      Q.Resp_Overflow := False;
   end Free_Query_Slot;

   procedure Drop_Backend
     (Drv   : Driver_Access;
      B_Idx : Positive)
   is
      B       : Backend_Slot renames Drv.Backends (B_Idx);
      Prev_St : constant Backend_Slot_State := B.State;
      Has_C   : Boolean;
      C_Id    : PG_Pooler.Types.Client_Id;
      Q_Found : Boolean;
      Q_Idx   : Positive;
   begin
      if not Drv.Shutting_Down
        and then Prev_St in Slot_Authenticating | Slot_Ready
      then
         Logger.Log_Event
           (Logger.Severity_ERROR, "pg_backend_disconnected",
            "PostgreSQL backend slot disconnected; scheduling reconnect");
      end if;

      POSIX.Close_FD (B.FD);
      if B.Registered then
         PG_Pooler.Pool.Disconnect_Server
           (Drv.Pool, B.Pool_Server, Has_C, C_Id);
         B.Registered := False;
         if Has_C then
            Find_Query_By_Client (Drv, C_Id, Q_Found, Q_Idx);
            if Q_Found then
               if not Drv.Queries (Q_Idx).Orphaned then
                  Enqueue_Error_Reply
                    (Drv,
                     Drv.Queries (Q_Idx).HTTP_Conn,
                     Drv.Queries (Q_Idx).Stream_ID,
                     Drv.Queries (Q_Idx).Query_Tag,
                     Drv.Queries (Q_Idx).Head_Only,
                     HTTP2_Router.Types.Status_503_Service_Unavailable,
                     "db_backend_disconnected");
               end if;
               Free_Query_Slot (Drv, Q_Idx);
            end if;
         end if;
      end if;

      B.State        := Slot_Disconnected;
      B.Rx_Len       := 0;
      B.Tx_Len       := 0;
      B.Reconnect_At := Clock + Reconnect_Backoff;
   end Drop_Backend;

   procedure Send_Startup_Packet
     (Drv   : Driver_Access;
      B_Idx : Positive;
      OK    : out Boolean)
   is
      B      : Backend_Slot renames Drv.Backends (B_Idx);
      Pkt    : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      Last   : PG_Wire.Types.Byte_Count;
      W_Stat : PG_Wire.Types.Wire_Status;
      App_OK : Boolean;
   begin
      OK := False;
      PG_Wire.Session.Initialize (B.Wire_Sess);
      PG_Wire.Session.Send_Simple_Startup
        (State            => B.Wire_Sess,
         User             => PG_Wire.Types.From_String
                               (To_String (Drv.Cfg.PG_User)),
         Database         => PG_Wire.Types.From_String
                               (To_String (Drv.Cfg.PG_Database)),
         Application_Name => PG_Wire.Types.From_String ("ada4microservices"),
         Output           => Pkt,
         Last             => Last,
         Status           => W_Stat,
         Version          => PG_Wire.Types.Protocol_Version_3_2);
      if not PG_Wire.Types.Is_OK (W_Stat) then
         return;
      end if;

      Append_Tx (B, Pkt, Last, App_OK);
      if not App_OK then
         return;
      end if;

      B.State := Slot_Authenticating;
      OK      := True;
      Flush_Backend_Tx (Drv, B_Idx);
   end Send_Startup_Packet;

   procedure Start_Backend_Connect
     (Drv   : Driver_Access;
      B_Idx : Positive)
   is
      B           : Backend_Slot renames Drv.Backends (B_Idx);
      In_Progress : Boolean;
      OK          : Boolean;
      Sock_Path   : Config_String;
      Path_OK     : Boolean;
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
            B.Reconnect_At := Clock + Reconnect_Backoff;
            return;
         end if;
         POSIX.Connect_Unix_Non_Blocking
           (To_String (Sock_Path), B.FD, In_Progress, OK);
      else
         POSIX.Connect_TCP_Non_Blocking
           (To_String (Drv.Cfg.PG_Host), Drv.Cfg.PG_Port,
            B.FD, In_Progress, OK);
      end if;

      if not OK then
         Logger.Log_Event
           (Logger.Severity_WARNING, "pg_connect_retry",
            "PostgreSQL backend connect failed; retrying");
         B.Reconnect_At := Clock + Reconnect_Backoff;
         return;
      end if;

      B.Rx_Len := 0;
      B.Tx_Len := 0;
      if In_Progress then
         B.State := Slot_Connecting;
      else
         Send_Startup_Packet (Drv, B_Idx, OK);
         if not OK then
            Drop_Backend (Drv, B_Idx);
         end if;
      end if;
   end Start_Backend_Connect;

   procedure Pump_Client_Frames
     (Drv   : Driver_Access;
      Q_Idx : Positive)
   is
      Q       : Query_Slot renames Drv.Queries (Q_Idx);
      Kind    : PG_Pooler.Wire.Frontend_Message_Kind;
      Hdr     : PG_Wire.Codec.Message_Header;
      W_Stat  : PG_Wire.Types.Wire_Status;
      Res     : PG_Pooler.Types.Client_Step_Result;
      B_Found : Boolean;
      B_Idx   : Positive;
      App_OK  : Boolean;
   begin
      while Q.Active
        and then Q.Registered
        and then Q.Req_Offset < Q.Req_Len
      loop
         declare
            Frame_Start : constant Positive := Q.Req_Offset + 1;
         begin
            PG_Pooler.Wire.Inspect_Frontend_Frame
              (Q.Req_Buf (Frame_Start .. Q.Req_Len), Kind, Hdr, W_Stat);
            if not PG_Wire.Types.Is_OK (W_Stat)
              or else Kind = PG_Pooler.Wire.FMsg_Unknown
            then
               if not Q.Orphaned then
                  Enqueue_Error_Reply
                    (Drv, Q.HTTP_Conn, Q.Stream_ID, Q.Query_Tag, Q.Head_Only,
                     HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_frame_invalid");
               end if;
               Free_Query_Slot (Drv, Q_Idx);
               return;
            end if;

            declare
               Frame_End : constant Positive :=
                 Frame_Start + Hdr.Total_Size - 1;
            begin
               PG_Pooler.Pool.On_Client_Frame
                 (Drv.Pool, Q.PG_Client,
                  Q.Req_Buf (Frame_Start .. Frame_End), Res);

               case Res.Action is
                  when PG_Pooler.Types.Client_Act_Forward_To_Server =>
                     Find_Backend_By_Server
                       (Drv, Res.Target_Server, B_Found, B_Idx);
                     if not B_Found then
                        if not Q.Orphaned then
                           Enqueue_Error_Reply
                             (Drv, Q.HTTP_Conn, Q.Stream_ID,
                              Q.Query_Tag, Q.Head_Only,
                              HTTP2_Router.Types
                                .Status_503_Service_Unavailable,
                              "db_backend_missing");
                        end if;
                        Free_Query_Slot (Drv, Q_Idx);
                        return;
                     end if;
                     Append_Tx
                       (Drv.Backends (B_Idx),
                        Q.Req_Buf (Frame_Start .. Frame_End),
                        Hdr.Total_Size, App_OK);
                     if not App_OK then
                        Drop_Backend (Drv, B_Idx);
                        return;
                     end if;
                     Q.Req_Offset := Q.Req_Offset + Res.Consumed;
                     Flush_Backend_Tx (Drv, B_Idx);

                  when PG_Pooler.Types.Client_Act_Queued =>
                     return;

                  when PG_Pooler.Types.Client_Act_Queue_Full =>
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "pg_pool_error",
                        "PostgreSQL pool wait queue full");
                     if not Q.Orphaned then
                        Enqueue_Error_Reply
                          (Drv, Q.HTTP_Conn, Q.Stream_ID,
                           Q.Query_Tag, Q.Head_Only,
                           HTTP2_Router.Types.Status_503_Service_Unavailable,
                           "db_pool_busy");
                     end if;
                     Free_Query_Slot (Drv, Q_Idx);
                     return;

                  when PG_Pooler.Types.Client_Act_Close_Client
                     | PG_Pooler.Types.Client_Act_Close_Both
                     | PG_Pooler.Types.Client_Act_None =>
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "pg_pool_error",
                        "PostgreSQL pool rejected client frame");
                     if not Q.Orphaned then
                        Enqueue_Error_Reply
                          (Drv, Q.HTTP_Conn, Q.Stream_ID,
                           Q.Query_Tag, Q.Head_Only,
                           HTTP2_Router.Types.Status_503_Service_Unavailable,
                           "db_pool_error");
                     end if;
                     Free_Query_Slot (Drv, Q_Idx);
                     return;
               end case;
            end;
         end;
      end loop;
   end Pump_Client_Frames;

   procedure Process_Auth_Frame
     (Drv     : Driver_Access;
      B_Idx   : Positive;
      Kind    : PG_Wire.Backend.Backend_Message_Kind;
      Payload : PG_Wire.Types.Octet_Array;
      OK      : out Boolean)
   is
      B      : Backend_Slot renames Drv.Backends (B_Idx);
      W_Stat : PG_Wire.Types.Wire_Status;
      Out_P  : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      Last   : PG_Wire.Types.Byte_Count;
      App_OK : Boolean;
      Auth_M : PG_Wire.Backend.Auth_Message;
      Pass   : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String (To_String (Drv.Cfg.PG_Password));
      User   : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String (To_String (Drv.Cfg.PG_User));
   begin
      OK := False;

      if Kind = PG_Wire.Backend.Msg_Authentication then
         PG_Wire.Backend.Decode_Authentication (Payload, Auth_M, W_Stat);
         if not PG_Wire.Types.Is_OK (W_Stat) then
            return;
         end if;
      end if;

      PG_Wire.Session.On_Backend_Message (B.Wire_Sess, Kind, Payload, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat) then
         return;
      end if;

      if B.Wire_Sess.Phase = PG_Wire.Session.Phase_Failed then
         return;
      end if;

      if Kind = PG_Wire.Backend.Msg_Authentication then
         case Auth_M.Kind is
            when PG_Wire.Types.Auth_Ok =>
               null;

            when PG_Wire.Types.Auth_Cleartext_Password =>
               PG_Wire.Session.Send_Password
                 (B.Wire_Sess, Pass, Out_P, Last, W_Stat);
               if not PG_Wire.Types.Is_OK (W_Stat) then
                  return;
               end if;
               Append_Tx (B, Out_P, Last, App_OK);
               if not App_OK then
                  return;
               end if;

            when PG_Wire.Types.Auth_MD5_Password =>
               declare
                  MD5_Out : PG_Wire.Types.Octet_Array (1 .. 35);
               begin
                  pragma Assert
                    (PG_Wire.Types.UInt64 (User'Length)
                     + PG_Wire.Types.UInt64 (Pass'Length) <=
                     PG_Wire.Crypto.Max_Hash_Bytes - 64);
                  PG_Wire.Auth.Compute_MD5_Password
                    (User, Pass, Auth_M.MD5_Salt, MD5_Out);
                  PG_Wire.Session.Send_Password
                    (B.Wire_Sess, MD5_Out, Out_P, Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Append_Tx (B, Out_P, Last, App_OK);
                  if not App_OK then
                     return;
                  end if;
               end;

            when PG_Wire.Types.Auth_SASL =>
               declare
                  Mech      : constant PG_Wire.Auth.SASL_Mechanism :=
                    PG_Wire.Auth.Select_SASL_Mechanism
                      (Payload, Auth_M.SASL_Mechs_Offset,
                       Allow_Channel_Binding => False,
                       Allow_OAUTHBEARER     => False);
                  Raw_Nonce : PG_Wire.Types.Octet_Array (1 .. 18);
                  Msg_Buf   : PG_Wire.Types.Octet_Array (1 .. 512) :=
                    [others => 0];
                  Msg_Last  : PG_Wire.Types.Byte_Count;
                  Rand_OK   : Boolean;
               begin
                  if Mech /= PG_Wire.Auth.Mech_SCRAM_SHA_256 then
                     return;
                  end if;
                  POSIX.Read_Random_Bytes (Raw_Nonce, Rand_OK);
                  if not Rand_OK then
                     return;
                  end if;
                  PG_Wire.Auth.SCRAM_Client_First
                    (B.SCRAM, PG_Wire.Auth.CB_None, Raw_Nonce,
                     Msg_Buf, Msg_Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  PG_Wire.Session.Send_SASL_Initial
                    (B.Wire_Sess,
                     PG_Wire.Auth.Mechanism_Name (Mech),
                     Msg_Buf (1 .. Msg_Last),
                     Has_Initial_Data => True,
                     Output           => Out_P,
                     Last             => Last,
                     Status           => W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Append_Tx (B, Out_P, Last, App_OK);
                  if not App_OK then
                     return;
                  end if;
               end;

            when PG_Wire.Types.Auth_SASL_Continue =>
               declare
                  Msg_Buf  : PG_Wire.Types.Octet_Array (1 .. 512) :=
                    [others => 0];
                  Msg_Last : PG_Wire.Types.Byte_Count;
                  Empty_CB : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
                    [others => 0];
               begin
                  if Auth_M.Data.Length = 0 then
                     return;
                  end if;
                  PG_Wire.Auth.SCRAM_Process_Server_First
                    (B.SCRAM,
                     Payload (Auth_M.Data.First ..
                              Auth_M.Data.First + Auth_M.Data.Length - 1),
                     Pass, Empty_CB, Msg_Buf, Msg_Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  PG_Wire.Session.Send_SASL_Response
                    (B.Wire_Sess, Msg_Buf (1 .. Msg_Last),
                     Out_P, Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Append_Tx (B, Out_P, Last, App_OK);
                  if not App_OK then
                     return;
                  end if;
               end;

            when PG_Wire.Types.Auth_SASL_Final =>
               if Auth_M.Data.Length = 0 then
                  return;
               end if;
               PG_Wire.Auth.SCRAM_Verify_Server_Final
                 (B.SCRAM,
                  Payload (Auth_M.Data.First ..
                           Auth_M.Data.First + Auth_M.Data.Length - 1),
                  W_Stat);
               if not PG_Wire.Types.Is_OK (W_Stat) then
                  return;
               end if;

            when others =>
               return;
         end case;
      end if;

      if B.Wire_Sess.Phase = PG_Wire.Session.Phase_Ready then
         declare
            Key     : PG_Wire.Types.Cancel_Key;
            Ver     : PG_Wire.Types.Protocol_Version :=
              B.Wire_Sess.Negotiated_Version;
            S_Id    : PG_Pooler.Types.Server_Id;
            Wakeup  : PG_Pooler.Types.Wakeup_Result;
            P_Err   : PG_Pooler.Types.Pool_Error;
            Q_Found : Boolean;
            Q_Idx   : Positive;
         begin
            if B.Wire_Sess.Has_Backend_Key then
               Key := B.Wire_Sess.Backend_Key;
            else
               Ver := PG_Wire.Types.Protocol_Version_3_0;
               Key :=
                 (Backend_PID => PG_Wire.Types.Int32 (B_Idx),
                  Key_Length  => 4,
                  Key_Bytes   => [1 => PG_Wire.Types.Octet (B_Idx), 2 => 1,
                                  3 => 2, 4 => 3, others => 0]);
            end if;

            PG_Pooler.Pool.Register_Server
              (Drv.Pool, Ver, Key, S_Id, Wakeup, P_Err);
            if P_Err /= PG_Pooler.Types.Pool_OK then
               return;
            end if;

            B.Pool_Server := S_Id;
            B.Registered  := True;
            B.State       := Slot_Ready;

            if Wakeup.Has_Woken_Client then
               Find_Query_By_Client (Drv, Wakeup.Woken_Client, Q_Found, Q_Idx);
               if Q_Found then
                  Pump_Client_Frames (Drv, Q_Idx);
               end if;
            end if;
         end;
      end if;

      OK := True;
      Flush_Backend_Tx (Drv, B_Idx);
   end Process_Auth_Frame;

   procedure Process_Backend_Rx
     (Drv   : Driver_Access;
      B_Idx : Positive)
   is
      B       : Backend_Slot renames Drv.Backends (B_Idx);
      Kind    : PG_Wire.Backend.Backend_Message_Kind;
      Hdr     : PG_Wire.Codec.Message_Header;
      W_Stat  : PG_Wire.Types.Wire_Status;
      Res     : PG_Pooler.Types.Backend_Step_Result;
      Auth_OK : Boolean;
      Q_Found : Boolean;
      Q_Idx   : Positive;
   begin
      while B.FD /= POSIX.Invalid_FD and then B.Rx_Len >= 5 loop
         PG_Pooler.Wire.Inspect_Backend_Frame
           (B.Rx_Buf (1 .. B.Rx_Len), Kind, Hdr, W_Stat);
         if not PG_Wire.Types.Is_OK (W_Stat) then
            exit when W_Stat.Error = PG_Wire.Types.Need_More_Data;
            Drop_Backend (Drv, B_Idx);
            return;
         end if;

         declare
            Frame_Len : constant Positive := Hdr.Total_Size;
            Pay_First : constant Positive := 6;
            Pay_Last  : constant Natural  := 5 + Hdr.Payload_Length;
         begin
            if B.State = Slot_Authenticating then
               Process_Auth_Frame
                 (Drv, B_Idx, Kind, B.Rx_Buf (Pay_First .. Pay_Last), Auth_OK);
               if not Auth_OK then
                  Logger.Log_Event
                    (Logger.Severity_ERROR, "pg_auth_failed",
                     "PostgreSQL backend authentication failed");
                  Drop_Backend (Drv, B_Idx);
                  return;
               end if;
            elsif B.State = Slot_Ready and then B.Registered then
               PG_Pooler.Pool.On_Backend_Frame
                 (Drv.Pool, B.Pool_Server, B.Rx_Buf (1 .. Frame_Len), Res);

               if Res.Has_Target_Client then
                  Find_Query_By_Client
                    (Drv, Res.Target_Client, Q_Found, Q_Idx);
                  if Q_Found then
                     declare
                        Q : Query_Slot renames Drv.Queries (Q_Idx);
                     begin
                        if Frame_Len <= Max_DB_Resp_Bytes - Q.Resp_Len then
                           Q.Resp_Buf
                             (Q.Resp_Len + 1 .. Q.Resp_Len + Frame_Len) :=
                             B.Rx_Buf (1 .. Frame_Len);
                           Q.Resp_Len := Q.Resp_Len + Frame_Len;
                        else
                           Q.Resp_Overflow := True;
                        end if;
                     end;
                  end if;
               end if;

               case Res.Action is
                  when PG_Pooler.Types.Backend_Act_Forward_And_Release =>
                     if Res.Has_Target_Client then
                        Find_Query_By_Client
                          (Drv, Res.Target_Client, Q_Found, Q_Idx);
                        if Q_Found then
                           Enqueue_Success_Reply (Drv, Q_Idx);
                           Free_Query_Slot (Drv, Q_Idx);
                        end if;
                     end if;
                     if Res.Has_Woken_Client then
                        Find_Query_By_Client
                          (Drv, Res.Woken_Client, Q_Found, Q_Idx);
                        if Q_Found then
                           Pump_Client_Frames (Drv, Q_Idx);
                        end if;
                     end if;

                  when PG_Pooler.Types.Backend_Act_Forward_And_Taint
                     | PG_Pooler.Types.Backend_Act_Taint_Server =>
                     Logger.Log_Event
                       (Logger.Severity_ERROR, "pg_pool_error",
                        "PostgreSQL backend tainted; recycling connection");
                     if Res.Has_Target_Client then
                        Find_Query_By_Client
                          (Drv, Res.Target_Client, Q_Found, Q_Idx);
                        if Q_Found then
                           if not Drv.Queries (Q_Idx).Orphaned then
                              Enqueue_Error_Reply
                                (Drv,
                                 Drv.Queries (Q_Idx).HTTP_Conn,
                                 Drv.Queries (Q_Idx).Stream_ID,
                                 Drv.Queries (Q_Idx).Query_Tag,
                                 Drv.Queries (Q_Idx).Head_Only,
                                 HTTP2_Router.Types
                                   .Status_503_Service_Unavailable,
                                 "db_server_tainted");
                           end if;
                           Free_Query_Slot (Drv, Q_Idx);
                        end if;
                     end if;
                     Drop_Backend (Drv, B_Idx);
                     return;

                  when PG_Pooler.Types.Backend_Act_Forward_To_Client =>
                     if Kind = PG_Wire.Backend.Msg_Ready_For_Query
                       and then Res.Has_Target_Client
                     then
                        Find_Query_By_Client
                          (Drv, Res.Target_Client, Q_Found, Q_Idx);
                        if Q_Found
                          and then Drv.Queries (Q_Idx).In_Tx
                          and then Drv.Queries (Q_Idx).Waiting_Reply
                        then
                           declare
                              Tx_B : constant PG_Wire.Types.Octet :=
                                (if Pay_First <= Pay_Last then
                                   B.Rx_Buf (Pay_First)
                                 else Character'Pos ('T'));
                              Failed_Tx : constant Boolean :=
                                (Tx_B = Character'Pos ('E'));
                           begin
                              Enqueue_Success_Reply
                                (Drv, Q_Idx,
                                 In_Transaction => True,
                                 Tx_Failed      => Failed_Tx);
                              Drv.Queries (Q_Idx).Resp_Len      := 0;
                              Drv.Queries (Q_Idx).Resp_Overflow := False;
                              Drv.Queries (Q_Idx).Waiting_Reply := False;
                           end;
                        end if;
                     end if;

                  when PG_Pooler.Types.Backend_Act_None
                     | PG_Pooler.Types.Backend_Act_Consume =>
                     null;
               end case;
            end if;

            Shift_Bytes (B.Rx_Buf, B.Rx_Len, Frame_Len);
         end;
      end loop;
   end Process_Backend_Rx;

   procedure Initialize
     (Drv : out Driver_Access;
      Cfg : Runtime_Config)
   is
      Pool_Cfg : constant PG_Pooler.Types.Pool_Config :=
        (Client_Cap => Max_PG_Clients,
         Server_Cap => Cfg.PG_Pool_Size,
         Queue_Cap  => Max_PG_Clients);
   begin
      Drv := new Driver_State;
      Drv.Cfg     := Cfg;
      Drv.Enabled := (Cfg.PG_Mode /= PG_Disabled);
      PG_Pooler.Pool.Initialize (Drv.Pool, Pool_Cfg);

      if Drv.Enabled then
         for I in 1 .. Cfg.PG_Pool_Size loop
            Start_Backend_Connect (Drv, I);
         end loop;
      end if;
   end Initialize;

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
      return App.Compute_Readiness
        (Shutting_Down => Shutting_Down,
         PG_Enabled    => Drv.Enabled,
         Pool          => Drv.Pool,
         Active_HTTP   => Active_HTTP,
         Max_HTTP      => Max_HTTP);
   end Readiness;

   function In_Flight_Count (Drv : Driver_Access) return Natural is
      Cnt : Natural := 0;
   begin
      for I in 1 .. Max_PG_Clients loop
         if Drv.Queries (I).Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt + Drv.Reply_Count;
   end In_Flight_Count;

   procedure Submit_Query
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean)
   is
      Q_Idx : Natural := 0;
      Key   : PG_Wire.Types.Cancel_Key;
      C_Id  : PG_Pooler.Types.Client_Id;
      P_Err : PG_Pooler.Types.Pool_Error;
   begin
      Accepted := False;
      if not Drv.Enabled
        or else PG_Pooler.Pool.Active_Server_Count (Drv.Pool) = 0
        or else Req_Len = 0
        or else Req_Len > Max_DB_Query_Bytes
      then
         return;
      end if;

      for I in 1 .. Max_PG_Clients loop
         if not Drv.Queries (I).Active then
            Q_Idx := I;
            exit;
         end if;
      end loop;
      if Q_Idx = 0 then
         return;
      end if;

      Key :=
        (Backend_PID => PG_Wire.Types.Int32 (Q_Idx),
         Key_Length  => 4,
         Key_Bytes   => [1 => PG_Wire.Types.Octet (Q_Idx), 2 => 16#A5#,
                         3 => 16#5A#, 4 => 1, others => 0]);
      PG_Pooler.Pool.Register_Client
        (Drv.Pool, PG_Wire.Types.Protocol_Version_3_0, Key, C_Id, P_Err);
      if P_Err /= PG_Pooler.Types.Pool_OK then
         return;
      end if;

      Drv.Queries (Q_Idx).Active        := True;
      Drv.Queries (Q_Idx).Orphaned      := False;
      Drv.Queries (Q_Idx).Registered    := True;
      Drv.Queries (Q_Idx).In_Tx         := False;
      Drv.Queries (Q_Idx).Waiting_Reply := True;
      Drv.Queries (Q_Idx).PG_Client     := C_Id;
      Drv.Queries (Q_Idx).HTTP_Conn     := HTTP_Conn;
      Drv.Queries (Q_Idx).Stream_ID     := Stream_ID;
      Drv.Queries (Q_Idx).Query_Tag     := Query_Tag;
      Drv.Queries (Q_Idx).Head_Only     := Head_Only;
      Drv.Queries (Q_Idx).Req_Buf (1 .. Req_Len) :=
        Wire_Req (Wire_Req'First .. Wire_Req'First + Req_Len - 1);
      Drv.Queries (Q_Idx).Req_Len       := Req_Len;
      Drv.Queries (Q_Idx).Req_Offset    := 0;
      Drv.Queries (Q_Idx).Resp_Len      := 0;
      Drv.Queries (Q_Idx).Resp_Overflow := False;

      Accepted := True;
      Pump_Client_Frames (Drv, Q_Idx);
   end Submit_Query;

   procedure Find_Tx_Slot
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : out Boolean;
      Q_Idx     : out Positive);

   procedure Find_Tx_Slot
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : out Boolean;
      Q_Idx     : out Positive)
   is
      use type HTTP2.Types.Stream_ID;
   begin
      for I in 1 .. Max_PG_Clients loop
         if Drv.Queries (I).Active
           and then Drv.Queries (I).In_Tx
           and then not Drv.Queries (I).Orphaned
           and then Drv.Queries (I).HTTP_Conn = HTTP_Conn
           and then Drv.Queries (I).Stream_ID = Stream_ID
         then
            Found := True;
            Q_Idx := I;
            return;
         end if;
      end loop;
      Found := False;
      Q_Idx := 1;
   end Find_Tx_Slot;

   procedure Submit_Tx_Begin
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean)
   is
      Existing : Boolean;
      Dummy    : Positive;
      Q_Idx    : Natural := 0;
      Key      : PG_Wire.Types.Cancel_Key;
      C_Id     : PG_Pooler.Types.Client_Id;
      P_Err    : PG_Pooler.Types.Pool_Error;
      Begin_B  : PG_Wire.Types.Octet_Array (1 .. 32) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      W_Stat   : PG_Wire.Types.Wire_Status;
   begin
      Accepted := False;
      if not Drv.Enabled
        or else PG_Pooler.Pool.Active_Server_Count (Drv.Pool) = 0
      then
         return;
      end if;

      Find_Tx_Slot (Drv, HTTP_Conn, Stream_ID, Existing, Dummy);
      if Existing then
         return;
      end if;

      PG_Wire.Frontend.Encode_Query
        (PG_Wire.Types.From_String ("BEGIN"), Begin_B, Last, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat) or else Last = 0 then
         return;
      end if;

      for I in 1 .. Max_PG_Clients loop
         if not Drv.Queries (I).Active then
            Q_Idx := I;
            exit;
         end if;
      end loop;
      if Q_Idx = 0 then
         return;
      end if;

      Key :=
        (Backend_PID => PG_Wire.Types.Int32 (Q_Idx),
         Key_Length  => 4,
         Key_Bytes   => [1 => PG_Wire.Types.Octet (Q_Idx), 2 => 16#A5#,
                         3 => 16#5A#, 4 => 2, others => 0]);
      PG_Pooler.Pool.Register_Client
        (Drv.Pool, PG_Wire.Types.Protocol_Version_3_0, Key, C_Id, P_Err);
      if P_Err /= PG_Pooler.Types.Pool_OK then
         return;
      end if;

      Drv.Queries (Q_Idx).Active        := True;
      Drv.Queries (Q_Idx).Orphaned      := False;
      Drv.Queries (Q_Idx).Registered    := True;
      Drv.Queries (Q_Idx).In_Tx         := True;
      Drv.Queries (Q_Idx).Waiting_Reply := True;
      Drv.Queries (Q_Idx).PG_Client     := C_Id;
      Drv.Queries (Q_Idx).HTTP_Conn     := HTTP_Conn;
      Drv.Queries (Q_Idx).Stream_ID     := Stream_ID;
      Drv.Queries (Q_Idx).Query_Tag     := Query_Tag;
      Drv.Queries (Q_Idx).Head_Only     := Head_Only;
      Drv.Queries (Q_Idx).Req_Buf (1 .. Last) := Begin_B (1 .. Last);
      Drv.Queries (Q_Idx).Req_Len       := Last;
      Drv.Queries (Q_Idx).Req_Offset    := 0;
      Drv.Queries (Q_Idx).Resp_Len      := 0;
      Drv.Queries (Q_Idx).Resp_Overflow := False;

      Accepted := True;
      Pump_Client_Frames (Drv, Q_Idx);
   end Submit_Tx_Begin;

   procedure Submit_Tx_Query
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean)
   is
      Found : Boolean;
      Q_Idx : Positive;
   begin
      Accepted := False;
      if not Drv.Enabled
        or else Req_Len = 0
        or else Req_Len > Max_DB_Query_Bytes
      then
         return;
      end if;

      Find_Tx_Slot (Drv, HTTP_Conn, Stream_ID, Found, Q_Idx);
      if not Found or else Drv.Queries (Q_Idx).Waiting_Reply then
         return;
      end if;

      Drv.Queries (Q_Idx).Query_Tag     := Query_Tag;
      Drv.Queries (Q_Idx).Head_Only     := Head_Only;
      Drv.Queries (Q_Idx).Req_Buf (1 .. Req_Len) :=
        Wire_Req (Wire_Req'First .. Wire_Req'First + Req_Len - 1);
      Drv.Queries (Q_Idx).Req_Len       := Req_Len;
      Drv.Queries (Q_Idx).Req_Offset    := 0;
      Drv.Queries (Q_Idx).Resp_Len      := 0;
      Drv.Queries (Q_Idx).Resp_Overflow := False;
      Drv.Queries (Q_Idx).Waiting_Reply := True;

      Accepted := True;
      Pump_Client_Frames (Drv, Q_Idx);
   end Submit_Tx_Query;

   procedure Submit_Tx_Control
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      SQL_Cmd   : String;
      Accepted  : out Boolean);

   procedure Submit_Tx_Control
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      SQL_Cmd   : String;
      Accepted  : out Boolean)
   is
      Cmd_Buf : PG_Wire.Types.Octet_Array (1 .. 32) := [others => 0];
      Last    : PG_Wire.Types.Byte_Count;
      W_Stat  : PG_Wire.Types.Wire_Status;
   begin
      Accepted := False;
      PG_Wire.Frontend.Encode_Query
        (PG_Wire.Types.From_String (SQL_Cmd), Cmd_Buf, Last, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat) or else Last = 0 then
         return;
      end if;
      Submit_Tx_Query
        (Drv, HTTP_Conn, Stream_ID, Query_Tag, Head_Only,
         Cmd_Buf, Last, Accepted);
   end Submit_Tx_Control;

   procedure Submit_Tx_Commit
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean)
   is
   begin
      Submit_Tx_Control
        (Drv, HTTP_Conn, Stream_ID, Query_Tag, Head_Only, "COMMIT", Accepted);
   end Submit_Tx_Commit;

   procedure Submit_Tx_Rollback
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean)
   is
   begin
      Submit_Tx_Control
        (Drv, HTTP_Conn, Stream_ID, Query_Tag, Head_Only,
         "ROLLBACK", Accepted);
   end Submit_Tx_Rollback;

   procedure Abort_Tx_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID)
   is
      Found : Boolean;
      Q_Idx : Positive;
   begin
      if Drv = null or else not Drv.Enabled then
         return;
      end if;
      Find_Tx_Slot (Drv, HTTP_Conn, Stream_ID, Found, Q_Idx);
      if Found then
         Free_Query_Slot (Drv, Q_Idx);
      end if;
   end Abort_Tx_For_Stream;

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive)
   is
   begin
      for I in 1 .. Max_PG_Clients loop
         if Drv.Queries (I).Active
           and then Drv.Queries (I).HTTP_Conn = HTTP_Conn
         then
            if Drv.Queries (I).Registered
              and then PG_Pooler.Pool.Client_Status
                         (Drv.Pool, Drv.Queries (I).PG_Client) =
                       PG_Pooler.Types.Client_Assigned
            then
               --  Let the in-flight query finish cleanly without tainting
               --  the healthy backend connection.
               Drv.Queries (I).Orphaned := True;
            else
               Free_Query_Slot (Drv, I);
            end if;
         end if;
      end loop;
   end Cancel_For_HTTP_Connection;

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply)
   is
   begin
      if Drv.Reply_Count = 0 then
         Found := False;
         return;
      end if;

      Reply := Drv.Replies (Drv.Reply_Head);
      Drv.Reply_Head := (if Drv.Reply_Head = Max_Reply_Cap
                         then 1 else Drv.Reply_Head + 1);
      Drv.Reply_Count := Drv.Reply_Count - 1;
      Found := True;
   end Take_Completed_Reply;

   procedure Peek_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply_Access)
   is
   begin
      if Drv = null or else Drv.Reply_Count = 0 then
         Found := False;
         Reply := null;
         return;
      end if;
      Reply := Drv.Replies (Drv.Reply_Head)'Access;
      Found := True;
   end Peek_Completed_Reply;

   procedure Consume_Completed_Reply (Drv : Driver_Access) is
   begin
      if Drv = null or else Drv.Reply_Count = 0 then
         return;
      end if;
      Drv.Reply_Head := (if Drv.Reply_Head = Max_Reply_Cap
                         then 1 else Drv.Reply_Head + 1);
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
      if not Drv.Enabled then
         return;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Backends (I).FD /= POSIX.Invalid_FD
           and then Count < FDs'Length
         then
            if Drv.Backends (I).State = Slot_Connecting then
               Mask := POSIX.POLLOUT;
            elsif Drv.Backends (I).Tx_Len > 0 then
               Mask := short (Unsigned_16 (POSIX.POLLIN)
                              or Unsigned_16 (POSIX.POLLOUT));
            else
               Mask := POSIX.POLLIN;
            end if;

            Count := Count + 1;
            FDs (FDs'First + Count - 1) :=
              (FD => Drv.Backends (I).FD, Events => Mask, Revents => 0);
            Map_Idx (Map_Idx'First + Count - 1) := HTTP2.Types.Octet (I);
            Last := Count;
         end if;
      end loop;
   end Append_Poll_FDs;

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array)
   is
      use Interfaces.C;
      B_Idx  : Positive;
      Rev    : short;
      ConnOK : Boolean;
      StartOK : Boolean;
      Space  : Natural;
      N_Read : Natural;
      EOF    : Boolean;
      WBlock : Boolean;
      IO_OK  : Boolean;
   begin
      if Last < First then
         return;
      end if;

      for P in First .. Last loop
         B_Idx := Positive (Map (Map'First + P - 1));
         Rev   := FDs (FDs'First + P - 1).Revents;
         if Rev /= 0 and then Drv.Backends (B_Idx).FD /= POSIX.Invalid_FD then
            declare
               B : Backend_Slot renames Drv.Backends (B_Idx);
            begin
               if B.State = Slot_Connecting then
                  POSIX.Check_Connect_Complete (B.FD, ConnOK);
                  if not ConnOK then
                     Logger.Log_Event
                       (Logger.Severity_WARNING, "pg_connect_retry",
                        "PostgreSQL async connect failed; retrying");
                     Drop_Backend (Drv, B_Idx);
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

                  if B.FD /= POSIX.Invalid_FD
                    and then (POSIX.Event_Set (Rev, POSIX.POLLIN)
                              or else POSIX.Event_Set (Rev, POSIX.POLLHUP)
                              or else POSIX.Event_Set (Rev, POSIX.POLLERR))
                  then
                     loop
                        Space := Max_PG_Buf - B.Rx_Len;
                        exit when Space = 0;
                        POSIX.Read_PG_Non_Blocking
                          (B.FD,
                           B.Rx_Buf (B.Rx_Len + 1 .. Max_PG_Buf),
                           N_Read, EOF, WBlock, IO_OK);
                        if not IO_OK or else EOF then
                           Drop_Backend (Drv, B_Idx);
                           exit;
                        end if;
                        exit when WBlock or else N_Read = 0;
                        B.Rx_Len := B.Rx_Len + N_Read;
                        Process_Backend_Rx (Drv, B_Idx);
                        exit when B.FD = POSIX.Invalid_FD;
                     end loop;
                  elsif POSIX.Event_Set (Rev, POSIX.POLLNVAL) then
                     Drop_Backend (Drv, B_Idx);
                  end if;
               end if;
            end;
         end if;
      end loop;
   end Step;

   procedure Maintain_Connections (Drv : Driver_Access) is
      Now : constant Time := Clock;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down then
         return;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Backends (I).State = Slot_Disconnected
           and then Now >= Drv.Backends (I).Reconnect_At
         then
            Start_Backend_Connect (Drv, I);
         end if;
      end loop;
   end Maintain_Connections;

   procedure Begin_Shutdown (Drv : Driver_Access) is
   begin
      Drv.Shutting_Down := True;
   end Begin_Shutdown;

   procedure Shutdown_And_Close_All (Drv : Driver_Access) is
      Term_Buf : PG_Wire.Types.Octet_Array (1 .. 5) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      W_Stat   : PG_Wire.Types.Wire_Status;
      App_OK   : Boolean;
   begin
      Drv.Shutting_Down := True;
      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Backends (I).FD /= POSIX.Invalid_FD then
            if Drv.Backends (I).State = Slot_Ready then
               PG_Wire.Frontend.Encode_Terminate (Term_Buf, Last, W_Stat);
               if PG_Wire.Types.Is_OK (W_Stat) then
                  Append_Tx (Drv.Backends (I), Term_Buf, Last, App_OK);
                  if App_OK then
                     Flush_Backend_Tx (Drv, I);
                  end if;
               end if;
            end if;
            Drop_Backend (Drv, I);
         end if;
      end loop;
   end Shutdown_And_Close_All;

   function Next_Reconnect_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer
   is
      Now     : constant Time := Clock;
      Best_Ms : Integer := Default_Ms;
      Rem_Ms  : Integer;
   begin
      if not Drv.Enabled or else Drv.Shutting_Down then
         return Default_Ms;
      end if;

      for I in 1 .. Drv.Cfg.PG_Pool_Size loop
         if Drv.Backends (I).State = Slot_Disconnected then
            if Now >= Drv.Backends (I).Reconnect_At then
               return 0;
            end if;
            Rem_Ms := Integer
              (To_Duration (Drv.Backends (I).Reconnect_At - Now) * 1_000.0);
            if Rem_Ms < Best_Ms then
               Best_Ms := Integer'Max (1, Rem_Ms);
            end if;
         end if;
      end loop;
      return Best_Ms;
   end Next_Reconnect_Timeout_Ms;

end HTTP2_Webserver.PG_Driver;
