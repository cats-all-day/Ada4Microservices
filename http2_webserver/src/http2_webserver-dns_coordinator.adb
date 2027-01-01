--  Pure SPARK Gold implementation of HTTP2_Webserver.DNS_Coordinator.

package body HTTP2_Webserver.DNS_Coordinator
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_16;
   use type DNS_Resolver.Client.Slot_State;
   use type DNS_Resolver.Client.Start_Status;
   use type DNS_Resolver.Client.Resolver_Action;

   procedure Init_Job
     (Job   : out DNS_Job_Core;
      Cands : HTTP2_Webserver.DNS_Local.Candidate_Name_List)
   is
   begin
      Job.Active   := True;
      Job.Cands    := Cands;
      Job.Cand_Idx := 1;
      Job.NS_Idx   := 1;
      for QT in DNS_Resolver.Types.Query_Type loop
         Job.Subs (QT) :=
           (State          => Sub_Idle,
            Handle         => 1,
            TCP_Connecting => False,
            TCP_Buf        => [others => 0],
            TCP_Len        => 0,
            TCP_Sent       => 0,
            Resp           => DNS_Resolver.Types.Empty_Response,
            Fail_Reason    => DNS_Resolver.Client.Fail_None,
            Fail_RCode     => 0);
      end loop;
   end Init_Job;

   procedure Release_Sub_Queries
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core)
   is
   begin
      for QT in DNS_Resolver.Types.Query_Type loop
         pragma Loop_Invariant
           (DNS_Resolver.Client.Slots_Well_Formed (Resolver));
         pragma Loop_Invariant
           (for all Prev in DNS_Resolver.Types.Query_Type =>
              (if Prev < QT then
                 Job.Subs (Prev).State = Sub_Idle
                 and then Job.Subs (Prev).TCP_Len = 0
                 and then Job.Subs (Prev).TCP_Sent = 0));
         if Job.Subs (QT).State = Sub_In_Flight then
            DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
         end if;
         Job.Subs (QT).State          := Sub_Idle;
         Job.Subs (QT).TCP_Connecting := False;
         Job.Subs (QT).TCP_Len        := 0;
         Job.Subs (QT).TCP_Sent       := 0;
         Job.Subs (QT).Fail_Reason    := DNS_Resolver.Client.Fail_None;
         Job.Subs (QT).Fail_RCode     := 0;
      end loop;
   end Release_Sub_Queries;

   procedure Find_Matching_Sub
     (Job    : DNS_Job_Core;
      Handle : DNS_Resolver.Client.Slot_Index;
      Found  : out Boolean;
      QT     : out DNS_Resolver.Types.Query_Type)
   is
   begin
      Found := False;
      QT    := DNS_Resolver.Types.Query_A;
      if not Job.Active then
         return;
      end if;
      for Q in DNS_Resolver.Types.Query_Type loop
         if Job.Subs (Q).State = Sub_In_Flight
           and then Job.Subs (Q).Handle = Handle
         then
            Found := True;
            QT    := Q;
            return;
         end if;
      end loop;
   end Find_Matching_Sub;

   procedure Prepare_UDP_Attempt
     (Resolver    : in out DNS_Resolver.Client.Resolver_State;
      Job         : in out DNS_Job_Core;
      Next_ID     : in out Interfaces.Unsigned_16;
      Now_Ms      : DNS_Resolver.Types.Timestamp_Ms;
      Packets     : out UDP_Packet_Array;
      Packet_Lens : out Query_Len_Array;
      Prepared    : out Query_Bool_Array;
      Any_Ready   : out Boolean)
   is
      Q_H    : DNS_Resolver.Client.Slot_Index;
      Q_Stat : DNS_Resolver.Client.Start_Status;
      Q_Len  : Natural;
   begin
      Packets     := [others => [others => 0]];
      Packet_Lens := [others => 0];
      Prepared    := [others => False];
      Any_Ready   := False;

      Release_Sub_Queries (Resolver, Job);

      if not Job.Active or else Job.Cand_Idx > Job.Cands.Count then
         return;
      end if;

      declare
         Cand_Buf : constant DNS_Resolver.Types.Hostname_Buffer :=
           Job.Cands.Items (Job.Cand_Idx);
         Cand_Len : constant Natural := Cand_Buf.Length;
      begin
         if Cand_Len = 0
           or else Cand_Len > DNS_Resolver.Types.Max_Hostname_Length
         then
            return;
         end if;

         declare
            Cand_Str : constant String := Cand_Buf.Data (1 .. Cand_Len);
         begin
            for QT in DNS_Resolver.Types.Query_Type loop
               pragma Loop_Invariant
                 (DNS_Resolver.Client.Slots_Well_Formed (Resolver));
               pragma Loop_Invariant
                 (for all Q in DNS_Resolver.Types.Query_Type =>
                    Packet_Lens (Q) <=
                      DNS_Resolver.Types.Max_UDP_Message_Size);
               for Try in 1 .. 32 loop
                  pragma Loop_Invariant
                    (DNS_Resolver.Client.Slots_Well_Formed (Resolver));
                  Next_ID := Next_ID + 1;
                  DNS_Resolver.Client.Start_Query
                    (State      => Resolver,
                     ID         => Next_ID,
                     Hostname   => Cand_Str,
                     QType      => QT,
                     Now_Ms     => Now_Ms,
                     Handle     => Q_H,
                     Out_Packet => Packets (QT),
                     Out_Len    => Q_Len,
                     Status     => Q_Stat);
                  exit when Q_Stat /= DNS_Resolver.Client.Start_Duplicate_ID;
               end loop;

               if Q_Stat = DNS_Resolver.Client.Start_OK
                 and then Q_Len > 0
                 and then Q_Len <= DNS_Resolver.Types.Max_UDP_Message_Size
               then
                  Job.Subs (QT).State          := Sub_In_Flight;
                  Job.Subs (QT).Handle         := Q_H;
                  Job.Subs (QT).TCP_Connecting := False;
                  Job.Subs (QT).TCP_Len        := 0;
                  Job.Subs (QT).TCP_Sent       := 0;
                  Job.Subs (QT).Fail_Reason    :=
                    DNS_Resolver.Client.Fail_None;
                  Job.Subs (QT).Fail_RCode     := 0;
                  Packet_Lens (QT)             := Q_Len;
                  Prepared (QT)                := True;
                  Any_Ready                    := True;
               else
                  if Q_Stat = DNS_Resolver.Client.Start_OK then
                     DNS_Resolver.Client.Release_Slot (Resolver, Q_H);
                  end if;
                  Job.Subs (QT).State       := Sub_Failed;
                  Job.Subs (QT).Fail_Reason :=
                    DNS_Resolver.Client.Fail_Timeout;
               end if;
            end loop;
         end;
      end;
   end Prepare_UDP_Attempt;

   procedure On_UDP_Send_Failed
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
   is
   begin
      if Job.Subs (QT).State = Sub_In_Flight then
         DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
      end if;
      Job.Subs (QT).State       := Sub_Failed;
      Job.Subs (QT).Fail_Reason := DNS_Resolver.Client.Fail_Timeout;
   end On_UDP_Send_Failed;

   procedure On_Sub_UDP_Action
     (Resolver      : in out DNS_Resolver.Client.Resolver_State;
      Job           : in out DNS_Job_Core;
      QT            : DNS_Resolver.Types.Query_Type;
      Act           : DNS_Resolver.Client.Resolver_Action;
      TCP_Frame     : DNS_Resolver.Types.Octet_Array;
      TCP_Len       : Natural;
      Need_Open_TCP : out Boolean;
      Need_Eval     : out Boolean)
   is
   begin
      Need_Open_TCP := False;
      Need_Eval     := False;
      if not Job.Active
        or else Job.Subs (QT).State /= Sub_In_Flight
      then
         return;
      end if;

      case Act is
         when DNS_Resolver.Client.Action_Query_Complete =>
            if Resolver.Slots (Job.Subs (QT).Handle).State =
                 DNS_Resolver.Client.Slot_Done
            then
               DNS_Resolver.Client.Get_Result
                 (Resolver, Job.Subs (QT).Handle, Job.Subs (QT).Resp);
               DNS_Resolver.Client.Release_Slot
                 (Resolver, Job.Subs (QT).Handle);
               Job.Subs (QT).State := Sub_Done;
            else
               DNS_Resolver.Client.Release_Slot
                 (Resolver, Job.Subs (QT).Handle);
               Job.Subs (QT).State       := Sub_Failed;
               Job.Subs (QT).Fail_Reason :=
                 DNS_Resolver.Client.Fail_Malformed_Response;
            end if;
            Need_Eval := True;

         when DNS_Resolver.Client.Action_Start_TCP =>
            if TCP_Len > 0
              and then TCP_Len <= DNS_Resolver.Types.Max_TCP_Frame_Size
            then
               for I in 1 .. TCP_Len loop
                  Job.Subs (QT).TCP_Buf (I) :=
                    TCP_Frame (TCP_Frame'First + (I - 1));
               end loop;
               Job.Subs (QT).TCP_Len        := TCP_Len;
               Job.Subs (QT).TCP_Sent       := 0;
               Job.Subs (QT).TCP_Connecting := False;
               Need_Open_TCP                := True;
            else
               On_Sub_TCP_Error (Resolver, Job, QT);
               Need_Eval := True;
            end if;

         when DNS_Resolver.Client.Action_Query_Failed =>
            if Resolver.Slots (Job.Subs (QT).Handle).State =
                 DNS_Resolver.Client.Slot_Failed
            then
               DNS_Resolver.Client.Get_Failure
                 (Resolver, Job.Subs (QT).Handle,
                  Job.Subs (QT).Fail_Reason, Job.Subs (QT).Fail_RCode);
            else
               Job.Subs (QT).Fail_Reason :=
                 DNS_Resolver.Client.Fail_Malformed_Response;
               Job.Subs (QT).Fail_RCode  := 0;
            end if;
            DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
            Job.Subs (QT).State := Sub_Failed;
            Need_Eval           := True;

         when others =>
            null;
      end case;
   end On_Sub_UDP_Action;

   procedure On_Sub_TCP_Data
     (Resolver       : in out DNS_Resolver.Client.Resolver_State;
      Job            : in out DNS_Job_Core;
      QT             : DNS_Resolver.Types.Query_Type;
      Input          : DNS_Resolver.Types.Octet_Array;
      Need_Close_TCP : out Boolean;
      Need_Eval      : out Boolean)
   is
      Consumed : Natural;
      Act      : DNS_Resolver.Client.Resolver_Action;
   begin
      Need_Close_TCP := False;
      Need_Eval      := False;
      if not Job.Active
        or else Job.Subs (QT).State /= Sub_In_Flight
        or else Resolver.Slots (Job.Subs (QT).Handle).State /=
                  DNS_Resolver.Client.Slot_Query_TCP
      then
         return;
      end if;

      DNS_Resolver.Client.On_TCP_Data
        (Resolver, Job.Subs (QT).Handle, Input, Consumed, Act);
      pragma Unreferenced (Consumed);

      case Act is
         when DNS_Resolver.Client.Action_Query_Complete =>
            DNS_Resolver.Client.Get_Result
              (Resolver, Job.Subs (QT).Handle, Job.Subs (QT).Resp);
            DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
            Job.Subs (QT).State    := Sub_Done;
            Job.Subs (QT).TCP_Len  := 0;
            Job.Subs (QT).TCP_Sent := 0;
            Need_Close_TCP         := True;
            Need_Eval              := True;

         when DNS_Resolver.Client.Action_Query_Failed =>
            DNS_Resolver.Client.Get_Failure
              (Resolver, Job.Subs (QT).Handle,
               Job.Subs (QT).Fail_Reason, Job.Subs (QT).Fail_RCode);
            DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
            Job.Subs (QT).State    := Sub_Failed;
            Job.Subs (QT).TCP_Len  := 0;
            Job.Subs (QT).TCP_Sent := 0;
            Need_Close_TCP         := True;
            Need_Eval              := True;

         when others =>
            null;
      end case;
   end On_Sub_TCP_Data;

   procedure On_Sub_TCP_Error
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
   is
   begin
      if Job.Subs (QT).State = Sub_In_Flight then
         if Resolver.Slots (Job.Subs (QT).Handle).State =
              DNS_Resolver.Client.Slot_Query_TCP
         then
            DNS_Resolver.Client.On_TCP_Error (Resolver, Job.Subs (QT).Handle);
         end if;
         DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
      end if;
      Job.Subs (QT).State          := Sub_Failed;
      Job.Subs (QT).TCP_Connecting := False;
      Job.Subs (QT).TCP_Len        := 0;
      Job.Subs (QT).TCP_Sent       := 0;
      Job.Subs (QT).Fail_Reason    := DNS_Resolver.Client.Fail_TCP_Error;
      Job.Subs (QT).Fail_RCode     := 0;
   end On_Sub_TCP_Error;

   procedure On_Sub_Timeout
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
   is
   begin
      if Job.Subs (QT).State = Sub_In_Flight then
         DNS_Resolver.Client.Release_Slot (Resolver, Job.Subs (QT).Handle);
      end if;
      Job.Subs (QT).State          := Sub_Failed;
      Job.Subs (QT).TCP_Connecting := False;
      Job.Subs (QT).TCP_Len        := 0;
      Job.Subs (QT).TCP_Sent       := 0;
      Job.Subs (QT).Fail_Reason    := DNS_Resolver.Client.Fail_Timeout;
      Job.Subs (QT).Fail_RCode     := 0;
   end On_Sub_Timeout;

   procedure Evaluate_Job
     (Resolver        : in out DNS_Resolver.Client.Resolver_State;
      Job             : in out DNS_Job_Core;
      NS_Count        : Natural;
      Default_TTL_S   : Positive;
      Outcome         : out HTTP_Client_Logic.DNS_Eval_Outcome;
      Merged          : out HTTP2_Webserver.DNS_Local.Merged_Endpoint_List;
      Effective_TTL_S : out Interfaces.Integer_64;
      Was_Timeout     : out Boolean)
   is
      Any_IF : constant Boolean :=
        Job.Subs (DNS_Resolver.Types.Query_A).State = Sub_In_Flight
        or else Job.Subs (DNS_Resolver.Types.Query_AAAA).State = Sub_In_Flight;
   begin
      Was_Timeout := False;
      if not Job.Active then
         Outcome         := HTTP_Client_Logic.DNS_Wait;
         Merged          := HTTP2_Webserver.DNS_Local.Empty_Merged_List;
         Effective_TTL_S := 0;
         return;
      end if;

      HTTP_Client_Logic.Decide_DNS_Evaluation
        (Any_In_Flight   => Any_IF,
         V6_Done         =>
           Job.Subs (DNS_Resolver.Types.Query_AAAA).State = Sub_Done,
         V6_Resp         => Job.Subs (DNS_Resolver.Types.Query_AAAA).Resp,
         V4_Done         =>
           Job.Subs (DNS_Resolver.Types.Query_A).State = Sub_Done,
         V4_Resp         => Job.Subs (DNS_Resolver.Types.Query_A).Resp,
         A_Failover      =>
           Is_Sub_Failover_Error (Job.Subs (DNS_Resolver.Types.Query_A)),
         AAAA_Failover   =>
           Is_Sub_Failover_Error (Job.Subs (DNS_Resolver.Types.Query_AAAA)),
         NS_Idx          => Job.NS_Idx,
         NS_Count        => NS_Count,
         Cand_Idx        => Job.Cand_Idx,
         Cand_Count      => Job.Cands.Count,
         Default_TTL_S   => Default_TTL_S,
         Outcome         => Outcome,
         Merged          => Merged,
         Effective_TTL_S => Effective_TTL_S);

      case Outcome is
         when HTTP_Client_Logic.DNS_Wait =>
            null;

         when HTTP_Client_Logic.DNS_Resolved =>
            Release_Sub_Queries (Resolver, Job);
            Job.Active := False;

         when HTTP_Client_Logic.DNS_Next_NS =>
            if Job.NS_Idx < HTTP2_Webserver.DNS_Local.Max_Nameservers then
               Job.NS_Idx := Job.NS_Idx + 1;
            end if;

         when HTTP_Client_Logic.DNS_Next_Candidate =>
            if Job.Cand_Idx < HTTP2_Webserver.DNS_Local.Candidate_Index'Last
            then
               Job.Cand_Idx := Job.Cand_Idx + 1;
            end if;
            Job.NS_Idx := 1;

         when HTTP_Client_Logic.DNS_Exhausted =>
            Was_Timeout := All_Timed_Out (Job);
            Release_Sub_Queries (Resolver, Job);
            Job.Active := False;
      end case;
   end Evaluate_Job;

end HTTP2_Webserver.DNS_Coordinator;
