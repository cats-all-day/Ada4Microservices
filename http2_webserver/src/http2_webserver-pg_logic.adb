--  Pure SPARK Gold implementation of HTTP2_Webserver.PG_Logic.

with PG_Wire.Crypto;
with PG_Wire.Frontend;

package body HTTP2_Webserver.PG_Logic
  with SPARK_Mode => On
is
   use type PG_Wire.Types.Auth_Kind;
   use type PG_Wire.Auth.SASL_Mechanism;
   use type PG_Wire.Auth.SCRAM_Phase;
   use type PG_Wire.Backend.Backend_Message_Kind;
   use type PG_Wire.Session.Session_Phase;

   function Classify_Query_Timeout
     (Active            : Boolean;
      Waiting_Reply     : Boolean;
      In_Tx             : Boolean;
      Now_Ms            : Interfaces.Unsigned_64;
      Query_Deadline_Ms : Interfaces.Unsigned_64;
      Tx_Deadline_Ms    : Interfaces.Unsigned_64) return Query_Timeout_Kind
   is
      Q_Exp  : Boolean;
      Tx_Exp : Boolean;
   begin
      if not Active then
         return Timeout_None;
      end if;

      Q_Exp :=
        Server_Logic.Is_Deadline_Expired
          (Waiting_Reply and then Query_Deadline_Ms > 0,
           Now_Ms, Query_Deadline_Ms);
      Tx_Exp :=
        Server_Logic.Is_Deadline_Expired
          (In_Tx and then Tx_Deadline_Ms > 0,
           Now_Ms, Tx_Deadline_Ms);

      if Q_Exp then
         return Timeout_Query;
      elsif Tx_Exp then
         return Timeout_Tx;
      else
         return Timeout_None;
      end if;
   end Classify_Query_Timeout;

   function Timeout_Error_Code (Kind : Query_Timeout_Kind) return String is
   begin
      case Kind is
         when Timeout_Query => return "db_query_timeout";
         when Timeout_Tx    => return "db_tx_timeout";
         when Timeout_None  => return "db_timeout";
      end case;
   end Timeout_Error_Code;

   function Fallback_Backend_Key
     (Slot_Idx : Positive) return PG_Wire.Types.Cancel_Key
   is
   begin
      return
        (Backend_PID => PG_Wire.Types.Int32 (Slot_Idx),
         Key_Length  => 4,
         Key_Bytes   =>
           [1 => PG_Wire.Types.Octet (Slot_Idx), 2 => 1, 3 => 2, 4 => 3,
            others => 0]);
   end Fallback_Backend_Key;

   function Make_Client_Cancel_Key
     (Q_Idx    : Positive;
      Tag_Byte : PG_Wire.Types.Octet) return PG_Wire.Types.Cancel_Key
   is
   begin
      return
        (Backend_PID => PG_Wire.Types.Int32 (Q_Idx),
         Key_Length  => 4,
         Key_Bytes   =>
           [1 => PG_Wire.Types.Octet (Q_Idx), 2 => 16#A5#,
            3 => 16#5A#, 4 => Tag_Byte, others => 0]);
   end Make_Client_Cancel_Key;

   procedure Prepare_Cancel_Packet
     (Has_Key    : Boolean;
      Key        : PG_Wire.Types.Cancel_Key;
      Version    : PG_Wire.Types.Protocol_Version;
      Packet     : out Cancel_Packet_Buffer;
      Packet_Len : out Natural;
      OK         : out Boolean)
   is
      Last   : PG_Wire.Types.Byte_Count;
      W_Stat : PG_Wire.Types.Wire_Status;
   begin
      Packet     := [others => 0];
      Packet_Len := 0;
      OK         := False;

      if not Has_Key
        or else not PG_Wire.Types.Is_Valid_Cancel_Key (Key, Version)
      then
         return;
      end if;

      PG_Wire.Frontend.Encode_Cancel_Request
        (Key     => Key,
         Version => Version,
         Output  => Packet,
         Last    => Last,
         Status  => W_Stat);
      if PG_Wire.Types.Is_OK (W_Stat)
        and then Last in 16 .. Max_Cancel_Packet_Bytes
      then
         Packet_Len := Last;
         OK         := True;
      end if;
   end Prepare_Cancel_Packet;

   procedure Step_Auth_Message
     (Wire_Sess : in out PG_Wire.Session.Session_State;
      SCRAM     : in out PG_Wire.Auth.SCRAM_Client_State;
      Kind      : PG_Wire.Backend.Backend_Message_Kind;
      Payload   : PG_Wire.Types.Octet_Array;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Out_Buf   : out Auth_Response_Buffer;
      Out_Len   : out Natural;
      Ready_Now : out Boolean;
      OK        : out Boolean)
   is
      W_Stat : PG_Wire.Types.Wire_Status;
      Last   : PG_Wire.Types.Byte_Count;
      Auth_M : PG_Wire.Backend.Auth_Message;
   begin
      Out_Buf   := [others => 0];
      Out_Len   := 0;
      Ready_Now := False;
      OK        := False;

      if Kind = PG_Wire.Backend.Msg_Authentication then
         PG_Wire.Backend.Decode_Authentication (Payload, Auth_M, W_Stat);
         if not PG_Wire.Types.Is_OK (W_Stat) then
            return;
         end if;
      end if;

      PG_Wire.Session.On_Backend_Message (Wire_Sess, Kind, Payload, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat)
        or else Wire_Sess.Phase = PG_Wire.Session.Phase_Failed
      then
         return;
      end if;

      if Kind = PG_Wire.Backend.Msg_Authentication then
         case Auth_M.Kind is
            when PG_Wire.Types.Auth_Ok =>
               null;

            when PG_Wire.Types.Auth_Cleartext_Password =>
               PG_Wire.Session.Send_Password
                 (Wire_Sess, Pass, Out_Buf, Last, W_Stat);
               if not PG_Wire.Types.Is_OK (W_Stat) then
                  return;
               end if;
               Out_Len := Last;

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
                    (Wire_Sess, MD5_Out, Out_Buf, Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Out_Len := Last;
               end;

            when PG_Wire.Types.Auth_SASL =>
               declare
                  Mech     : constant PG_Wire.Auth.SASL_Mechanism :=
                    PG_Wire.Auth.Select_SASL_Mechanism
                      (Payload, Auth_M.SASL_Mechs_Offset,
                       Allow_Channel_Binding => False,
                       Allow_OAUTHBEARER     => False);
                  Msg_Buf  : PG_Wire.Types.Octet_Array (1 .. 512) :=
                    [others => 0];
                  Msg_Last : PG_Wire.Types.Byte_Count;
               begin
                  if Mech /= PG_Wire.Auth.Mech_SCRAM_SHA_256
                    or else not Has_Nonce
                  then
                     return;
                  end if;
                  PG_Wire.Auth.SCRAM_Client_First
                    (SCRAM, PG_Wire.Auth.CB_None, Raw_Nonce,
                     Msg_Buf, Msg_Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  PG_Wire.Session.Send_SASL_Initial
                    (Wire_Sess,
                     PG_Wire.Auth.Mechanism_Name (Mech),
                     Msg_Buf (1 .. Msg_Last),
                     Has_Initial_Data => True,
                     Output           => Out_Buf,
                     Last             => Last,
                     Status           => W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Out_Len := Last;
               end;

            when PG_Wire.Types.Auth_SASL_Continue =>
               declare
                  Msg_Buf  : PG_Wire.Types.Octet_Array (1 .. 512) :=
                    [others => 0];
                  Msg_Last : PG_Wire.Types.Byte_Count;
                  Empty_CB : constant PG_Wire.Types.Octet_Array (1 .. 0) :=
                    [others => 0];
               begin
                  if SCRAM.Phase /= PG_Wire.Auth.SCRAM_First_Sent
                    or else SCRAM.Client_Nonce_Len = 0
                    or else SCRAM.First_Bare_Len = 0
                    or else Auth_M.Data.Length = 0
                    or else not PG_Wire.Types.Span_In_Bounds
                                  (Auth_M.Data, Payload)
                  then
                     return;
                  end if;
                  PG_Wire.Auth.SCRAM_Process_Server_First
                    (SCRAM,
                     Payload (Auth_M.Data.First ..
                              Auth_M.Data.First + Auth_M.Data.Length - 1),
                     Pass, Empty_CB, Msg_Buf, Msg_Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  PG_Wire.Session.Send_SASL_Response
                    (Wire_Sess, Msg_Buf (1 .. Msg_Last),
                     Out_Buf, Last, W_Stat);
                  if not PG_Wire.Types.Is_OK (W_Stat) then
                     return;
                  end if;
                  Out_Len := Last;
               end;

            when PG_Wire.Types.Auth_SASL_Final =>
               if SCRAM.Phase /= PG_Wire.Auth.SCRAM_Final_Sent
                 or else Auth_M.Data.Length = 0
                 or else not PG_Wire.Types.Span_In_Bounds
                               (Auth_M.Data, Payload)
               then
                  return;
               end if;
               PG_Wire.Auth.SCRAM_Verify_Server_Final
                 (SCRAM,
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

      Ready_Now := (Wire_Sess.Phase = PG_Wire.Session.Phase_Ready);
      OK        := True;
   end Step_Auth_Message;

   procedure Shift_PG_Bytes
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
   end Shift_PG_Bytes;

   procedure Append_PG_Bytes
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Len      : in out Natural;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
   is
   begin
      if Data_Len = 0 then
         OK := True;
         return;
      end if;
      if Data_Len > Buf'Length - Len then
         OK := False;
         return;
      end if;
      for I in 0 .. Data_Len - 1 loop
         Buf (Len + 1 + I) := Data (Data'First + I);
      end loop;
      Len := Len + Data_Len;
      OK  := True;
   end Append_PG_Bytes;

end HTTP2_Webserver.PG_Logic;
