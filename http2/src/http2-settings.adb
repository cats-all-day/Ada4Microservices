package body HTTP2.Settings
  with SPARK_Mode => On
is
   procedure Apply_Setting
     (State      : in out Settings_State;
      Peer_Role  : Endpoint_Role;
      Entry_Item : Setting_Entry;
      Status     : out Protocol_Status)
   is
   begin
      case Entry_Item.ID is
         when Settings_Header_Table_Size =>
            State.Header_Table_Size := Entry_Item.Value;
            Status := Status_OK;

         when Settings_Enable_Push =>
            if Entry_Item.Value > 1
              or else (Peer_Role = Server and then Entry_Item.Value = 1)
            then
               Status := Make_Connection_Error (Err_Protocol_Error);
            else
               State.Enable_Push := (Entry_Item.Value = 1);
               Status := Status_OK;
            end if;

         when Settings_Max_Concurrent_Streams =>
            State.Has_Max_Concurrent_Streams := True;
            State.Max_Concurrent_Streams := Entry_Item.Value;
            Status := Status_OK;

         when Settings_Initial_Window_Size =>
            if Entry_Item.Value > UInt32 (Max_Window_Size) then
               Status := Make_Connection_Error (Err_Flow_Control_Error);
            else
               State.Initial_Window_Size := UInt31 (Entry_Item.Value);
               Status := Status_OK;
            end if;

         when Settings_Max_Frame_Size =>
            if Entry_Item.Value < UInt32 (Min_Max_Frame_Size)
              or else Entry_Item.Value > UInt32 (Max_Max_Frame_Size)
            then
               Status := Make_Connection_Error (Err_Protocol_Error);
            else
               State.Max_Frame_Size_Val := Max_Frame_Size (Entry_Item.Value);
               Status := Status_OK;
            end if;

         when Settings_Max_Header_List_Size =>
            State.Has_Max_Header_List_Size := True;
            State.Max_Header_List_Size := Entry_Item.Value;
            Status := Status_OK;

         when others =>
            --  RFC 9113 Section 6.5.2: Unknown settings MUST be ignored.
            Status := Status_OK;
      end case;
   end Apply_Setting;

   procedure Apply_Settings_Payload
     (State     : in out Settings_State;
      Peer_Role : Endpoint_Role;
      Payload   : Octet_Array;
      Result    : out Settings_Apply_Result)
   is
      Old_Win   : constant UInt31 := State.Initial_Window_Size;
      Old_Table : constant UInt32 := State.Header_Table_Size;
      Min_Table : UInt32 := State.Header_Table_Size;
      Table_Chg : Boolean := False;
      Offset    : Natural := 0;
      Item      : Setting_Entry;
      Step_Stat : Protocol_Status;
   begin
      Result :=
        (Status                     => Status_OK,
         Initial_Window_Changed     => False,
         Old_Initial_Window         => Old_Win,
         New_Initial_Window         => Old_Win,
         Header_Table_Size_Changed  => False,
         Min_Header_Table_Size_Seen => Old_Table);

      while Offset < Payload'Length loop
         pragma Loop_Invariant (Offset <= Payload'Length);
         pragma Loop_Invariant (Offset mod Setting_Entry_Size = 0);
         pragma Loop_Variant (Decreases => Payload'Length - Offset);

         Item :=
           Decode_Setting
             (Payload
                (Payload'First + Offset ..
                   Payload'First + Offset + Setting_Entry_Size - 1));
         Apply_Setting (State, Peer_Role, Item, Step_Stat);
         if not Is_OK (Step_Stat) then
            Result.Status := Step_Stat;
            return;
         end if;

         if Item.ID = Settings_Header_Table_Size then
            Table_Chg := True;
            if Item.Value < Min_Table then
               Min_Table := Item.Value;
            end if;
         end if;

         Offset := Offset + Setting_Entry_Size;
      end loop;

      Result :=
        (Status                     => Status_OK,
         Initial_Window_Changed     => State.Initial_Window_Size /= Old_Win,
         Old_Initial_Window         => Old_Win,
         New_Initial_Window         => State.Initial_Window_Size,
         Header_Table_Size_Changed  =>
           Table_Chg and then (State.Header_Table_Size /= Old_Table
                               or else Min_Table < Old_Table),
         Min_Header_Table_Size_Seen => Min_Table);
   end Apply_Settings_Payload;

   procedure Enqueue_Pending
     (Q        : in out Settings_Sync_Queue;
      Snapshot : Settings_State;
      OK       : out Boolean)
   is
   begin
      if Q.Count = Max_Pending_Settings then
         OK := False;
         return;
      end if;

      Q.Count := Q.Count + 1;
      Q.Items (Q.Count) := Snapshot;
      OK := True;
   end Enqueue_Pending;

   procedure Acknowledge_Oldest
     (Q                : in out Settings_Sync_Queue;
      Applied_Settings : out Settings_State;
      Status           : out Protocol_Status)
   is
   begin
      if Q.Count = 0 then
         Applied_Settings := Default_Settings (Client);
         Status := Make_Connection_Error (Err_Protocol_Error);
         return;
      end if;

      Applied_Settings := Q.Items (1);
      for I in 1 .. Q.Count - 1 loop
         Q.Items (I) := Q.Items (I + 1);
         pragma Loop_Invariant
           (for all J in 1 .. I => Q.Items (J) = Q'Loop_Entry.Items (J + 1));
      end loop;
      Q.Count := Q.Count - 1;
      Status := Status_OK;
   end Acknowledge_Oldest;

   procedure Encode_Settings_Payload
     (Entries : Setting_Entry_Array;
      Output  : out Octet_Array;
      Out_Len : out Natural)
   is
      Pos : Natural := 0;
   begin
      Output := [others => 0];
      for I in Entries'Range loop
         pragma Loop_Invariant
           (Pos = (I - Entries'First) * Setting_Entry_Size);
         pragma Loop_Invariant
           (Pos + Setting_Entry_Size <= Output'Length);

         Encode_Setting
           (Entries (I),
            Output
              (Output'First + Pos ..
                 Output'First + Pos + Setting_Entry_Size - 1));
         Pos := Pos + Setting_Entry_Size;
      end loop;
      Out_Len := Pos;
   end Encode_Settings_Payload;

end HTTP2.Settings;
