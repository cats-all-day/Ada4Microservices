--  RFC 9113 Section 6.5 & 4.3.1: HTTP/2 settings state, ordered
--  validation/application, and ACK synchronization queue.

with Interfaces;
with HTTP2.Types;  use HTTP2.Types;
with HTTP2.Frames; use HTTP2.Frames;

package HTTP2.Settings
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;

   type Settings_State is record
      Header_Table_Size          : UInt32         := Default_Header_Table_Size;
      Enable_Push                : Boolean        := True;
      Has_Max_Concurrent_Streams : Boolean        := False;
      Max_Concurrent_Streams     : UInt32         := 0;
      Initial_Window_Size        : UInt31         :=
        Default_Initial_Window_Size;
      Max_Frame_Size_Val         : Max_Frame_Size := Default_Max_Frame_Size;
      Has_Max_Header_List_Size   : Boolean        := False;
      Max_Header_List_Size       : UInt32         := 0;
   end record;

   --  RFC 9113 Section 6.5.2: For a server, SETTINGS_ENABLE_PUSH starts
   --  effectively disabled (0).
   function Default_Settings (Role : Endpoint_Role) return Settings_State is
     (Header_Table_Size          => Default_Header_Table_Size,
      Enable_Push                => (Role = Client),
      Has_Max_Concurrent_Streams => False,
      Max_Concurrent_Streams     => 0,
      Initial_Window_Size        => Default_Initial_Window_Size,
      Max_Frame_Size_Val         => Default_Max_Frame_Size,
      Has_Max_Header_List_Size   => False,
      Max_Header_List_Size       => 0);

   --  Apply a single decoded setting from a peer whose role is Peer_Role.
   procedure Apply_Setting
     (State      : in out Settings_State;
      Peer_Role  : Endpoint_Role;
      Entry_Item : Setting_Entry;
      Status     : out Protocol_Status)
     with Contract_Cases =>
       (Entry_Item.ID = Settings_Header_Table_Size =>
          Is_OK (Status)
          and then State =
            (State'Old with delta Header_Table_Size => Entry_Item.Value),
        Entry_Item.ID = Settings_Enable_Push
        and then (Entry_Item.Value > 1
                  or else (Peer_Role = Server
                           and then Entry_Item.Value = 1)) =>
          Status = Make_Connection_Error (Err_Protocol_Error)
          and then State = State'Old,
        Entry_Item.ID = Settings_Enable_Push
        and then Entry_Item.Value <= 1
        and then (Peer_Role = Client or else Entry_Item.Value = 0) =>
          Is_OK (Status)
          and then State =
            (State'Old with delta Enable_Push => (Entry_Item.Value = 1)),
        Entry_Item.ID = Settings_Max_Concurrent_Streams =>
          Is_OK (Status)
          and then State =
            (State'Old with delta
               Has_Max_Concurrent_Streams => True,
               Max_Concurrent_Streams     => Entry_Item.Value),
        Entry_Item.ID = Settings_Initial_Window_Size
        and then Entry_Item.Value > UInt32 (Max_Window_Size) =>
          Status = Make_Connection_Error (Err_Flow_Control_Error)
          and then State = State'Old,
        Entry_Item.ID = Settings_Initial_Window_Size
        and then Entry_Item.Value <= UInt32 (Max_Window_Size) =>
          Is_OK (Status)
          and then State =
            (State'Old with delta
               Initial_Window_Size => UInt31 (Entry_Item.Value)),
        Entry_Item.ID = Settings_Max_Frame_Size
        and then (Entry_Item.Value < UInt32 (Min_Max_Frame_Size)
                  or else Entry_Item.Value > UInt32 (Max_Max_Frame_Size)) =>
          Status = Make_Connection_Error (Err_Protocol_Error)
          and then State = State'Old,
        Entry_Item.ID = Settings_Max_Frame_Size
        and then Entry_Item.Value >= UInt32 (Min_Max_Frame_Size)
        and then Entry_Item.Value <= UInt32 (Max_Max_Frame_Size) =>
          Is_OK (Status)
          and then State =
            (State'Old with delta
               Max_Frame_Size_Val => Max_Frame_Size (Entry_Item.Value)),
        Entry_Item.ID = Settings_Max_Header_List_Size =>
          Is_OK (Status)
          and then State =
            (State'Old with delta
               Has_Max_Header_List_Size => True,
               Max_Header_List_Size     => Entry_Item.Value),
        others =>
          Is_OK (Status) and then State = State'Old);

   type Settings_Apply_Result is record
      Status                     : Protocol_Status := Status_OK;
      Initial_Window_Changed     : Boolean         := False;
      Old_Initial_Window         : UInt31          :=
        Default_Initial_Window_Size;
      New_Initial_Window         : UInt31          :=
        Default_Initial_Window_Size;
      Header_Table_Size_Changed  : Boolean         := False;
      Min_Header_Table_Size_Seen : UInt32          :=
        Default_Header_Table_Size;
   end record;

   --  RFC 9113 Section 6.5.3: Process settings strictly in appearance order.
   procedure Apply_Settings_Payload
     (State     : in out Settings_State;
      Peer_Role : Endpoint_Role;
      Payload   : Octet_Array;
      Result    : out Settings_Apply_Result)
     with Pre  => Payload'Length <= Natural (Max_Max_Frame_Size)
                  and then Payload'Length mod Setting_Entry_Size = 0,
          Post =>
            (if Is_OK (Result.Status) then
               Result.New_Initial_Window = State.Initial_Window_Size
               and then Result.Old_Initial_Window =
                 State'Old.Initial_Window_Size
               and then Result.Initial_Window_Changed =
                 (State.Initial_Window_Size /= State'Old.Initial_Window_Size)
             else
               Result.Status.Scope = Connection_Error);

   --  RFC 9113 Section 6.5.3 & 4.3.1: Bounded FIFO tracking unacknowledged
   --  outbound SETTINGS snapshots awaiting peer SETTINGS ACK.
   Max_Pending_Settings : constant := 16;
   subtype Pending_Index is Positive range 1 .. Max_Pending_Settings;
   subtype Pending_Count_Type is Natural range 0 .. Max_Pending_Settings;
   type Settings_Snapshot_Array is array (Pending_Index) of Settings_State;

   type Settings_Sync_Queue is record
      Items : Settings_Snapshot_Array :=
        [others => Default_Settings (Client)];
      Count : Pending_Count_Type := 0;
   end record;

   function Pending_Count (Q : Settings_Sync_Queue) return Pending_Count_Type
   is (Q.Count);

   function Has_Pending (Q : Settings_Sync_Queue) return Boolean is
     (Q.Count > 0);

   function Is_Full (Q : Settings_Sync_Queue) return Boolean is
     (Q.Count = Max_Pending_Settings);

   procedure Enqueue_Pending
     (Q        : in out Settings_Sync_Queue;
      Snapshot : Settings_State;
      OK       : out Boolean)
     with Post =>
       (if not Is_Full (Q'Old) then
          OK
          and then Pending_Count (Q) = Pending_Count (Q'Old) + 1
          and then Q.Items (Q.Count) = Snapshot
          and then
            (for all I in 1 .. Q'Old.Count =>
               Q.Items (I) = Q'Old.Items (I))
        else
          not OK and then Q = Q'Old);

   procedure Acknowledge_Oldest
     (Q                : in out Settings_Sync_Queue;
      Applied_Settings : out Settings_State;
      Status           : out Protocol_Status)
     with Post =>
       (if Has_Pending (Q'Old) then
          Is_OK (Status)
          and then Applied_Settings = Q'Old.Items (1)
          and then Pending_Count (Q) = Pending_Count (Q'Old) - 1
          and then
            (for all I in 1 .. Q.Count =>
               Q.Items (I) = Q'Old.Items (I + 1))
        else
          Status = Make_Connection_Error (Err_Protocol_Error)
          and then Q = Q'Old);

   type Setting_Entry_Array is array (Positive range <>) of Setting_Entry;

   procedure Encode_Settings_Payload
     (Entries : Setting_Entry_Array;
      Output  : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Entries'Length <= Natural (Max_Max_Frame_Size)
                    / Setting_Entry_Size
                  and then Output'Length >=
                    Entries'Length * Setting_Entry_Size,
          Post => Out_Len = Entries'Length * Setting_Entry_Size;

end HTTP2.Settings;
