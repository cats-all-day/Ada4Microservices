with DNS_Resolver.Codec;

package body DNS_Resolver.Client with
  SPARK_Mode => On
is

   function Make_Empty_Slot return Query_Slot;

   function Make_Empty_Slot return Query_Slot is
      Dec : TCP_Frame_Decoder;
   begin
      Reset (Dec);
      return
        (State        => Slot_Idle,
         ID           => 0,
         QType        => Query_A,
         Hostname     => Empty_Hostname,
         Deadline_Ms  => 0,
         Retries_Used => 0,
         TCP_Dec      => Dec,
         Response     => Empty_Response,
         Fail_Reason  => Fail_None);
   end Make_Empty_Slot;

   procedure Initialize
     (State  : out Resolver_State;
      Config : Resolver_Config := Default_Config)
   is
      Empty_Slot : constant Query_Slot := Make_Empty_Slot;
   begin
      State :=
        (Config => Config,
         Slots  => [others => Empty_Slot]);
   end Initialize;

   procedure Start_Query
     (State      : in out Resolver_State;
      ID         : Unsigned_16;
      Hostname   : String;
      QType      : Query_Type;
      Now_Ms     : Timestamp_Ms;
      Handle     : out Slot_Index;
      Out_Packet : out Octet_Array;
      Out_Len    : out Natural;
      Status     : out Start_Status)
   is
      Found_Free : Boolean := False;
      Free_Idx   : Slot_Index := Slot_Index'First;
      Enc_Status : Decode_Status;
      HB         : Hostname_Buffer := Empty_Hostname;
      Dec        : TCP_Frame_Decoder;
   begin
      Handle     := Slot_Index'First;
      Out_Packet := [others => 0];
      Out_Len    := 0;

      if Hostname'Length = 0 or else Hostname'Length > Max_Hostname_Length then
         Status := Start_Invalid_Hostname;
         return;
      end if;

      if not Is_Valid_Hostname (Hostname) then
         Status := Start_Invalid_Hostname;
         return;
      end if;

      --  Check for duplicate active transaction ID and locate a free slot
      for I in Slot_Index loop
         pragma Loop_Invariant
           (for all K in Slot_Index'First .. I - 1 =>
              State.Slots (K).State = Slot_Idle
              or else State.Slots (K).ID /= ID);
         pragma Loop_Invariant
           (if Found_Free then State.Slots (Free_Idx).State = Slot_Idle);

         if State.Slots (I).State /= Slot_Idle then
            if State.Slots (I).ID = ID then
               Status := Start_Duplicate_ID;
               return;
            end if;
         elsif not Found_Free then
            Found_Free := True;
            Free_Idx   := I;
         end if;
      end loop;

      if not Found_Free then
         Status := Start_Table_Full;
         return;
      end if;

      Codec.Encode_Query
        (ID                => ID,
         Hostname          => Hostname,
         QType             => QType,
         Recursion_Desired => State.Config.Recursion_Desired,
         Buffer            => Out_Packet,
         Written           => Out_Len,
         Status            => Enc_Status);

      if Enc_Status /= Status_OK then
         Out_Len := 0;
         Status  := Start_Invalid_Hostname;
         return;
      end if;

      HB.Length := Hostname'Length;
      for K in 1 .. Hostname'Length loop
         pragma Loop_Invariant
           (for all M in 1 .. K - 1 =>
              HB.Data (M) = Hostname (Hostname'First + (M - 1)));
         HB.Data (K) := Hostname (Hostname'First + (K - 1));
      end loop;

      Lemma_Valid_Hostname_Equal (Hostname, HB.Data (1 .. HB.Length));

      Reset (Dec);
      State.Slots (Free_Idx) :=
        (State        => Slot_Query_UDP,
         ID           => ID,
         QType        => QType,
         Hostname     => HB,
         Deadline_Ms  => Saturating_Add (Now_Ms, State.Config.UDP_Timeout_Ms),
         Retries_Used => 0,
         TCP_Dec      => Dec,
         Response     => Empty_Response,
         Fail_Reason  => Fail_None);

      Handle := Free_Idx;
      Status := Start_OK;
   end Start_Query;

   procedure On_UDP_Datagram
     (State         : in out Resolver_State;
      Datagram      : Octet_Array;
      Now_Ms        : Timestamp_Ms;
      Matched       : out Boolean;
      Handle        : out Slot_Index;
      Action        : out Resolver_Action;
      Out_TCP_Frame : out Octet_Array;
      Out_TCP_Len   : out Natural)
   is
      Hdr        : DNS_Header;
      Hdr_Status : Decode_Status;
      Found      : Boolean := False;
      Found_Idx  : Slot_Index := Slot_Index'First;
      Slot       : Query_Slot;
      Resp       : Decoded_Response;
      Dec_Status : Decode_Status;
      UDP_Buf    : Octet_Array (1 .. Max_UDP_Message_Size);
      UDP_Len    : Natural;
      Enc_Status : Decode_Status;
      Frm_Status : Decode_Status;
      Name_Len   : Hostname_Length;
   begin
      Matched       := False;
      Handle        := Slot_Index'First;
      Action        := Action_None;
      Out_TCP_Frame := [others => 0];
      Out_TCP_Len   := 0;

      Codec.Decode_Header (Datagram, Hdr, Hdr_Status);
      if Hdr_Status /= Status_OK or else not Hdr.Is_Response then
         return;
      end if;

      --  Match transaction ID against an active UDP-phase slot
      for I in Slot_Index loop
         pragma Loop_Invariant (not Found);
         if State.Slots (I).State = Slot_Query_UDP
           and then State.Slots (I).ID = Hdr.ID
         then
            Found     := True;
            Found_Idx := I;
            exit;
         end if;
      end loop;

      if not Found then
         return;
      end if;

      pragma Assert (State.Slots (Found_Idx).State = Slot_Query_UDP);

      Slot    := State.Slots (Found_Idx);
      Matched := True;
      Handle  := Found_Idx;

      Codec.Decode_Response
        (Packet      => Datagram,
         Expected_ID => Slot.ID,
         Check_ID    => True,
         Response    => Resp,
         Status      => Dec_Status);

      if Dec_Status /= Status_OK then
         Slot.Response            := Empty_Response;
         Slot.State               := Slot_Failed;
         Slot.Fail_Reason         := Fail_Malformed_Response;
         State.Slots (Found_Idx)  := Slot;
         Action                   := Action_Query_Failed;
         return;
      end if;

      --  RFC 1035 Section 4.2.1 / 4.2.2: TC = 1 triggers TCP fallback
      if Resp.Header.Truncated then
         Name_Len := Slot.Hostname.Length;
         Codec.Encode_Query
           (ID                => Slot.ID,
            Hostname          => Slot.Hostname.Data (1 .. Name_Len),
            QType             => Slot.QType,
            Recursion_Desired => State.Config.Recursion_Desired,
            Buffer            => UDP_Buf,
            Written           => UDP_Len,
            Status            => Enc_Status);

         if Enc_Status /= Status_OK then
            Slot.Response           := Empty_Response;
            Slot.State              := Slot_Failed;
            Slot.Fail_Reason        := Fail_TCP_Error;
            State.Slots (Found_Idx) := Slot;
            Action                  := Action_Query_Failed;
            return;
         end if;

         Encode_TCP_Frame
           (Message => UDP_Buf (1 .. UDP_Len),
            Frame   => Out_TCP_Frame,
            Written => Out_TCP_Len,
            Status  => Frm_Status);

         if Frm_Status /= Status_OK then
            Out_TCP_Len             := 0;
            Slot.Response           := Empty_Response;
            Slot.State              := Slot_Failed;
            Slot.Fail_Reason        := Fail_TCP_Error;
            State.Slots (Found_Idx) := Slot;
            Action                  := Action_Query_Failed;
            return;
         end if;

         Reset (Slot.TCP_Dec);
         Slot.State              := Slot_Query_TCP;
         Slot.Deadline_Ms        :=
           Saturating_Add (Now_Ms, State.Config.TCP_Timeout_Ms);
         Slot.Response           := Empty_Response;
         Slot.Fail_Reason        := Fail_None;
         State.Slots (Found_Idx) := Slot;
         Action                  := Action_Start_TCP;
         return;
      end if;

      if Resp.Header.RCode /= 0 then
         Slot.Response           := Resp;
         Slot.State              := Slot_Failed;
         Slot.Fail_Reason        := Fail_RCode_Error;
         State.Slots (Found_Idx) := Slot;
         Action                  := Action_Query_Failed;
         return;
      end if;

      Slot.Response           := Resp;
      Slot.State              := Slot_Done;
      Slot.Fail_Reason        := Fail_None;
      State.Slots (Found_Idx) := Slot;
      Action                  := Action_Query_Complete;
   end On_UDP_Datagram;

   procedure On_TCP_Data
     (State    : in out Resolver_State;
      Handle   : Slot_Index;
      Chunk    : Octet_Array;
      Consumed : out Natural;
      Action   : out Resolver_Action)
   is
      F_Status   : Frame_Status;
      Msg_Buf    : Octet_Array (1 .. Max_TCP_Message_Size);
      Msg_Len    : Natural;
      Resp       : Decoded_Response;
      Dec_Status : Decode_Status;
   begin
      Feed (State.Slots (Handle).TCP_Dec, Chunk, Consumed, F_Status);

      case F_Status is
         when Frame_Incomplete =>
            Action := Action_None;

         when Frame_Empty | Frame_Too_Large =>
            State.Slots (Handle).Response    := Empty_Response;
            State.Slots (Handle).State       := Slot_Failed;
            State.Slots (Handle).Fail_Reason := Fail_TCP_Error;
            Action                           := Action_Query_Failed;

         when Frame_Complete =>
            Extract_Message (State.Slots (Handle).TCP_Dec, Msg_Buf, Msg_Len);
            Codec.Decode_Response
              (Packet      => Msg_Buf (1 .. Msg_Len),
               Expected_ID => State.Slots (Handle).ID,
               Check_ID    => True,
               Response    => Resp,
               Status      => Dec_Status);

            if Dec_Status = Status_ID_Mismatch then
               State.Slots (Handle).Response    := Empty_Response;
               State.Slots (Handle).State       := Slot_Failed;
               State.Slots (Handle).Fail_Reason := Fail_ID_Mismatch;
               Action                           := Action_Query_Failed;
            elsif Dec_Status /= Status_OK or else Resp.Header.Truncated then
               State.Slots (Handle).Response    := Empty_Response;
               State.Slots (Handle).State       := Slot_Failed;
               State.Slots (Handle).Fail_Reason := Fail_Malformed_Response;
               Action                           := Action_Query_Failed;
            elsif Resp.Header.RCode /= 0 then
               State.Slots (Handle).Response    := Resp;
               State.Slots (Handle).State       := Slot_Failed;
               State.Slots (Handle).Fail_Reason := Fail_RCode_Error;
               Action                           := Action_Query_Failed;
            else
               State.Slots (Handle).Response    := Resp;
               State.Slots (Handle).State       := Slot_Done;
               State.Slots (Handle).Fail_Reason := Fail_None;
               Action                           := Action_Query_Complete;
            end if;
      end case;
   end On_TCP_Data;

   procedure On_TCP_Error
     (State  : in out Resolver_State;
      Handle : Slot_Index)
   is
   begin
      State.Slots (Handle).Response    := Empty_Response;
      State.Slots (Handle).State       := Slot_Failed;
      State.Slots (Handle).Fail_Reason := Fail_TCP_Error;
   end On_TCP_Error;

   procedure On_Tick
     (State          : in out Resolver_State;
      Now_Ms         : Timestamp_Ms;
      Handle         : out Slot_Index;
      Action         : out Resolver_Action;
      Out_UDP_Packet : out Octet_Array;
      Out_UDP_Len    : out Natural)
   is
      Enc_Status : Decode_Status;
      Name_Len   : Hostname_Length;
   begin
      Handle         := Slot_Index'First;
      Action         := Action_None;
      Out_UDP_Packet := [others => 0];
      Out_UDP_Len    := 0;

      for I in Slot_Index loop
         pragma Loop_Invariant (Slots_Well_Formed (State));
         if State.Slots (I).State = Slot_Query_UDP
           and then Now_Ms >= State.Slots (I).Deadline_Ms
         then
            Handle := I;
            if State.Slots (I).Retries_Used < State.Config.Max_UDP_Retries then
               Name_Len := State.Slots (I).Hostname.Length;
               Codec.Encode_Query
                 (ID                => State.Slots (I).ID,
                  Hostname          =>
                    State.Slots (I).Hostname.Data (1 .. Name_Len),
                  QType             => State.Slots (I).QType,
                  Recursion_Desired => State.Config.Recursion_Desired,
                  Buffer            => Out_UDP_Packet,
                  Written           => Out_UDP_Len,
                  Status            => Enc_Status);

               if Enc_Status = Status_OK then
                  State.Slots (I).Retries_Used :=
                    State.Slots (I).Retries_Used + 1;
                  State.Slots (I).Deadline_Ms  :=
                    Saturating_Add (Now_Ms, State.Config.UDP_Timeout_Ms);
                  Action                       := Action_Send_UDP;
                  return;
               else
                  Out_UDP_Len                 := 0;
                  State.Slots (I).Response    := Empty_Response;
                  State.Slots (I).State       := Slot_Failed;
                  State.Slots (I).Fail_Reason := Fail_Timeout;
                  Action                      := Action_Query_Failed;
                  return;
               end if;
            else
               State.Slots (I).Response    := Empty_Response;
               State.Slots (I).State       := Slot_Failed;
               State.Slots (I).Fail_Reason := Fail_Timeout;
               Action                      := Action_Query_Failed;
               return;
            end if;

         elsif State.Slots (I).State = Slot_Query_TCP
           and then Now_Ms >= State.Slots (I).Deadline_Ms
         then
            Handle                      := I;
            State.Slots (I).Response    := Empty_Response;
            State.Slots (I).State       := Slot_Failed;
            State.Slots (I).Fail_Reason := Fail_Timeout;
            Action                      := Action_Query_Failed;
            return;
         end if;
      end loop;
   end On_Tick;

   procedure Next_Deadline
     (State        : Resolver_State;
      Has_Deadline : out Boolean;
      Deadline_Ms  : out Timestamp_Ms)
   is
   begin
      Has_Deadline := False;
      Deadline_Ms  := 0;

      for I in Slot_Index loop
         if State.Slots (I).State in Slot_Query_UDP | Slot_Query_TCP then
            if not Has_Deadline
              or else State.Slots (I).Deadline_Ms < Deadline_Ms
            then
               Has_Deadline := True;
               Deadline_Ms  := State.Slots (I).Deadline_Ms;
            end if;
         end if;
      end loop;
   end Next_Deadline;

   procedure Get_Result
     (State    : Resolver_State;
      Handle   : Slot_Index;
      Response : out Decoded_Response)
   is
   begin
      Response := State.Slots (Handle).Response;
   end Get_Result;

   procedure Get_Failure
     (State  : Resolver_State;
      Handle : Slot_Index;
      Reason : out Failure_Reason;
      RCode  : out RCode_Value)
   is
   begin
      Reason := State.Slots (Handle).Fail_Reason;
      RCode  := State.Slots (Handle).Response.Header.RCode;
   end Get_Failure;

   procedure Release_Slot
     (State  : in out Resolver_State;
      Handle : Slot_Index)
   is
   begin
      State.Slots (Handle) := Make_Empty_Slot;
   end Release_Slot;

end DNS_Resolver.Client;
