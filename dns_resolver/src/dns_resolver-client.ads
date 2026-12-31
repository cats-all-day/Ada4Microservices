with Interfaces; use Interfaces;
with DNS_Resolver.Types;   use DNS_Resolver.Types;
with DNS_Resolver.Framing; use DNS_Resolver.Framing;

package DNS_Resolver.Client with
  Pure,
  SPARK_Mode => On
is

   subtype Slot_Index is Positive range 1 .. Max_Inflight_Queries;
   subtype Slot_Count is Natural  range 0 .. Max_Inflight_Queries;
   subtype Retry_Count is Natural range 0 .. Max_Retries_Limit;

   type Slot_State is
     (Slot_Idle,
      Slot_Query_UDP,
      Slot_Query_TCP,
      Slot_Done,
      Slot_Failed);

   type Failure_Reason is
     (Fail_None,
      Fail_Timeout,
      Fail_RCode_Error,
      Fail_Malformed_Response,
      Fail_ID_Mismatch,
      Fail_TCP_Error);

   type Start_Status is
     (Start_OK,
      Start_Table_Full,
      Start_Duplicate_ID,
      Start_Invalid_Hostname);

   type Resolver_Action is
     (Action_None,
      Action_Send_UDP,
      Action_Start_TCP,
      Action_Query_Complete,
      Action_Query_Failed);

   type Resolver_Config is record
      UDP_Timeout_Ms    : Unsigned_32 := 2000;
      TCP_Timeout_Ms    : Unsigned_32 := 5000;
      Max_UDP_Retries   : Retry_Count := 2;
      Recursion_Desired : Boolean     := True;
   end record;

   Default_Config : constant Resolver_Config :=
     (UDP_Timeout_Ms    => 2000,
      TCP_Timeout_Ms    => 5000,
      Max_UDP_Retries   => 2,
      Recursion_Desired => True);

   type Query_Slot is record
      State        : Slot_State        := Slot_Idle;
      ID           : Unsigned_16       := 0;
      QType        : Query_Type        := Query_A;
      Hostname     : Hostname_Buffer   := Empty_Hostname;
      Deadline_Ms  : Timestamp_Ms      := 0;
      Retries_Used : Retry_Count       := 0;
      TCP_Dec      : TCP_Frame_Decoder;
      Response     : Decoded_Response  := Empty_Response;
      Fail_Reason  : Failure_Reason    := Fail_None;
   end record;

   type Slot_Array is array (Slot_Index) of Query_Slot;

   type Resolver_State is record
      Config : Resolver_Config := Default_Config;
      Slots  : Slot_Array;
   end record;

   --  Count of non-idle slots (ghost-friendly expression function).
   function Count_Active_From
     (State : Resolver_State;
      Idx   : Slot_Index) return Slot_Count
   is
     ((if State.Slots (Idx).State /= Slot_Idle then 1 else 0)
      + (if Idx < Slot_Index'Last
         then Count_Active_From (State, Idx + 1)
         else 0))
   with
     Post               => Count_Active_From'Result <=
                             Slot_Index'Last - Idx + 1,
     Subprogram_Variant => (Decreases => Slot_Index'Last - Idx);

   function Active_Count (State : Resolver_State) return Slot_Count is
     (Count_Active_From (State, Slot_Index'First));

   --  True iff every active slot has a valid stored hostname and distinct ID.
   function Slots_Well_Formed (State : Resolver_State) return Boolean is
     (for all I in Slot_Index =>
        (if State.Slots (I).State /= Slot_Idle then
           State.Slots (I).Hostname.Length > 0
           and then Is_Valid_Hostname
             (State.Slots (I).Hostname.Data
                (1 .. State.Slots (I).Hostname.Length))
           and then
             (for all J in Slot_Index =>
                (if J /= I and then State.Slots (J).State /= Slot_Idle then
                   State.Slots (J).ID /= State.Slots (I).ID))));

   procedure Initialize
     (State  : out Resolver_State;
      Config : Resolver_Config := Default_Config)
   with
     Post => Active_Count (State) = 0
             and then Slots_Well_Formed (State)
             and then State.Config = Config
             and then (for all I in Slot_Index =>
                         State.Slots (I).State = Slot_Idle);

   --  Start a new non-blocking DNS lookup in the UDP phase.
   --  Encodes the initial UDP query into Out_Packet (1 .. Out_Len).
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
   with
     Pre  => Slots_Well_Formed (State)
             and then Out_Packet'Length = Max_UDP_Message_Size,
     Post =>
       Slots_Well_Formed (State)
       and then
       (if Status = Start_OK then
          State.Slots (Handle).State = Slot_Query_UDP
          and then State.Slots (Handle).ID = ID
          and then State.Slots (Handle).QType = QType
          and then State.Slots (Handle).Retries_Used = 0
          and then Out_Len in Header_Size + 7 .. Max_UDP_Message_Size
        else
          Out_Len = 0);

   --  Process an incoming UDP datagram. Matches by transaction ID against
   --  slots in Slot_Query_UDP; unsolicited or mismatched datagrams are ignored
   --  (Matched = False, Action = Action_None).
   --  If TC = 1, transitions the matched slot to Slot_Query_TCP and outputs
   --  the RFC 1035 Section 4.2.2 length-prefixed TCP query in Out_TCP_Frame.
   procedure On_UDP_Datagram
     (State         : in out Resolver_State;
      Datagram      : Octet_Array;
      Now_Ms        : Timestamp_Ms;
      Matched       : out Boolean;
      Handle        : out Slot_Index;
      Action        : out Resolver_Action;
      Out_TCP_Frame : out Octet_Array;
      Out_TCP_Len   : out Natural)
   with
     Pre  => Slots_Well_Formed (State)
             and then Datagram'Length <= Max_TCP_Message_Size
             and then Out_TCP_Frame'Length = Max_TCP_Frame_Size,
     Post =>
       Slots_Well_Formed (State)
       and then
       (if not Matched then
          Action = Action_None and then Out_TCP_Len = 0
        elsif Action = Action_Start_TCP then
          State.Slots (Handle).State = Slot_Query_TCP
          and then Out_TCP_Len in
            TCP_Length_Prefix_Size + Header_Size + 7 ..
            TCP_Length_Prefix_Size + Max_UDP_Message_Size
        elsif Action = Action_Query_Complete then
          State.Slots (Handle).State = Slot_Done
          and then Out_TCP_Len = 0
        elsif Action = Action_Query_Failed then
          State.Slots (Handle).State = Slot_Failed
          and then Out_TCP_Len = 0
        else
          Out_TCP_Len = 0);

   --  Feed incoming TCP stream bytes for a slot currently in Slot_Query_TCP.
   procedure On_TCP_Data
     (State    : in out Resolver_State;
      Handle   : Slot_Index;
      Chunk    : Octet_Array;
      Consumed : out Natural;
      Action   : out Resolver_Action)
   with
     Pre  => Slots_Well_Formed (State)
             and then State.Slots (Handle).State = Slot_Query_TCP
             and then Chunk'Length <= Max_TCP_Frame_Size,
     Post =>
       Slots_Well_Formed (State)
       and then Consumed <= Chunk'Length
       and then
       (case Action is
          when Action_None           =>
            State.Slots (Handle).State = Slot_Query_TCP,
          when Action_Query_Complete =>
            State.Slots (Handle).State = Slot_Done,
          when Action_Query_Failed   =>
            State.Slots (Handle).State = Slot_Failed,
          when others                => False);

   --  Report a transport-level TCP failure (connect/reset/EOF) for Handle.
   procedure On_TCP_Error
     (State  : in out Resolver_State;
      Handle : Slot_Index)
   with
     Pre  => Slots_Well_Formed (State)
             and then State.Slots (Handle).State = Slot_Query_TCP,
     Post => Slots_Well_Formed (State)
             and then State.Slots (Handle).State = Slot_Failed
             and then State.Slots (Handle).Fail_Reason = Fail_TCP_Error;

   --  Advance timers to Now_Ms. Processes at most one expired slot per call
   --  (caller loops while Action /= Action_None). Retries UDP queries up to
   --  Config.Max_UDP_Retries, then fails with Fail_Timeout.
   procedure On_Tick
     (State          : in out Resolver_State;
      Now_Ms         : Timestamp_Ms;
      Handle         : out Slot_Index;
      Action         : out Resolver_Action;
      Out_UDP_Packet : out Octet_Array;
      Out_UDP_Len    : out Natural)
   with
     Pre  => Slots_Well_Formed (State)
             and then Out_UDP_Packet'Length = Max_UDP_Message_Size,
     Post =>
       Slots_Well_Formed (State)
       and then
       (case Action is
          when Action_None         => Out_UDP_Len = 0,
          when Action_Send_UDP     =>
            State.Slots (Handle).State = Slot_Query_UDP
            and then Out_UDP_Len in Header_Size + 7 .. Max_UDP_Message_Size,
          when Action_Query_Failed =>
            State.Slots (Handle).State = Slot_Failed
            and then State.Slots (Handle).Fail_Reason = Fail_Timeout
            and then Out_UDP_Len = 0,
          when others              => False);

   --  Compute earliest pending deadline across all in-flight UDP/TCP slots,
   --  for setting the outer poll(2) timeout.
   procedure Next_Deadline
     (State        : Resolver_State;
      Has_Deadline : out Boolean;
      Deadline_Ms  : out Timestamp_Ms)
   with
     Pre => Slots_Well_Formed (State);

   function Get_Slot_State
     (State  : Resolver_State;
      Handle : Slot_Index) return Slot_State
   is (State.Slots (Handle).State);

   procedure Get_Result
     (State    : Resolver_State;
      Handle   : Slot_Index;
      Response : out Decoded_Response)
   with
     Pre => State.Slots (Handle).State = Slot_Done;

   procedure Get_Failure
     (State  : Resolver_State;
      Handle : Slot_Index;
      Reason : out Failure_Reason;
      RCode  : out RCode_Value)
   with
     Pre => State.Slots (Handle).State = Slot_Failed;

   procedure Release_Slot
     (State  : in out Resolver_State;
      Handle : Slot_Index)
   with
     Pre  => Slots_Well_Formed (State),
     Post => Slots_Well_Formed (State)
             and then State.Slots (Handle).State = Slot_Idle;

end DNS_Resolver.Client;
