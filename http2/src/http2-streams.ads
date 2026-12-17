--  RFC 9113 Section 5.1: Stream state machine, concurrency accounting,
--  implicit closed-stream tracking, and bounded stream table.

with Interfaces;
with HTTP2.Types;        use HTTP2.Types;
with HTTP2.Flow_Control; use HTTP2.Flow_Control;

package HTTP2.Streams
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   type Stream_State is
     (Idle,
      Reserved_Local,
      Reserved_Remote,
      Open,
      Half_Closed_Local,
      Half_Closed_Remote,
      Closed);

   --  RFC 9113 Section 5.1.2: Only open and half-closed states count toward
   --  SETTINGS_MAX_CONCURRENT_STREAMS; reserved states do not.
   function Is_Active_For_Concurrency (S : Stream_State) return Boolean is
     (S in Open | Half_Closed_Local | Half_Closed_Remote);

   --  HTTP message framing phase per stream (RFC 9113 Section 8.1).
   type Message_Phase is
     (Expect_Initial_Headers,
      Expect_Data_Or_Trailers,
      Complete);

   --  Pure RFC 9113 Figure 2 receive state transition.
   procedure Transition_On_Recv
     (Current             : Stream_State;
      Frame_Type          : Frame_Type_Code;
      End_Stream          : Boolean;
      Stream              : Non_Zero_Stream_ID;
      Role                : Endpoint_Role;
      Closed_By_Local_RST : Boolean;
      Next                : out Stream_State;
      Status              : out Protocol_Status)
     with Post =>
       (if Is_OK (Status) and then Current = Idle
          and then Frame_Type = Frame_Headers
        then Next in Open | Half_Closed_Local | Half_Closed_Remote);

   --  Pure RFC 9113 Figure 2 send state transition.
   procedure Transition_On_Send
     (Current    : Stream_State;
      Frame_Type : Frame_Type_Code;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Role       : Endpoint_Role;
      Next       : out Stream_State;
      Status     : out Protocol_Status)
     with Post =>
       (if Is_OK (Status) and then Current = Idle
          and then Frame_Type = Frame_Headers
        then Next in Open | Half_Closed_Local | Half_Closed_Remote);

   --  RFC 9113 Section 5.1 & 6.6: Target stream reservation transition.
   procedure Transition_On_Push_Promise_Target
     (Target_State : Stream_State;
      Is_Send      : Boolean;
      Next         : out Stream_State;
      Status       : out Protocol_Status)
     with Contract_Cases =>
       (Target_State /= Idle =>
          Status = Make_Connection_Error (Err_Protocol_Error)
          and then Next = Target_State,
        Target_State = Idle and then Is_Send =>
          Is_OK (Status) and then Next = Reserved_Local,
        Target_State = Idle and then not Is_Send =>
          Is_OK (Status) and then Next = Reserved_Remote);

   Max_Tracked_Streams : constant := 128;
   subtype Stream_Slot_Index is Positive range 1 .. Max_Tracked_Streams;
   subtype Stream_Count_Type is Natural range 0 .. Max_Tracked_Streams;

   type Stream_Entry is record
      In_Use                   : Boolean            := False;
      ID                       : Non_Zero_Stream_ID := 1;
      State                    : Stream_State       := Idle;
      Send_Window              : Stream_Window      :=
        Stream_Window (Default_Initial_Window_Size);
      Recv_Window              : Stream_Window      :=
        Stream_Window (Default_Initial_Window_Size);
      Closed_By_Local_RST      : Boolean            := False;
      Recv_Phase               : Message_Phase      := Expect_Initial_Headers;
      Send_Phase               : Message_Phase      := Expect_Initial_Headers;
      Has_Expected_Content_Len : Boolean            := False;
      Expected_Content_Len     : UInt32             := 0;
      Received_Data_Bytes      : UInt32             := 0;
      Sent_Data_Bytes          : UInt32             := 0;
      Expects_No_Body          : Boolean            := False;
      Is_Connect_Tunnel        : Boolean            := False;
   end record;

   type Stream_Entry_Array is array (Stream_Slot_Index) of Stream_Entry;

   type Stream_Table is record
      Role                 : Endpoint_Role      := Client;
      Entries              : Stream_Entry_Array :=
        [others =>
           (In_Use                   => False,
            ID                       => 1,
            State                    => Idle,
            Send_Window              =>
              Stream_Window (Default_Initial_Window_Size),
            Recv_Window              =>
              Stream_Window (Default_Initial_Window_Size),
            Closed_By_Local_RST      => False,
            Recv_Phase               => Expect_Initial_Headers,
            Send_Phase               => Expect_Initial_Headers,
            Has_Expected_Content_Len => False,
            Expected_Content_Len     => 0,
            Received_Data_Bytes      => 0,
            Sent_Data_Bytes          => 0,
            Expects_No_Body          => False,
            Is_Connect_Tunnel        => False)];
      Last_Local_Stream_ID : Stream_ID          := 0;
      Last_Peer_Stream_ID  : Stream_ID          := 0;
      Active_Local_Count   : Stream_Count_Type  := 0;
      Active_Peer_Count    : Stream_Count_Type  := 0;
   end record;

   function Is_Slot_Active_For
     (T        : Stream_Table;
      I        : Stream_Slot_Index;
      Is_Local : Boolean) return Stream_Count_Type
   is (if T.Entries (I).In_Use
         and then Is_Active_For_Concurrency (T.Entries (I).State)
         and then (if Is_Local then
                     Is_Local_Initiated (T.Role, T.Entries (I).ID)
                   else
                     Is_Peer_Initiated (T.Role, T.Entries (I).ID))
       then 1
       else 0)
     with Ghost;

   function Count_Active_Up_To
     (T        : Stream_Table;
      Is_Local : Boolean;
      Limit    : Natural) return Stream_Count_Type
   is (if Limit = 0 then 0
       else Count_Active_Up_To (T, Is_Local, Limit - 1)
            + Is_Slot_Active_For (T, Limit, Is_Local))
     with Ghost,
          Pre                => Limit <= Max_Tracked_Streams,
          Post               => Count_Active_Up_To'Result <= Limit,
          Subprogram_Variant => (Decreases => Limit);

   function Count_Active_For
     (T        : Stream_Table;
      Is_Local : Boolean) return Stream_Count_Type
   is (Count_Active_Up_To (T, Is_Local, Max_Tracked_Streams))
     with Ghost;

   function Table_Valid (T : Stream_Table) return Boolean
   is ((for all I in Stream_Slot_Index =>
          (for all J in Stream_Slot_Index =>
             (if I /= J and then T.Entries (I).In_Use
                and then T.Entries (J).In_Use
              then T.Entries (I).ID /= T.Entries (J).ID)))
       and then T.Active_Local_Count = Count_Active_For (T, True)
       and then T.Active_Peer_Count = Count_Active_For (T, False))
     with Ghost;

   function Init_Table (Role : Endpoint_Role) return Stream_Table
     with Post =>
       Init_Table'Result.Role = Role
       and then Init_Table'Result.Last_Local_Stream_ID = 0
       and then Init_Table'Result.Last_Peer_Stream_ID = 0
       and then Init_Table'Result.Active_Local_Count = 0
       and then Init_Table'Result.Active_Peer_Count = 0
       and then Table_Valid (Init_Table'Result);

   procedure Find_Slot
     (T     : Stream_Table;
      ID    : Non_Zero_Stream_ID;
      Found : out Boolean;
      Index : out Stream_Slot_Index)
     with Post =>
       (if Found then
          T.Entries (Index).In_Use and then T.Entries (Index).ID = ID
        else
          (for all I in Stream_Slot_Index =>
             not T.Entries (I).In_Use or else T.Entries (I).ID /= ID));

   function Lookup_State
     (T  : Stream_Table;
      ID : Non_Zero_Stream_ID) return Stream_State;

   --  Create or transition a newly initiated stream (via HEADERS or
   --  PUSH_PROMISE), enforcing stream-ID monotonicity and concurrency limits.
   procedure Open_New_Stream
     (T                   : in out Stream_Table;
      ID                  : Non_Zero_Stream_ID;
      Initial_State       : Stream_State;
      Initial_Send_Window : Stream_Window;
      Initial_Recv_Window : Stream_Window;
      Has_Max_Concurrent  : Boolean;
      Max_Concurrent      : UInt32;
      Slot                : out Stream_Slot_Index;
      Status              : out Protocol_Status)
     with Pre  => Table_Valid (T)
                  and then Initial_State in Open | Half_Closed_Local
                             | Half_Closed_Remote | Reserved_Local
                             | Reserved_Remote,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then
                    (if Is_OK (Status) then
                       T.Entries (Slot).In_Use
                       and then T.Entries (Slot).ID = ID
                       and then T.Entries (Slot).State = Initial_State);

   procedure Set_Stream_State
     (T                   : in out Stream_Table;
      Slot                : Stream_Slot_Index;
      New_State           : Stream_State;
      Closed_By_Local_RST : Boolean := False)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use
                  and then T.Entries (Slot).ID = T'Old.Entries (Slot).ID
                  and then T.Entries (Slot).State = New_State;

   --  RFC 9113 Section 6.9.2: Adjust active send windows on SETTINGS change.
   procedure Adjust_All_Send_Windows
     (T           : in out Stream_Table;
      Old_Initial : UInt31;
      New_Initial : UInt31;
      Status      : out Protocol_Status)
     with Pre  => Table_Valid (T),
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then (Is_OK (Status)
                            or else Status = Make_Connection_Error
                                      (Err_Flow_Control_Error));

   --  Slot window and metadata mutators preserving Table_Valid.
   procedure Apply_Slot_Send_Window_Update
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Apply_Slot_Recv_Window_Update
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Consume_Slot_Recv_Window
     (T           : in out Stream_Table;
      Slot        : Stream_Slot_Index;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Consume_Slot_Send_Windows
     (T           : in out Stream_Table;
      Slot        : Stream_Slot_Index;
      Conn_Win    : in out Connection_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Set_Slot_Recv_Data_Progress
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      New_Bytes : UInt32;
      New_Phase : Message_Phase)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Set_Slot_Recv_Headers_Info
     (T               : in out Stream_Table;
      Slot            : Stream_Slot_Index;
      Is_Connect      : Boolean;
      Expects_No_Body : Boolean;
      Has_CL          : Boolean;
      Expected_CL     : UInt32;
      New_Phase       : Message_Phase)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Set_Slot_Send_Headers_Info
     (T               : in out Stream_Table;
      Slot            : Stream_Slot_Index;
      Is_Connect      : Boolean;
      Expects_No_Body : Boolean;
      New_Phase       : Message_Phase)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Set_Slot_Send_Phase
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      New_Phase : Message_Phase)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

   procedure Set_Slot_Expects_No_Body
     (T     : in out Stream_Table;
      Slot  : Stream_Slot_Index;
      Value : Boolean)
     with Pre  => Table_Valid (T) and then T.Entries (Slot).In_Use,
          Post => Table_Valid (T)
                  and then T.Role = T'Old.Role
                  and then T.Entries (Slot).In_Use;

end HTTP2.Streams;
