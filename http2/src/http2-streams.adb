package body HTTP2.Streams
  with SPARK_Mode => On
is
   procedure Lemma_Zero_Active_Init
     (T        : Stream_Table;
      Is_Local : Boolean)
     with Ghost,
          Pre  => (for all I in Stream_Slot_Index => not T.Entries (I).In_Use),
          Post => Count_Active_For (T, Is_Local) = 0;

   procedure Lemma_Zero_Active_Init
     (T        : Stream_Table;
      Is_Local : Boolean)
   is
   begin
      for I in 0 .. Max_Tracked_Streams loop
         pragma Loop_Invariant
           (Count_Active_Up_To (T, Is_Local, I) = 0);
      end loop;
   end Lemma_Zero_Active_Init;

   procedure Lemma_Active_Bounds_At_Slot
     (T        : Stream_Table;
      Slot     : Stream_Slot_Index;
      Is_Local : Boolean)
     with Ghost,
          Post =>
            (if Is_Slot_Active_For (T, Slot, Is_Local) = 0 then
               Count_Active_For (T, Is_Local) <= Max_Tracked_Streams - 1
             else
               Count_Active_For (T, Is_Local) >= 1);

   procedure Lemma_Active_Bounds_At_Slot
     (T        : Stream_Table;
      Slot     : Stream_Slot_Index;
      Is_Local : Boolean)
   is
   begin
      for I in 1 .. Max_Tracked_Streams loop
         pragma Loop_Invariant
           (if I < Slot then
              Count_Active_Up_To (T, Is_Local, I) <= I
            elsif Is_Slot_Active_For (T, Slot, Is_Local) = 0 then
              Count_Active_Up_To (T, Is_Local, I) <= I - 1
            else
              Count_Active_Up_To (T, Is_Local, I) >= 1
              and then Count_Active_Up_To (T, Is_Local, I) <= I);
      end loop;
   end Lemma_Active_Bounds_At_Slot;

   procedure Lemma_Same_Shape_Same_Count
     (T_Before : Stream_Table;
      T_After  : Stream_Table;
      Is_Local : Boolean)
     with Ghost,
          Pre  => T_Before.Role = T_After.Role
                  and then
                    (for all I in Stream_Slot_Index =>
                       T_After.Entries (I).In_Use =
                         T_Before.Entries (I).In_Use
                       and then T_After.Entries (I).ID =
                         T_Before.Entries (I).ID
                       and then T_After.Entries (I).State =
                         T_Before.Entries (I).State),
          Post =>
            Count_Active_For (T_After, Is_Local) =
              Count_Active_For (T_Before, Is_Local);

   procedure Lemma_Same_Shape_Same_Count
     (T_Before : Stream_Table;
      T_After  : Stream_Table;
      Is_Local : Boolean)
   is
   begin
      for I in 0 .. Max_Tracked_Streams loop
         pragma Loop_Invariant
           (Count_Active_Up_To (T_After, Is_Local, I) =
              Count_Active_Up_To (T_Before, Is_Local, I));
      end loop;
   end Lemma_Same_Shape_Same_Count;

   procedure Lemma_Single_Slot_Count_Delta
     (T_Before : Stream_Table;
      T_After  : Stream_Table;
      Slot     : Stream_Slot_Index;
      Is_Local : Boolean)
     with Ghost,
          Pre  => T_Before.Role = T_After.Role
                  and then
                    (for all I in Stream_Slot_Index =>
                       (if I /= Slot then
                          T_After.Entries (I) = T_Before.Entries (I))),
          Post =>
            Count_Active_For (T_After, Is_Local) =
              Count_Active_For (T_Before, Is_Local)
              - Is_Slot_Active_For (T_Before, Slot, Is_Local)
              + Is_Slot_Active_For (T_After, Slot, Is_Local);

   procedure Lemma_Single_Slot_Count_Delta
     (T_Before : Stream_Table;
      T_After  : Stream_Table;
      Slot     : Stream_Slot_Index;
      Is_Local : Boolean)
   is
   begin
      for I in 1 .. Max_Tracked_Streams loop
         pragma Loop_Invariant
           (if I < Slot then
              Count_Active_Up_To (T_After, Is_Local, I) =
                Count_Active_Up_To (T_Before, Is_Local, I)
            else
              Count_Active_Up_To (T_After, Is_Local, I)
                + Is_Slot_Active_For (T_Before, Slot, Is_Local) =
              Count_Active_Up_To (T_Before, Is_Local, I)
                + Is_Slot_Active_For (T_After, Slot, Is_Local));
      end loop;
   end Lemma_Single_Slot_Count_Delta;

   procedure Transition_On_Recv
     (Current             : Stream_State;
      Frame_Type          : Frame_Type_Code;
      End_Stream          : Boolean;
      Stream              : Non_Zero_Stream_ID;
      Role                : Endpoint_Role;
      Closed_By_Local_RST : Boolean;
      Next                : out Stream_State;
      Status              : out Protocol_Status)
   is
   begin
      Next := Current;

      --  RFC 9113 Section 5.1 & 6.3: PRIORITY is permitted in all states.
      if Frame_Type = Frame_Priority then
         Status := Status_OK;
         return;
      end if;

      case Current is
         when Idle =>
            if Frame_Type = Frame_Headers
              and then Role = Server
              and then Is_Client_Stream_ID (Stream)
            then
               Next := (if End_Stream then Half_Closed_Remote else Open);
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Reserved_Local =>
            if Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type = Frame_Window_Update then
               Next := Reserved_Local;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Reserved_Remote =>
            if Frame_Type = Frame_Headers then
               Next := (if End_Stream then Closed else Half_Closed_Local);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Open =>
            if Frame_Type in Frame_Data | Frame_Headers then
               Next := (if End_Stream then Half_Closed_Remote else Open);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type in Frame_Window_Update | Frame_Push_Promise then
               Next := Open;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Half_Closed_Local =>
            if Frame_Type in Frame_Data | Frame_Headers then
               Next := (if End_Stream then Closed else Half_Closed_Local);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type in Frame_Window_Update | Frame_Push_Promise then
               Next := Half_Closed_Local;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Half_Closed_Remote =>
            if Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type = Frame_Window_Update then
               Next := Half_Closed_Remote;
               Status := Status_OK;
            else
               Status := Make_Stream_Error (Stream, Err_Stream_Closed);
            end if;

         when Closed =>
            if Frame_Type in Frame_Window_Update | Frame_RST_Stream
              or else Closed_By_Local_RST
            then
               Next := Closed;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Stream_Closed);
            end if;
      end case;
   end Transition_On_Recv;

   procedure Transition_On_Send
     (Current    : Stream_State;
      Frame_Type : Frame_Type_Code;
      End_Stream : Boolean;
      Stream     : Non_Zero_Stream_ID;
      Role       : Endpoint_Role;
      Next       : out Stream_State;
      Status     : out Protocol_Status)
   is
   begin
      Next := Current;

      if Frame_Type = Frame_Priority then
         Status := Status_OK;
         return;
      end if;

      case Current is
         when Idle =>
            if Frame_Type = Frame_Headers
              and then Role = Client
              and then Is_Client_Stream_ID (Stream)
            then
               Next := (if End_Stream then Half_Closed_Local else Open);
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Reserved_Local =>
            if Frame_Type = Frame_Headers then
               Next := (if End_Stream then Closed else Half_Closed_Remote);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Reserved_Remote =>
            if Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type = Frame_Window_Update then
               Next := Reserved_Remote;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Open =>
            if Frame_Type in Frame_Data | Frame_Headers then
               Next := (if End_Stream then Half_Closed_Local else Open);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type in Frame_Window_Update | Frame_Push_Promise then
               Next := Open;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Half_Closed_Local =>
            if Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type = Frame_Window_Update then
               Next := Half_Closed_Local;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Half_Closed_Remote =>
            if Frame_Type in Frame_Data | Frame_Headers then
               Next := (if End_Stream then Closed else Half_Closed_Remote);
               Status := Status_OK;
            elsif Frame_Type = Frame_RST_Stream then
               Next := Closed;
               Status := Status_OK;
            elsif Frame_Type in Frame_Window_Update | Frame_Push_Promise then
               Next := Half_Closed_Remote;
               Status := Status_OK;
            else
               Status := Make_Connection_Error (Err_Protocol_Error);
            end if;

         when Closed =>
            Status := Make_Connection_Error (Err_Stream_Closed);
      end case;
   end Transition_On_Send;

   procedure Transition_On_Push_Promise_Target
     (Target_State : Stream_State;
      Is_Send      : Boolean;
      Next         : out Stream_State;
      Status       : out Protocol_Status)
   is
   begin
      if Target_State /= Idle then
         Next := Target_State;
         Status := Make_Connection_Error (Err_Protocol_Error);
      elsif Is_Send then
         Next := Reserved_Local;
         Status := Status_OK;
      else
         Next := Reserved_Remote;
         Status := Status_OK;
      end if;
   end Transition_On_Push_Promise_Target;

   function Init_Table (Role : Endpoint_Role) return Stream_Table is
      T : Stream_Table;
   begin
      T.Role := Role;
      Lemma_Zero_Active_Init (T, True);
      Lemma_Zero_Active_Init (T, False);
      return T;
   end Init_Table;

   procedure Find_Slot
     (T     : Stream_Table;
      ID    : Non_Zero_Stream_ID;
      Found : out Boolean;
      Index : out Stream_Slot_Index)
   is
   begin
      for I in Stream_Slot_Index loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 =>
              not T.Entries (J).In_Use or else T.Entries (J).ID /= ID);
         if T.Entries (I).In_Use and then T.Entries (I).ID = ID then
            Found := True;
            Index := I;
            return;
         end if;
      end loop;
      Found := False;
      Index := 1;
   end Find_Slot;

   function Lookup_State
     (T  : Stream_Table;
      ID : Non_Zero_Stream_ID) return Stream_State
   is
      Found : Boolean;
      Idx   : Stream_Slot_Index;
   begin
      Find_Slot (T, ID, Found, Idx);
      if Found then
         return T.Entries (Idx).State;
      end if;

      if Is_Local_Initiated (T.Role, ID) then
         if ID <= T.Last_Local_Stream_ID then
            return Closed;
         end if;
      elsif ID <= T.Last_Peer_Stream_ID then
         return Closed;
      end if;

      return Idle;
   end Lookup_State;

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
   is
      Is_Local     : constant Boolean := Is_Local_Initiated (T.Role, ID);
      Current_Used : Stream_Count_Type;
      Free_Found   : Boolean := False;
      Free_Slot    : Stream_Slot_Index := 1;
      T_Before     : constant Stream_Table := T with Ghost;
   begin
      Slot := 1;

      if Is_Local then
         if ID <= T.Last_Local_Stream_ID then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
         Current_Used := T.Active_Local_Count;
      else
         if ID <= T.Last_Peer_Stream_ID then
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
         Current_Used := T.Active_Peer_Count;
      end if;

      --  Advance highest initiated stream ID so skipped or refused IDs
      --  immediately transition from idle to closed (Section 5.1.1).
      if Is_Local then
         T.Last_Local_Stream_ID := ID;
      else
         T.Last_Peer_Stream_ID := ID;
      end if;

      --  RFC 9113 Section 5.1.2: Enforce SETTINGS_MAX_CONCURRENT_STREAMS.
      if Is_Active_For_Concurrency (Initial_State)
        and then Has_Max_Concurrent
        and then UInt32 (Current_Used) >= Max_Concurrent
      then
         Lemma_Same_Shape_Same_Count (T_Before, T, True);
         Lemma_Same_Shape_Same_Count (T_Before, T, False);
         Status := Make_Stream_Error (ID, Err_Refused_Stream);
         return;
      end if;

      --  Locate an unused slot, or reclaim a Closed slot if all are occupied.
      for I in Stream_Slot_Index loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 => T.Entries (J).In_Use);
         if not T.Entries (I).In_Use then
            Free_Found := True;
            Free_Slot := I;
            exit;
         end if;
      end loop;

      if not Free_Found then
         for I in Stream_Slot_Index loop
            pragma Loop_Invariant
              (for all J in 1 .. I - 1 =>
                 T.Entries (J).In_Use and then T.Entries (J).State /= Closed);
            if T.Entries (I).State = Closed then
               Free_Found := True;
               Free_Slot := I;
               exit;
            end if;
         end loop;
      end if;

      if not Free_Found then
         Lemma_Same_Shape_Same_Count (T_Before, T, True);
         Lemma_Same_Shape_Same_Count (T_Before, T, False);
         Status := Make_Stream_Error (ID, Err_Refused_Stream);
         return;
      end if;

      --  Ensure ID does not already exist in any active slot.
      declare
         Dup_Found : Boolean;
         Dup_Idx   : Stream_Slot_Index;
      begin
         Find_Slot (T, ID, Dup_Found, Dup_Idx);
         if Dup_Found and then Dup_Idx /= Free_Slot then
            Lemma_Same_Shape_Same_Count (T_Before, T, True);
            Lemma_Same_Shape_Same_Count (T_Before, T, False);
            Status := Make_Connection_Error (Err_Protocol_Error);
            return;
         end if;
      end;

      pragma Assert
        (not T_Before.Entries (Free_Slot).In_Use
         or else not Is_Active_For_Concurrency
                       (T_Before.Entries (Free_Slot).State));
      Lemma_Active_Bounds_At_Slot (T_Before, Free_Slot, True);
      Lemma_Active_Bounds_At_Slot (T_Before, Free_Slot, False);

      T.Entries (Free_Slot) :=
        (In_Use                   => True,
         ID                       => ID,
         State                    => Initial_State,
         Send_Window              => Initial_Send_Window,
         Recv_Window              => Initial_Recv_Window,
         Closed_By_Local_RST      => False,
         Recv_Phase               => Expect_Initial_Headers,
         Send_Phase               => Expect_Initial_Headers,
         Has_Expected_Content_Len => False,
         Expected_Content_Len     => 0,
         Received_Data_Bytes      => 0,
         Sent_Data_Bytes          => 0,
         Expects_No_Body          => False,
         Is_Connect_Tunnel        => False);

      if Is_Active_For_Concurrency (Initial_State) then
         if Is_Local then
            T.Active_Local_Count := T.Active_Local_Count + 1;
         else
            T.Active_Peer_Count := T.Active_Peer_Count + 1;
         end if;
      end if;

      Lemma_Single_Slot_Count_Delta (T_Before, T, Free_Slot, True);
      Lemma_Single_Slot_Count_Delta (T_Before, T, Free_Slot, False);

      Slot := Free_Slot;
      Status := Status_OK;
   end Open_New_Stream;

   procedure Set_Stream_State
     (T                   : in out Stream_Table;
      Slot                : Stream_Slot_Index;
      New_State           : Stream_State;
      Closed_By_Local_RST : Boolean := False)
   is
      T_Before   : constant Stream_Table := T with Ghost;
      Was_Active : constant Boolean :=
        Is_Active_For_Concurrency (T.Entries (Slot).State);
      Now_Active : constant Boolean := Is_Active_For_Concurrency (New_State);
      Is_Local   : constant Boolean :=
        Is_Local_Initiated (T.Role, T.Entries (Slot).ID);
   begin
      Lemma_Active_Bounds_At_Slot (T_Before, Slot, True);
      Lemma_Active_Bounds_At_Slot (T_Before, Slot, False);

      T.Entries (Slot).State := New_State;
      if New_State = Closed and then Closed_By_Local_RST then
         T.Entries (Slot).Closed_By_Local_RST := True;
      end if;

      if Was_Active and then not Now_Active then
         if Is_Local then
            T.Active_Local_Count := T.Active_Local_Count - 1;
         else
            T.Active_Peer_Count := T.Active_Peer_Count - 1;
         end if;
      elsif not Was_Active and then Now_Active then
         if Is_Local then
            T.Active_Local_Count := T.Active_Local_Count + 1;
         else
            T.Active_Peer_Count := T.Active_Peer_Count + 1;
         end if;
      end if;

      Lemma_Single_Slot_Count_Delta (T_Before, T, Slot, True);
      Lemma_Single_Slot_Count_Delta (T_Before, T, Slot, False);
   end Set_Stream_State;

   procedure Adjust_All_Send_Windows
     (T           : in out Stream_Table;
      Old_Initial : UInt31;
      New_Initial : UInt31;
      Status      : out Protocol_Status)
   is
      T_Before  : constant Stream_Table := T with Ghost;
      Step_Stat : Protocol_Status;
   begin
      for I in Stream_Slot_Index loop
         pragma Loop_Invariant
           (for all J in Stream_Slot_Index =>
              T.Entries (J).In_Use = T_Before.Entries (J).In_Use
              and then T.Entries (J).ID = T_Before.Entries (J).ID
              and then T.Entries (J).State = T_Before.Entries (J).State);

         if T.Entries (I).In_Use
           and then T.Entries (I).State in Open | Half_Closed_Remote
         then
            Adjust_Stream_Window_On_Settings
              (T.Entries (I).Send_Window, Old_Initial, New_Initial,
               Step_Stat);
            if not Is_OK (Step_Stat) then
               Status := Step_Stat;
               Lemma_Same_Shape_Same_Count (T_Before, T, True);
               Lemma_Same_Shape_Same_Count (T_Before, T, False);
               return;
            end if;
         end if;
      end loop;

      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
      Status := Status_OK;
   end Adjust_All_Send_Windows;

   procedure Apply_Slot_Send_Window_Update
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      Apply_Stream_Window_Update
        (T.Entries (Slot).ID, T.Entries (Slot).Send_Window, Increment,
         Status);
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Apply_Slot_Send_Window_Update;

   procedure Apply_Slot_Recv_Window_Update
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      Apply_Stream_Window_Update
        (T.Entries (Slot).ID, T.Entries (Slot).Recv_Window, Increment,
         Status);
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Apply_Slot_Recv_Window_Update;

   procedure Consume_Slot_Recv_Window
     (T           : in out Stream_Table;
      Slot        : Stream_Slot_Index;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      Consume_Recv_Stream_Window
        (T.Entries (Slot).ID, T.Entries (Slot).Recv_Window, Payload_Len,
         Status);
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Consume_Slot_Recv_Window;

   procedure Consume_Slot_Send_Windows
     (T           : in out Stream_Table;
      Slot        : Stream_Slot_Index;
      Conn_Win    : in out Connection_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      Consume_Send_Windows
        (Conn_Win, T.Entries (Slot).Send_Window, Payload_Len, Status);
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Consume_Slot_Send_Windows;

   procedure Set_Slot_Recv_Data_Progress
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      New_Bytes : UInt32;
      New_Phase : Message_Phase)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      T.Entries (Slot).Received_Data_Bytes := New_Bytes;
      T.Entries (Slot).Recv_Phase          := New_Phase;
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Set_Slot_Recv_Data_Progress;

   procedure Set_Slot_Recv_Headers_Info
     (T               : in out Stream_Table;
      Slot            : Stream_Slot_Index;
      Is_Connect      : Boolean;
      Expects_No_Body : Boolean;
      Has_CL          : Boolean;
      Expected_CL     : UInt32;
      New_Phase       : Message_Phase)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      T.Entries (Slot).Is_Connect_Tunnel        := Is_Connect;
      T.Entries (Slot).Expects_No_Body          := Expects_No_Body;
      T.Entries (Slot).Has_Expected_Content_Len := Has_CL;
      T.Entries (Slot).Expected_Content_Len     := Expected_CL;
      T.Entries (Slot).Recv_Phase               := New_Phase;
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Set_Slot_Recv_Headers_Info;

   procedure Set_Slot_Send_Headers_Info
     (T               : in out Stream_Table;
      Slot            : Stream_Slot_Index;
      Is_Connect      : Boolean;
      Expects_No_Body : Boolean;
      New_Phase       : Message_Phase)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      T.Entries (Slot).Is_Connect_Tunnel := Is_Connect;
      T.Entries (Slot).Expects_No_Body   := Expects_No_Body;
      T.Entries (Slot).Send_Phase        := New_Phase;
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Set_Slot_Send_Headers_Info;

   procedure Set_Slot_Send_Phase
     (T         : in out Stream_Table;
      Slot      : Stream_Slot_Index;
      New_Phase : Message_Phase)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      T.Entries (Slot).Send_Phase := New_Phase;
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Set_Slot_Send_Phase;

   procedure Set_Slot_Expects_No_Body
     (T     : in out Stream_Table;
      Slot  : Stream_Slot_Index;
      Value : Boolean)
   is
      T_Before : constant Stream_Table := T with Ghost;
   begin
      T.Entries (Slot).Expects_No_Body := Value;
      Lemma_Same_Shape_Same_Count (T_Before, T, True);
      Lemma_Same_Shape_Same_Count (T_Before, T, False);
   end Set_Slot_Expects_No_Body;

end HTTP2.Streams;
