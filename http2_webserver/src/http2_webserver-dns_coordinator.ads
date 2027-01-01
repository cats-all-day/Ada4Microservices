--  Shared pure SPARK Gold Sans-I/O parallel A+AAAA DNS coordinator reused by
--  HTTP2_Webserver.HTTP_Client_Driver and HTTP2_Webserver.PG_Driver.
--  Manages DNS_Resolver.Client slot handles, UDP retry/TCP fallback buffers,
--  multi-nameserver failover, and /etc/resolv.conf search-candidate traversal
--  without touching sockets or OS syscalls.

with Interfaces;
with DNS_Resolver.Types;
with DNS_Resolver.Client;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.HTTP_Client_Logic;

package HTTP2_Webserver.DNS_Coordinator
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type DNS_Resolver.Types.Query_Type;
   use type DNS_Resolver.Client.Failure_Reason;
   use type HTTP_Client_Logic.DNS_Eval_Outcome;

   type DNS_Sub_State is (Sub_Idle, Sub_In_Flight, Sub_Done, Sub_Failed);

   subtype UDP_Packet_Buffer is DNS_Resolver.Types.Octet_Array
     (1 .. DNS_Resolver.Types.Max_UDP_Message_Size);
   subtype TCP_Frame_Buffer is DNS_Resolver.Types.Octet_Array
     (1 .. DNS_Resolver.Types.Max_TCP_Frame_Size);

   type UDP_Packet_Array is
     array (DNS_Resolver.Types.Query_Type) of UDP_Packet_Buffer;
   type Query_Len_Array is
     array (DNS_Resolver.Types.Query_Type) of Natural;
   type Query_Bool_Array is
     array (DNS_Resolver.Types.Query_Type) of Boolean;

   type DNS_Sub_Core is record
      State          : DNS_Sub_State := Sub_Idle;
      Handle         : DNS_Resolver.Client.Slot_Index := 1;
      TCP_Connecting : Boolean := False;
      TCP_Buf        : TCP_Frame_Buffer := [others => 0];
      TCP_Len        : Natural := 0;
      TCP_Sent       : Natural := 0;
      Resp           : DNS_Resolver.Types.Decoded_Response :=
        DNS_Resolver.Types.Empty_Response;
      Fail_Reason    : DNS_Resolver.Client.Failure_Reason :=
        DNS_Resolver.Client.Fail_None;
      Fail_RCode     : DNS_Resolver.Types.RCode_Value := 0;
   end record;

   type DNS_Sub_Core_Array is
     array (DNS_Resolver.Types.Query_Type) of DNS_Sub_Core;

   type DNS_Job_Core is record
      Active   : Boolean := False;
      Cands    : HTTP2_Webserver.DNS_Local.Candidate_Name_List :=
        HTTP2_Webserver.DNS_Local.Empty_Candidate_List;
      Cand_Idx : HTTP2_Webserver.DNS_Local.Candidate_Index := 1;
      NS_Idx   : HTTP2_Webserver.DNS_Local.Nameserver_Index := 1;
      Subs     : DNS_Sub_Core_Array;
   end record;

   function Is_Sub_Failover_Error (Sub : DNS_Sub_Core) return Boolean
   is (HTTP_Client_Logic.Is_DNS_Failover_Error
         (Failed => (Sub.State = Sub_Failed),
          Reason => Sub.Fail_Reason,
          RCode  => Sub.Fail_RCode));

   function All_Timed_Out (Job : DNS_Job_Core) return Boolean
   is (Job.Subs (DNS_Resolver.Types.Query_A).Fail_Reason =
         DNS_Resolver.Client.Fail_Timeout
       and then Job.Subs (DNS_Resolver.Types.Query_AAAA).Fail_Reason =
                  DNS_Resolver.Client.Fail_Timeout)
     with Ghost => False;

   function Sub_TCP_Poll_Interest
     (Sub    : DNS_Sub_Core;
      Has_FD : Boolean) return HTTP_Client_Logic.Poll_Interest
   is (if Sub.State /= Sub_In_Flight or else not Has_FD then
         HTTP_Client_Logic.Poll_None
       elsif Sub.TCP_Connecting or else Sub.TCP_Sent < Sub.TCP_Len then
         HTTP_Client_Logic.Poll_Write
       else
         HTTP_Client_Logic.Poll_Read);

   --  Initializes a fresh parallel A+AAAA DNS job for the candidate list.
   procedure Init_Job
     (Job   : out DNS_Job_Core;
      Cands : HTTP2_Webserver.DNS_Local.Candidate_Name_List)
     with Post => Job.Active
                  and then Job.Cand_Idx = 1
                  and then Job.NS_Idx = 1
                  and then (for all QT in DNS_Resolver.Types.Query_Type =>
                              Job.Subs (QT).State = Sub_Idle);

   --  Releases all in-flight DNS_Resolver slots owned by Job and resets subs.
   procedure Release_Sub_Queries
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then (for all QT in DNS_Resolver.Types.Query_Type =>
                              Job.Subs (QT).State = Sub_Idle
                              and then Job.Subs (QT).TCP_Len = 0
                              and then Job.Subs (QT).TCP_Sent = 0);

   --  Finds whether Handle belongs to an in-flight sub-query in Job.
   procedure Find_Matching_Sub
     (Job    : DNS_Job_Core;
      Handle : DNS_Resolver.Client.Slot_Index;
      Found  : out Boolean;
      QT     : out DNS_Resolver.Types.Query_Type)
     with Post =>
       (if Found then
          Job.Active and then Job.Subs (QT).State = Sub_In_Flight
          and then Job.Subs (QT).Handle = Handle);

   --  Allocates parallel A and AAAA queries in Resolver for the current
   --  candidate in Job and returns the wire UDP packets for the I/O shell.
   procedure Prepare_UDP_Attempt
     (Resolver    : in out DNS_Resolver.Client.Resolver_State;
      Job         : in out DNS_Job_Core;
      Next_ID     : in out Interfaces.Unsigned_16;
      Now_Ms      : DNS_Resolver.Types.Timestamp_Ms;
      Packets     : out UDP_Packet_Array;
      Packet_Lens : out Query_Len_Array;
      Prepared    : out Query_Bool_Array;
      Any_Ready   : out Boolean)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then
                    (for all QT in DNS_Resolver.Types.Query_Type =>
                       Packet_Lens (QT) <=
                         DNS_Resolver.Types.Max_UDP_Message_Size);

   --  Marks a sub-query as failed if the shell's non-blocking UDP send failed.
   procedure On_UDP_Send_Failed
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then Job.Subs (QT).State = Sub_Failed;

   --  Processes a DNS_Resolver action resulting from an inbound UDP datagram.
   procedure On_Sub_UDP_Action
     (Resolver      : in out DNS_Resolver.Client.Resolver_State;
      Job           : in out DNS_Job_Core;
      QT            : DNS_Resolver.Types.Query_Type;
      Act           : DNS_Resolver.Client.Resolver_Action;
      TCP_Frame     : DNS_Resolver.Types.Octet_Array;
      TCP_Len       : Natural;
      Need_Open_TCP : out Boolean;
      Need_Eval     : out Boolean)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then TCP_Len <= TCP_Frame'Length,
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then
                    (if Need_Open_TCP then
                       Job.Subs (QT).TCP_Len in
                         1 .. DNS_Resolver.Types.Max_TCP_Frame_Size
                       and then Job.Subs (QT).TCP_Sent = 0);

   --  Processes inbound TCP fallback bytes for a sub-query.
   procedure On_Sub_TCP_Data
     (Resolver       : in out DNS_Resolver.Client.Resolver_State;
      Job            : in out DNS_Job_Core;
      QT             : DNS_Resolver.Types.Query_Type;
      Input          : DNS_Resolver.Types.Octet_Array;
      Need_Close_TCP : out Boolean;
      Need_Eval      : out Boolean)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then Input'Length in
                    1 .. DNS_Resolver.Types.Max_TCP_Frame_Size,
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver);

   --  Records a TCP fallback connect/read/write error for a sub-query.
   procedure On_Sub_TCP_Error
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then Job.Subs (QT).State = Sub_Failed
                  and then Job.Subs (QT).TCP_Len = 0
                  and then Job.Subs (QT).TCP_Sent = 0;

   --  Records a DNS_Resolver timeout failure for a sub-query.
   procedure On_Sub_Timeout
     (Resolver : in out DNS_Resolver.Client.Resolver_State;
      Job      : in out DNS_Job_Core;
      QT       : DNS_Resolver.Types.Query_Type)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then Job.Subs (QT).State = Sub_Failed;

   --  Evaluates Job after any sub-query settles: merges Happy Eyeballs
   --  endpoints on success, or advances NS_Idx / Cand_Idx for failover.
   procedure Evaluate_Job
     (Resolver        : in out DNS_Resolver.Client.Resolver_State;
      Job             : in out DNS_Job_Core;
      NS_Count        : Natural;
      Default_TTL_S   : Positive;
      Outcome         : out HTTP_Client_Logic.DNS_Eval_Outcome;
      Merged          : out HTTP2_Webserver.DNS_Local.Merged_Endpoint_List;
      Effective_TTL_S : out Interfaces.Integer_64;
      Was_Timeout     : out Boolean)
     with Pre  => DNS_Resolver.Client.Slots_Well_Formed (Resolver),
          Post => DNS_Resolver.Client.Slots_Well_Formed (Resolver)
                  and then
                    (if Outcome = HTTP_Client_Logic.DNS_Resolved then
                       Merged.Count > 0 and then Effective_TTL_S >= 1
                     else
                       Merged.Count = 0 and then Effective_TTL_S = 0);

end HTTP2_Webserver.DNS_Coordinator;
