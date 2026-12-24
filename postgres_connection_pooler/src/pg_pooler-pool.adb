--  Implementation of PG_Pooler.Pool Sans-I/O transaction-mode connection
--  pooler state machine.

with PG_Wire.Backend;  use PG_Wire.Backend;
with PG_Wire.Frontend; use PG_Wire.Frontend;
with PG_Pooler.Wire;   use PG_Pooler.Wire;

package body PG_Pooler.Pool
  with SPARK_Mode => On
is

   procedure Find_Free_Client_Slot
     (Pool   : Pool_State;
      Found  : out Boolean;
      Client : out Client_Id)
     with Pre  => Pool_Invariant (Pool),
          Post => (if Found then
                     Client <= Pool.Config.Client_Cap
                     and then Pool.Clients (Client).State = Client_Free
                     and then not Pool.Clients (Client).Has_Server
                   else
                     (for all C in Client_Id =>
                        Pool.Clients (C).State /= Client_Free
                        or else C > Pool.Config.Client_Cap));

   procedure Find_Free_Server_Slot
     (Pool   : Pool_State;
      Found  : out Boolean;
      Server : out Server_Id)
     with Pre  => Pool_Invariant (Pool),
          Post => (if Found then
                     Server <= Pool.Config.Server_Cap
                     and then Pool.Servers (Server).State = Server_Free
                     and then not Pool.Servers (Server).Has_Client
                   else
                     (for all S in Server_Id =>
                        Pool.Servers (S).State /= Server_Free
                        or else S > Pool.Config.Server_Cap));

   procedure Find_Idle_Server
     (Pool   : Pool_State;
      Found  : out Boolean;
      Server : out Server_Id)
     with Pre  => Pool_Invariant (Pool),
          Post => (if Found then
                     Server <= Pool.Config.Server_Cap
                     and then Pool.Servers (Server).State = Server_Idle
                     and then not Pool.Servers (Server).Has_Client
                     and then Pool.Servers (Server).Tx_Status = Tx_Idle
                     and then Pool.Servers (Server).Pending_Ready = 0
                     and then not Pool.Servers (Server).Has_Unsynced_Extended
                     and then Pool.Servers (Server).Copy = Copy_None
                   else
                     (for all S in Server_Id =>
                        Pool.Servers (S).State /= Server_Idle));

   procedure Link_Idle_Server_To_Client
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Server : Server_Id)
     with Pre  => Pool_Invariant (Pool)
                  and then Client <= Pool.Config.Client_Cap
                  and then Server <= Pool.Config.Server_Cap
                  and then Pool.Clients (Client).State = Client_Idle
                  and then Pool.Servers (Server).State = Server_Idle
                  and then Pool.Wait_Queue.Count = 0,
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Pool.Clients (Client).State = Client_Assigned
                  and then Pool.Clients (Client).Has_Server
                  and then Pool.Clients (Client).Server = Server
                  and then Pool.Servers (Server).State = Server_Assigned
                  and then Pool.Servers (Server).Has_Client
                  and then Pool.Servers (Server).Client = Client
                  and then Pool.Servers (Server).Tx_Status = Tx_Idle
                  and then Pool.Servers (Server).Pending_Ready = 0
                  and then not Pool.Servers (Server).Has_Unsynced_Extended
                  and then Pool.Servers (Server).Copy = Copy_None
                  and then Pool.Wait_Queue = Pool.Wait_Queue'Old
                  and then
                    (for all S in Server_Id =>
                       (if S /= Server then
                          Pool.Servers (S) = Pool.Servers'Old (S)));

   procedure Taint_Assigned_Pair
     (Pool             : in out Pool_State;
      Server           : Server_Id;
      New_Client_State : Client_State)
     with Pre  => Pool_Invariant (Pool)
                  and then Pool.Servers (Server).State = Server_Assigned
                  and then New_Client_State in
                             Client_Terminated | Client_Errored,
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Pool.Servers (Server).State = Server_Tainted
                  and then not Pool.Servers (Server).Has_Client
                  and then
                    Pool.Clients (Pool.Servers'Old (Server).Client).State =
                      New_Client_State
                  and then
                    not Pool.Clients (Pool.Servers'Old (Server).Client)
                          .Has_Server
                  and then Pool.Wait_Queue = Pool.Wait_Queue'Old
                  and then
                    (for all S in Server_Id =>
                       (if S /= Server then
                          Pool.Servers (S) = Pool.Servers'Old (S)));

   procedure Release_Server_And_Dispatch
     (Pool        : in out Pool_State;
      Server      : Server_Id;
      Prev_Client : out Client_Id;
      Wakeup      : out Wakeup_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then Pool.Servers (Server).State = Server_Assigned
                  and then Pool.Servers (Server).Copy = Copy_None,
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Prev_Client = Pool.Servers'Old (Server).Client
                  and then Pool.Clients (Prev_Client).State = Client_Idle
                  and then not Pool.Clients (Prev_Client).Has_Server
                  and then
                    (if Pool.Wait_Queue'Old.Count > 0 then
                       Wakeup.Has_Woken_Client
                       and then Wakeup.Woken_Client =
                                  Element_At (Pool.Wait_Queue'Old, 0)
                       and then Pool.Servers (Server).State = Server_Assigned
                       and then Pool.Servers (Server).Client =
                                  Wakeup.Woken_Client
                       and then Pool.Servers (Server).Tx_Status = Tx_Idle
                       and then Pool.Servers (Server).Pending_Ready = 0
                       and then not Pool.Servers (Server).Has_Unsynced_Extended
                       and then Pool.Servers (Server).Copy = Copy_None
                       and then Pool.Clients (Wakeup.Woken_Client).State =
                                  Client_Assigned
                       and then Pool.Clients (Wakeup.Woken_Client).Server =
                                  Server
                     else
                       not Wakeup.Has_Woken_Client
                       and then Pool.Servers (Server).State = Server_Idle
                       and then not Pool.Servers (Server).Has_Client)
                  and then
                    (for all S in Server_Id =>
                       (if S /= Server then
                          Pool.Servers (S) = Pool.Servers'Old (S)));

   procedure Commit_New_Server
     (Pool     : in out Pool_State;
      Slot     : Server_Id;
      Version  : Protocol_Version;
      Norm_Key : Cancel_Key;
      Wakeup   : out Wakeup_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then Slot <= Pool.Config.Server_Cap
                  and then Pool.Servers (Slot).State = Server_Free
                  and then Is_Supported_Version (Version)
                  and then Is_Valid_Cancel_Key (Norm_Key, Version),
          Post => Pool_Invariant (Pool)
                  and then Pool.Servers (Slot).Version = Version
                  and then Pool.Servers (Slot).Real_Key = Norm_Key
                  and then
                    (if Pool.Wait_Queue'Old.Count > 0 then
                       Wakeup.Has_Woken_Client
                       and then Wakeup.Woken_Client =
                                  Element_At (Pool.Wait_Queue'Old, 0)
                       and then Pool.Servers (Slot).State = Server_Assigned
                       and then Pool.Servers (Slot).Client =
                                  Wakeup.Woken_Client
                       and then Pool.Clients (Wakeup.Woken_Client).State =
                                  Client_Assigned
                       and then Pool.Clients (Wakeup.Woken_Client).Server =
                                  Slot
                     else
                       not Wakeup.Has_Woken_Client
                       and then Pool.Servers (Slot).State = Server_Idle);

   procedure Remove_Waiting_Client
     (Pool             : in out Pool_State;
      Client           : Client_Id;
      New_Client_State : Client_State)
     with Pre  => Pool_Invariant (Pool)
                  and then Client <= Pool.Config.Client_Cap
                  and then Pool.Clients (Client).State = Client_Waiting
                  and then New_Client_State in
                             Client_Terminated | Client_Errored,
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Pool.Clients (Client).State = New_Client_State
                  and then not Pool.Clients (Client).Has_Server
                  and then not Contains (Pool.Wait_Queue, Client)
                  and then Pool.Servers = Pool.Servers'Old;

   procedure Queue_Idle_Client
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Result : out Client_Step_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then Client <= Pool.Config.Client_Cap
                  and then Pool.Clients (Client).State = Client_Idle
                  and then
                    (for all S in Server_Id =>
                       Pool.Servers (S).State /= Server_Idle),
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Pool.Servers = Pool.Servers'Old
                  and then Result.Action in
                             Client_Act_Queued | Client_Act_Queue_Full
                  and then
                    (if Result.Action = Client_Act_Queued then
                       Result.Error = Pool_OK
                       and then not Result.Has_Target_Server
                       and then Pool.Clients (Client).State = Client_Waiting
                       and then Contains (Pool.Wait_Queue, Client)
                       and then Pool.Wait_Queue.Count =
                                  Pool.Wait_Queue'Old.Count + 1
                       and then Element_At
                                  (Pool.Wait_Queue,
                                   Pool.Wait_Queue'Old.Count) = Client);

   procedure Handle_Client_Idle_Frame
     (Pool       : in out Pool_State;
      Client     : Client_Id;
      Kind       : Frontend_Message_Kind;
      Total_Size : Byte_Count;
      Result     : out Client_Step_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then Client <= Pool.Config.Client_Cap
                  and then Pool.Clients (Client).State = Client_Idle
                  and then Kind not in FMsg_Unknown | FMsg_Terminate,
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then
                    (for all S in Server_Id =>
                       (if Pool.Servers'Old (S).State = Server_Assigned then
                          Pool.Servers (S).State /= Server_Idle))
                  and then
                    (if Result.Action = Client_Act_Forward_To_Server then
                       Result.Error = Pool_OK
                       and then Result.Has_Target_Server
                       and then Pool.Clients (Client).State = Client_Assigned
                       and then Pool.Clients (Client).Has_Server
                       and then Pool.Clients (Client).Server =
                                  Result.Target_Server
                       and then Pool.Servers (Result.Target_Server).State =
                                  Server_Assigned
                       and then Pool.Servers (Result.Target_Server).Client =
                                  Client
                     elsif Result.Action = Client_Act_Queued then
                       Result.Error = Pool_OK
                       and then not Result.Has_Target_Server
                       and then Pool.Clients (Client).State = Client_Waiting
                       and then Contains (Pool.Wait_Queue, Client)
                       and then Pool.Wait_Queue.Count =
                                  Pool.Wait_Queue'Old.Count + 1
                       and then Element_At
                                  (Pool.Wait_Queue,
                                   Pool.Wait_Queue'Old.Count) = Client);

   procedure Apply_Frontend_Frame_To_Server
     (S_Entry : in out Server_Entry;
      Kind    : Frontend_Message_Kind;
      Error   : out Pool_Error)
     with Pre  => Kind not in FMsg_Unknown | FMsg_Terminate,
          Post =>
            (if S_Entry.Copy'Old = Copy_None
               and then S_Entry.Pending_Ready'Old < Max_Pending_Ready
               and then Kind in FMsg_Query | FMsg_Parse | FMsg_Bind
                              | FMsg_Describe | FMsg_Execute | FMsg_Close
                              | FMsg_Flush | FMsg_Sync | FMsg_Function_Call
             then
               Error = Pool_OK)
            and then
              (if Error = Pool_OK then
                 S_Entry.State = S_Entry.State'Old
                 and then S_Entry.Has_Client = S_Entry.Has_Client'Old
                 and then S_Entry.Client = S_Entry.Client'Old
                 and then S_Entry.Version = S_Entry.Version'Old
                 and then S_Entry.Real_Key = S_Entry.Real_Key'Old
                 and then S_Entry.Tx_Status = S_Entry.Tx_Status'Old
               else
                 S_Entry = S_Entry'Old);

   procedure Find_Free_Client_Slot
     (Pool   : Pool_State;
      Found  : out Boolean;
      Client : out Client_Id)
   is
   begin
      Found  := False;
      Client := 1;
      for C in 1 .. Pool.Config.Client_Cap loop
         if Pool.Clients (C).State = Client_Free then
            Found  := True;
            Client := C;
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. C => Pool.Clients (K).State /= Client_Free);
      end loop;
   end Find_Free_Client_Slot;

   procedure Find_Free_Server_Slot
     (Pool   : Pool_State;
      Found  : out Boolean;
      Server : out Server_Id)
   is
   begin
      Found  := False;
      Server := 1;
      for S in 1 .. Pool.Config.Server_Cap loop
         if Pool.Servers (S).State = Server_Free then
            Found  := True;
            Server := S;
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. S => Pool.Servers (K).State /= Server_Free);
      end loop;
   end Find_Free_Server_Slot;

   procedure Find_Idle_Server
     (Pool   : Pool_State;
      Found  : out Boolean;
      Server : out Server_Id)
   is
   begin
      Found  := False;
      Server := 1;
      for S in 1 .. Pool.Config.Server_Cap loop
         if Pool.Servers (S).State = Server_Idle then
            Found  := True;
            Server := S;
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. S => Pool.Servers (K).State /= Server_Idle);
      end loop;
   end Find_Idle_Server;

   procedure Link_Idle_Server_To_Client
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Server : Server_Id)
   is
   begin
      pragma Assert
        (for all C2 in Client_Id =>
           not (Pool.Clients (C2).Has_Server
                and then Pool.Clients (C2).Server = Server));
      pragma Assert
        (for all S2 in Server_Id =>
           not (Pool.Servers (S2).Has_Client
                and then Pool.Servers (S2).Client = Client));

      Pool.Clients (Client).State      := Client_Assigned;
      Pool.Clients (Client).Has_Server := True;
      Pool.Clients (Client).Server     := Server;

      Pool.Servers (Server).State                 := Server_Assigned;
      Pool.Servers (Server).Has_Client            := True;
      Pool.Servers (Server).Client                := Client;
      Pool.Servers (Server).Tx_Status             := Tx_Idle;
      Pool.Servers (Server).Pending_Ready         := 0;
      Pool.Servers (Server).Has_Unsynced_Extended := False;
      Pool.Servers (Server).Copy                  := Copy_None;
   end Link_Idle_Server_To_Client;

   procedure Taint_Assigned_Pair
     (Pool             : in out Pool_State;
      Server           : Server_Id;
      New_Client_State : Client_State)
   is
      Linked_Client : constant Client_Id := Pool.Servers (Server).Client;
   begin
      pragma Assert (Pool.Clients (Linked_Client).State = Client_Assigned);
      pragma Assert (Pool.Clients (Linked_Client).Server = Server);
      pragma Assert
        (for all C2 in Client_Id =>
           (if C2 /= Linked_Client then
              not (Pool.Clients (C2).Has_Server
                   and then Pool.Clients (C2).Server = Server)));
      pragma Assert
        (for all S2 in Server_Id =>
           (if S2 /= Server then
              not (Pool.Servers (S2).Has_Client
                   and then Pool.Servers (S2).Client = Linked_Client)));

      Pool.Servers (Server).State      := Server_Tainted;
      Pool.Servers (Server).Has_Client := False;
      Pool.Servers (Server).Client     := 1;

      Pool.Clients (Linked_Client).State      := New_Client_State;
      Pool.Clients (Linked_Client).Has_Server := False;
      Pool.Clients (Linked_Client).Server     := 1;
   end Taint_Assigned_Pair;

   procedure Release_Server_And_Dispatch
     (Pool        : in out Pool_State;
      Server      : Server_Id;
      Prev_Client : out Client_Id;
      Wakeup      : out Wakeup_Result)
   is
      Next_Client : Client_Id;
      Found       : Boolean;
   begin
      Prev_Client := Pool.Servers (Server).Client;

      pragma Assert (Pool.Clients (Prev_Client).State = Client_Assigned);
      pragma Assert
        (for all C2 in Client_Id =>
           (if C2 /= Prev_Client then
              not (Pool.Clients (C2).Has_Server
                   and then Pool.Clients (C2).Server = Server)));
      pragma Assert
        (for all S2 in Server_Id =>
           (if S2 /= Server then
              not (Pool.Servers (S2).Has_Client
                   and then Pool.Servers (S2).Client = Prev_Client)));

      Pool.Clients (Prev_Client).State      := Client_Idle;
      Pool.Clients (Prev_Client).Has_Server := False;
      Pool.Clients (Prev_Client).Server     := 1;

      if Pool.Wait_Queue.Count > 0 then
         declare
            Old_Queue : constant Wait_Queue := Pool.Wait_Queue with Ghost;
         begin
            Dequeue (Pool.Wait_Queue, Next_Client, Found);
            pragma Assert (Found);
            pragma Assert (Next_Client /= Prev_Client);
            pragma Assert (Pool.Clients (Next_Client).State = Client_Waiting);
            pragma Assert (Next_Client <= Pool.Config.Client_Cap);
            pragma Assert (not Pool.Clients (Next_Client).Has_Server);
            pragma Assert
              (for all C in Client_Id =>
                 (if C /= Next_Client then
                    Contains (Pool.Wait_Queue, C) =
                      Contains (Old_Queue, C)));
            pragma Assert
              (for all S2 in Server_Id =>
                 (if S2 /= Server then
                    not (Pool.Servers (S2).Has_Client
                         and then Pool.Servers (S2).Client = Next_Client)));
         end;

         Pool.Clients (Next_Client).State      := Client_Assigned;
         Pool.Clients (Next_Client).Has_Server := True;
         Pool.Clients (Next_Client).Server     := Server;

         Pool.Servers (Server).State                 := Server_Assigned;
         Pool.Servers (Server).Has_Client            := True;
         Pool.Servers (Server).Client                := Next_Client;
         Pool.Servers (Server).Tx_Status             := Tx_Idle;
         Pool.Servers (Server).Pending_Ready         := 0;
         Pool.Servers (Server).Has_Unsynced_Extended := False;
         Pool.Servers (Server).Copy                  := Copy_None;

         Wakeup := (Has_Woken_Client => True,
                    Woken_Client     => Next_Client);
         pragma Assert (Wait_Queue_Consistent (Pool));
      else
         Pool.Servers (Server).State                 := Server_Idle;
         Pool.Servers (Server).Has_Client            := False;
         Pool.Servers (Server).Client                := 1;
         Pool.Servers (Server).Tx_Status             := Tx_Idle;
         Pool.Servers (Server).Pending_Ready         := 0;
         Pool.Servers (Server).Has_Unsynced_Extended := False;
         Pool.Servers (Server).Copy                  := Copy_None;

         Wakeup := (Has_Woken_Client => False,
                    Woken_Client     => 1);
      end if;
   end Release_Server_And_Dispatch;

   procedure Apply_Frontend_Frame_To_Server
     (S_Entry : in out Server_Entry;
      Kind    : Frontend_Message_Kind;
      Error   : out Pool_Error)
   is
   begin
      case Kind is
         when FMsg_Query =>
            if S_Entry.Copy /= Copy_None then
               Error := Pool_Protocol_Error;
               return;
            end if;
            if S_Entry.Pending_Ready = Max_Pending_Ready then
               Error := Pool_Pending_Overflow;
               return;
            end if;
            S_Entry.Pending_Ready         := S_Entry.Pending_Ready + 1;
            S_Entry.Has_Unsynced_Extended := False;
            Error                         := Pool_OK;

         when FMsg_Parse | FMsg_Bind | FMsg_Describe
            | FMsg_Execute | FMsg_Close =>
            if S_Entry.Copy /= Copy_None then
               Error := Pool_Protocol_Error;
               return;
            end if;
            S_Entry.Has_Unsynced_Extended := True;
            Error                         := Pool_OK;

         when FMsg_Flush =>
            if S_Entry.Copy /= Copy_None then
               Error := Pool_Protocol_Error;
               return;
            end if;
            Error := Pool_OK;

         when FMsg_Sync =>
            if S_Entry.Copy /= Copy_None then
               Error := Pool_Protocol_Error;
               return;
            end if;
            if S_Entry.Pending_Ready = Max_Pending_Ready then
               Error := Pool_Pending_Overflow;
               return;
            end if;
            S_Entry.Pending_Ready         := S_Entry.Pending_Ready + 1;
            S_Entry.Has_Unsynced_Extended := False;
            Error                         := Pool_OK;

         when FMsg_Function_Call =>
            if S_Entry.Copy /= Copy_None then
               Error := Pool_Protocol_Error;
               return;
            end if;
            if S_Entry.Pending_Ready = Max_Pending_Ready then
               Error := Pool_Pending_Overflow;
               return;
            end if;
            S_Entry.Pending_Ready := S_Entry.Pending_Ready + 1;
            Error                 := Pool_OK;

         when FMsg_Copy_Data =>
            if S_Entry.Copy not in Copy_In | Copy_Both then
               Error := Pool_Protocol_Error;
               return;
            end if;
            Error := Pool_OK;

         when FMsg_Copy_Done | FMsg_Copy_Fail =>
            if S_Entry.Copy = Copy_In then
               S_Entry.Copy := Copy_None;
               Error        := Pool_OK;
            elsif S_Entry.Copy = Copy_Both then
               S_Entry.Copy := Copy_Out;
               Error        := Pool_OK;
            else
               Error := Pool_Protocol_Error;
            end if;

         when FMsg_Unknown | FMsg_Terminate =>
            Error := Pool_Protocol_Error;
      end case;
   end Apply_Frontend_Frame_To_Server;

   procedure Initialize
     (Pool   : out Pool_State;
      Config : Pool_Config)
   is
      Default_Client : constant Client_Entry :=
        (State         => Client_Free,
         Version       => Protocol_Version_3_2,
         Synthetic_Key => Zero_Cancel_Key,
         Has_Server    => False,
         Server        => 1);
      Default_Server : constant Server_Entry :=
        (State                 => Server_Free,
         Version               => Protocol_Version_3_2,
         Real_Key              => Zero_Cancel_Key,
         Has_Client            => False,
         Client                => 1,
         Tx_Status             => Tx_Idle,
         Pending_Ready         => 0,
         Has_Unsynced_Extended => False,
         Copy                  => Copy_None);
   begin
      Pool.Config  := Config;
      Pool.Clients := [others => Default_Client];
      Pool.Servers := [others => Default_Server];
      Initialize (Pool.Wait_Queue, Config.Queue_Cap);
   end Initialize;

   procedure Register_Client
     (Pool          : in out Pool_State;
      Version       : Protocol_Version;
      Synthetic_Key : Cancel_Key;
      Client        : out Client_Id;
      Error         : out Pool_Error)
   is
      Found    : Boolean;
      Slot     : Client_Id;
      Norm_Key : Cancel_Key;
   begin
      Client := 1;
      if not Is_Supported_Version (Version)
        or else not Is_Valid_Cancel_Key (Synthetic_Key, Version)
      then
         Error := Pool_Invalid_Cancel_Key;
         return;
      end if;

      Norm_Key := Normalize_Cancel_Key (Synthetic_Key);

      for C in 1 .. Pool.Config.Client_Cap loop
         if Pool.Clients (C).State /= Client_Free
           and then Cancel_Keys_Equal
                      (Pool.Clients (C).Synthetic_Key, Norm_Key)
         then
            Error := Pool_Duplicate_Cancel_Key;
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. C =>
              (if Pool.Clients (K).State /= Client_Free then
                 not Cancel_Keys_Equal
                       (Pool.Clients (K).Synthetic_Key, Norm_Key)));
      end loop;

      Find_Free_Client_Slot (Pool, Found, Slot);
      if not Found then
         Error := Pool_Full;
         return;
      end if;

      Pool.Clients (Slot) :=
        (State         => Client_Idle,
         Version       => Version,
         Synthetic_Key => Norm_Key,
         Has_Server    => False,
         Server        => 1);
      Client := Slot;
      Error  := Pool_OK;
   end Register_Client;

   procedure Commit_New_Server
     (Pool     : in out Pool_State;
      Slot     : Server_Id;
      Version  : Protocol_Version;
      Norm_Key : Cancel_Key;
      Wakeup   : out Wakeup_Result)
   is
      Next_Client : Client_Id;
      Dequeued    : Boolean;
   begin
      if Pool.Wait_Queue.Count > 0 then
         declare
            Old_Queue : constant Wait_Queue := Pool.Wait_Queue with Ghost;
         begin
            Dequeue (Pool.Wait_Queue, Next_Client, Dequeued);
            pragma Assert (Dequeued);
            pragma Assert (Pool.Clients (Next_Client).State = Client_Waiting);
            pragma Assert (Next_Client <= Pool.Config.Client_Cap);
            pragma Assert (not Pool.Clients (Next_Client).Has_Server);
            pragma Assert
              (for all C in Client_Id =>
                 (if C /= Next_Client then
                    Contains (Pool.Wait_Queue, C) =
                      Contains (Old_Queue, C)));
            pragma Assert
              (for all S2 in Server_Id =>
                 not (Pool.Servers (S2).Has_Client
                      and then Pool.Servers (S2).Client = Next_Client));
         end;

         Pool.Clients (Next_Client).State      := Client_Assigned;
         Pool.Clients (Next_Client).Has_Server := True;
         Pool.Clients (Next_Client).Server     := Slot;

         Pool.Servers (Slot) :=
           (State                 => Server_Assigned,
            Version               => Version,
            Real_Key              => Norm_Key,
            Has_Client            => True,
            Client                => Next_Client,
            Tx_Status             => Tx_Idle,
            Pending_Ready         => 0,
            Has_Unsynced_Extended => False,
            Copy                  => Copy_None);

         Wakeup := (Has_Woken_Client => True,
                    Woken_Client     => Next_Client);
         pragma Assert (Wait_Queue_Consistent (Pool));
      else
         Pool.Servers (Slot) :=
           (State                 => Server_Idle,
            Version               => Version,
            Real_Key              => Norm_Key,
            Has_Client            => False,
            Client                => 1,
            Tx_Status             => Tx_Idle,
            Pending_Ready         => 0,
            Has_Unsynced_Extended => False,
            Copy                  => Copy_None);
         Wakeup := (Has_Woken_Client => False, Woken_Client => 1);
         pragma Assert (Wait_Queue_Consistent (Pool));
      end if;
   end Commit_New_Server;

   procedure Register_Server
     (Pool     : in out Pool_State;
      Version  : Protocol_Version;
      Real_Key : Cancel_Key;
      Server   : out Server_Id;
      Wakeup   : out Wakeup_Result;
      Error    : out Pool_Error)
   is
      Found    : Boolean;
      Slot     : Server_Id;
      Norm_Key : Cancel_Key;
   begin
      Server := 1;
      Wakeup := (Has_Woken_Client => False, Woken_Client => 1);

      if not Is_Supported_Version (Version)
        or else not Is_Valid_Cancel_Key (Real_Key, Version)
      then
         Error := Pool_Invalid_Cancel_Key;
         return;
      end if;

      Find_Free_Server_Slot (Pool, Found, Slot);
      if not Found then
         Error := Pool_Full;
         return;
      end if;

      Norm_Key := Normalize_Cancel_Key (Real_Key);
      Commit_New_Server (Pool, Slot, Version, Norm_Key, Wakeup);
      Server := Slot;
      Error  := Pool_OK;
   end Register_Server;

   procedure Register_Server_From_Key_Data
     (Pool             : in out Pool_State;
      Version          : Protocol_Version;
      Key_Data_Payload : Octet_Array;
      Server           : out Server_Id;
      Wakeup           : out Wakeup_Result;
      Error            : out Pool_Error;
      Wire_Err         : out Error_Kind)
   is
      Key      : Cancel_Key;
      W_Status : Wire_Status;
   begin
      Server   := 1;
      Wakeup   := (Has_Woken_Client => False, Woken_Client => 1);
      Wire_Err := No_Error;

      Decode_Backend_Key_Data (Key_Data_Payload, Version, Key, W_Status);
      if not Is_OK (W_Status) then
         Error    := Pool_Wire_Error;
         Wire_Err := W_Status.Error;
         return;
      end if;

      Register_Server (Pool, Version, Key, Server, Wakeup, Error);
   end Register_Server_From_Key_Data;

   procedure Remove_Waiting_Client
     (Pool             : in out Pool_State;
      Client           : Client_Id;
      New_Client_State : Client_State)
   is
      Removed : Boolean;
      Rem_Pos : Queue_Count;
   begin
      Remove (Pool.Wait_Queue, Client, Removed, Rem_Pos);
      if Removed and then Rem_Pos > 0 then
         Pool.Clients (Client).State := New_Client_State;
      else
         Pool.Clients (Client).State := New_Client_State;
      end if;
      pragma Assert (Wait_Queue_Consistent (Pool));
   end Remove_Waiting_Client;

   procedure Queue_Idle_Client
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Result : out Client_Step_Result)
   is
      Enqueued : Boolean;
   begin
      if Is_Full (Pool.Wait_Queue) then
         Result := (Error             => Pool_Wait_Queue_Full,
                    Wire_Err          => No_Error,
                    Action            => Client_Act_Queue_Full,
                    Has_Target_Server => False,
                    Target_Server     => 1,
                    Consumed          => 0);
         return;
      end if;

      Enqueue (Pool.Wait_Queue, Client, Enqueued);
      pragma Assert (Enqueued);
      if Enqueued then
         Pool.Clients (Client).State := Client_Waiting;
      end if;
      pragma Assert (Wait_Queue_Consistent (Pool));
      Result := (Error             => Pool_OK,
                 Wire_Err          => No_Error,
                 Action            => Client_Act_Queued,
                 Has_Target_Server => False,
                 Target_Server     => 1,
                 Consumed          => 0);
   end Queue_Idle_Client;

   procedure Handle_Client_Idle_Frame
     (Pool       : in out Pool_State;
      Client     : Client_Id;
      Kind       : Frontend_Message_Kind;
      Total_Size : Byte_Count;
      Result     : out Client_Step_Result)
   is
      Found    : Boolean;
      Target_S : Server_Id;
      Step_Err : Pool_Error;
   begin
      if Kind in FMsg_Copy_Data | FMsg_Copy_Done | FMsg_Copy_Fail then
         Pool.Clients (Client).State := Client_Errored;
         pragma Assert (Wait_Queue_Consistent (Pool));
         Result := (Error             => Pool_Protocol_Error,
                    Wire_Err          => No_Error,
                    Action            => Client_Act_Close_Client,
                    Has_Target_Server => False,
                    Target_Server     => 1,
                    Consumed          => 0);
         return;
      end if;

      Find_Idle_Server (Pool, Found, Target_S);
      if Found then
         Link_Idle_Server_To_Client (Pool, Client, Target_S);
         Apply_Frontend_Frame_To_Server
           (Pool.Servers (Target_S), Kind, Step_Err);
         pragma Assert (Step_Err = Pool_OK);
         pragma Assert (Wait_Queue_Consistent (Pool));
         Result := (Error             => Pool_OK,
                    Wire_Err          => No_Error,
                    Action            => Client_Act_Forward_To_Server,
                    Has_Target_Server => True,
                    Target_Server     => Target_S,
                    Consumed          => Total_Size);
      else
         Queue_Idle_Client (Pool, Client, Result);
      end if;
   end Handle_Client_Idle_Frame;

   procedure On_Client_Frame
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Frame  : Octet_Array;
      Result : out Client_Step_Result)
   is
      Kind     : Frontend_Message_Kind;
      Hdr      : Message_Header;
      W_Status : Wire_Status;
      Target_S : Server_Id;
      Step_Err : Pool_Error;
      C_State  : constant Client_State := Pool.Clients (Client).State;
   begin
      Result := (Error             => Pool_OK,
                 Wire_Err          => No_Error,
                 Action            => Client_Act_None,
                 Has_Target_Server => False,
                 Target_Server     => 1,
                 Consumed          => 0);

      if Client > Pool.Config.Client_Cap
        or else C_State in Client_Free | Client_Terminated | Client_Errored
      then
         Result.Error := Pool_Invalid_Slot;
         return;
      end if;

      Inspect_Frontend_Frame (Frame, Kind, Hdr, W_Status);
      if not Is_OK (W_Status) then
         if C_State = Client_Waiting then
            Remove_Waiting_Client (Pool, Client, Client_Errored);
            Result := (Error             => Pool_Wire_Error,
                       Wire_Err          => W_Status.Error,
                       Action            => Client_Act_Close_Client,
                       Has_Target_Server => False,
                       Target_Server     => 1,
                       Consumed          => 0);
         elsif C_State = Client_Assigned then
            Target_S := Pool.Clients (Client).Server;
            Taint_Assigned_Pair (Pool, Target_S, Client_Errored);
            Result := (Error             => Pool_Wire_Error,
                       Wire_Err          => W_Status.Error,
                       Action            => Client_Act_Close_Both,
                       Has_Target_Server => True,
                       Target_Server     => Target_S,
                       Consumed          => 0);
         else
            Pool.Clients (Client).State := Client_Errored;
            Result := (Error             => Pool_Wire_Error,
                       Wire_Err          => W_Status.Error,
                       Action            => Client_Act_Close_Client,
                       Has_Target_Server => False,
                       Target_Server     => 1,
                       Consumed          => 0);
         end if;
         return;
      end if;

      if Kind = FMsg_Terminate then
         if C_State = Client_Waiting then
            Remove_Waiting_Client (Pool, Client, Client_Terminated);
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Client_Act_Close_Client,
                       Has_Target_Server => False,
                       Target_Server     => 1,
                       Consumed          => Hdr.Total_Size);
         elsif C_State = Client_Assigned then
            Target_S := Pool.Clients (Client).Server;
            Taint_Assigned_Pair (Pool, Target_S, Client_Terminated);
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Client_Act_Close_Both,
                       Has_Target_Server => True,
                       Target_Server     => Target_S,
                       Consumed          => Hdr.Total_Size);
         else
            Pool.Clients (Client).State := Client_Terminated;
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Client_Act_Close_Client,
                       Has_Target_Server => False,
                       Target_Server     => 1,
                       Consumed          => Hdr.Total_Size);
         end if;
         return;
      end if;

      case C_State is
         when Client_Waiting =>
            Remove_Waiting_Client (Pool, Client, Client_Errored);
            Result := (Error             => Pool_Protocol_Error,
                       Wire_Err          => No_Error,
                       Action            => Client_Act_Close_Client,
                       Has_Target_Server => False,
                       Target_Server     => 1,
                       Consumed          => 0);

         when Client_Idle =>
            Handle_Client_Idle_Frame
              (Pool, Client, Kind, Hdr.Total_Size, Result);

         when Client_Assigned =>
            Target_S := Pool.Clients (Client).Server;
            Apply_Frontend_Frame_To_Server
              (Pool.Servers (Target_S), Kind, Step_Err);
            if Step_Err /= Pool_OK then
               Taint_Assigned_Pair (Pool, Target_S, Client_Errored);
               Result := (Error             => Step_Err,
                          Wire_Err          => No_Error,
                          Action            => Client_Act_Close_Both,
                          Has_Target_Server => True,
                          Target_Server     => Target_S,
                          Consumed          => 0);
            else
               Result := (Error             => Pool_OK,
                          Wire_Err          => No_Error,
                          Action            => Client_Act_Forward_To_Server,
                          Has_Target_Server => True,
                          Target_Server     => Target_S,
                          Consumed          => Hdr.Total_Size);
            end if;

         when Client_Free | Client_Terminated | Client_Errored =>
            Result.Error := Pool_Invalid_Slot;
      end case;
   end On_Client_Frame;

   procedure On_Backend_Frame
     (Pool   : in out Pool_State;
      Server : Server_Id;
      Frame  : Octet_Array;
      Result : out Backend_Step_Result)
   is
      Kind     : Backend_Message_Kind;
      Hdr      : Message_Header;
      W_Status : Wire_Status;
      S_State  : constant Server_State := Pool.Servers (Server).State;
      Target_C : Client_Id;
      Tx       : Transaction_Status;
      Is_Fatal : Boolean;
      Wakeup   : Wakeup_Result;
   begin
      Result := (Error             => Pool_OK,
                 Wire_Err          => No_Error,
                 Action            => Backend_Act_None,
                 Has_Target_Client => False,
                 Target_Client     => 1,
                 Server_Released   => False,
                 Has_Woken_Client  => False,
                 Woken_Client      => 1,
                 Consumed          => 0);

      if Server > Pool.Config.Server_Cap
        or else S_State in Server_Free | Server_Tainted
      then
         Result.Error := Pool_Invalid_Slot;
         return;
      end if;

      Inspect_Backend_Frame (Frame, Kind, Hdr, W_Status);
      if not Is_OK (W_Status) then
         if S_State = Server_Assigned then
            Target_C := Pool.Servers (Server).Client;
            Taint_Assigned_Pair (Pool, Server, Client_Errored);
            Result := (Error             => Pool_Wire_Error,
                       Wire_Err          => W_Status.Error,
                       Action            => Backend_Act_Taint_Server,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => 0);
         else
            Pool.Servers (Server).State := Server_Tainted;
            Result := (Error             => Pool_Wire_Error,
                       Wire_Err          => W_Status.Error,
                       Action            => Backend_Act_Taint_Server,
                       Has_Target_Client => False,
                       Target_Client     => 1,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => 0);
         end if;
         return;
      end if;

      if S_State = Server_Idle then
         if Kind = Msg_Notice_Response then
            if Hdr.Payload_Length = 0 then
               Pool.Servers (Server).State := Server_Tainted;
               Result.Error  := Pool_Wire_Error;
               Result.Action := Backend_Act_Taint_Server;
               return;
            end if;
            declare
               Fields : Error_Notice_Fields;
            begin
               Decode_Error_Or_Notice
                 (Frame (Frame'First + 5 ..
                           Frame'First + 4 + Hdr.Payload_Length),
                  Fields, W_Status);
               if not Is_OK (W_Status) then
                  Pool.Servers (Server).State := Server_Tainted;
                  Result.Error    := Pool_Wire_Error;
                  Result.Wire_Err := W_Status.Error;
                  Result.Action   := Backend_Act_Taint_Server;
                  return;
               end if;
               if Fields.Field_Count > 0 then
                  Result.Action   := Backend_Act_Consume;
                  Result.Consumed := Hdr.Total_Size;
               else
                  Result.Action   := Backend_Act_Consume;
                  Result.Consumed := Hdr.Total_Size;
               end if;
            end;
         elsif Kind = Msg_Parameter_Status then
            if Hdr.Payload_Length < 2 then
               Pool.Servers (Server).State := Server_Tainted;
               Result.Error  := Pool_Wire_Error;
               Result.Action := Backend_Act_Taint_Server;
               return;
            end if;
            declare
               Info : Parameter_Status_Info;
            begin
               Decode_Parameter_Status
                 (Frame (Frame'First + 5 ..
                           Frame'First + 4 + Hdr.Payload_Length),
                  Info, W_Status);
               if not Is_OK (W_Status) then
                  Pool.Servers (Server).State := Server_Tainted;
                  Result.Error    := Pool_Wire_Error;
                  Result.Wire_Err := W_Status.Error;
                  Result.Action   := Backend_Act_Taint_Server;
                  return;
               end if;
               if Info.Value.Length > 0 then
                  Result.Action   := Backend_Act_Consume;
                  Result.Consumed := Hdr.Total_Size;
               else
                  Result.Action   := Backend_Act_Consume;
                  Result.Consumed := Hdr.Total_Size;
               end if;
            end;
         else
            Pool.Servers (Server).State := Server_Tainted;
            Result.Error  := Pool_Protocol_Error;
            Result.Action := Backend_Act_Taint_Server;
         end if;
         return;
      end if;

      Target_C := Pool.Servers (Server).Client;

      case Kind is
         when Msg_Ready_For_Query =>
            if Hdr.Payload_Length /= 1 then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => Malformed_Payload,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;

            Decode_Ready_For_Query
              (Frame (Frame'First + 5 .. Frame'First + 5), Tx, W_Status);
            if not Is_OK (W_Status) then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => W_Status.Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;

            if Pool.Servers (Server).Pending_Ready = 0
              or else Pool.Servers (Server).Copy /= Copy_None
            then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Protocol_Error,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;

            if Ready_To_Release (Pool.Servers (Server), Tx) then
               Release_Server_And_Dispatch
                 (Pool, Server, Target_C, Wakeup);
               Result := (Error             => Pool_OK,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Forward_And_Release,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => True,
                          Has_Woken_Client  => Wakeup.Has_Woken_Client,
                          Woken_Client      => Wakeup.Woken_Client,
                          Consumed          => Hdr.Total_Size);
            else
               Pool.Servers (Server).Pending_Ready :=
                 Pool.Servers (Server).Pending_Ready - 1;
               Pool.Servers (Server).Tx_Status := Tx;
               Result := (Error             => Pool_OK,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Forward_To_Client,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => Hdr.Total_Size);
            end if;

         when Msg_Error_Response =>
            if Hdr.Payload_Length = 0 then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => Missing_Null_Terminator,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;

            Check_Fatal_Error_Response
              (Frame (Frame'First + 5 ..
                        Frame'First + 4 + Hdr.Payload_Length),
               Is_Fatal, W_Status);
            if not Is_OK (W_Status) then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => W_Status.Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;

            if Is_Fatal then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_OK,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Forward_And_Taint,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => Hdr.Total_Size);
            else
               if Pool.Servers (Server).Copy /= Copy_None then
                  Pool.Servers (Server).Copy := Copy_None;
               end if;
               Result := (Error             => Pool_OK,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Forward_To_Client,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => Hdr.Total_Size);
            end if;

         when Msg_Copy_In_Response | Msg_Copy_Out_Response
            | Msg_Copy_Both_Response =>
            if Pool.Servers (Server).Copy /= Copy_None then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Protocol_Error,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            if Hdr.Payload_Length < 3 then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => Truncated_Message,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            declare
               Info : Copy_Response_Info;
            begin
               Decode_Copy_Response
                 (Frame (Frame'First + 5 ..
                           Frame'First + 4 + Hdr.Payload_Length),
                  Info, W_Status);
               if not Is_OK (W_Status) then
                  Taint_Assigned_Pair (Pool, Server, Client_Errored);
                  Result := (Error             => Pool_Wire_Error,
                             Wire_Err          => W_Status.Error,
                             Action            => Backend_Act_Taint_Server,
                             Has_Target_Client => True,
                             Target_Client     => Target_C,
                             Server_Released   => False,
                             Has_Woken_Client  => False,
                             Woken_Client      => 1,
                             Consumed          => 0);
                  return;
               end if;
               declare
                  New_Copy : constant Copy_Mode :=
                    (if Kind = Msg_Copy_In_Response then Copy_In
                     elsif Kind = Msg_Copy_Out_Response then Copy_Out
                     else Copy_Both);
               begin
                  if Info.Column_Count > 0 then
                     Pool.Servers (Server).Copy := New_Copy;
                  else
                     Pool.Servers (Server).Copy := New_Copy;
                  end if;
               end;
            end;

            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Forward_To_Client,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => Hdr.Total_Size);

         when Msg_Copy_Data =>
            if Pool.Servers (Server).Copy not in Copy_Out | Copy_Both then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Protocol_Error,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Forward_To_Client,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => Hdr.Total_Size);

         when Msg_Copy_Done =>
            if Hdr.Payload_Length /= 0 then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => Invalid_Frame_Length,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            if Pool.Servers (Server).Copy = Copy_Out then
               Pool.Servers (Server).Copy := Copy_None;
            elsif Pool.Servers (Server).Copy = Copy_Both then
               Pool.Servers (Server).Copy := Copy_In;
            else
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Protocol_Error,
                          Wire_Err          => No_Error,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Forward_To_Client,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => Hdr.Total_Size);

         when Msg_Parse_Complete | Msg_Bind_Complete | Msg_Close_Complete
            | Msg_Empty_Query_Response | Msg_No_Data | Msg_Portal_Suspended =>
            if Hdr.Payload_Length /= 0 then
               Taint_Assigned_Pair (Pool, Server, Client_Errored);
               Result := (Error             => Pool_Wire_Error,
                          Wire_Err          => Invalid_Frame_Length,
                          Action            => Backend_Act_Taint_Server,
                          Has_Target_Client => True,
                          Target_Client     => Target_C,
                          Server_Released   => False,
                          Has_Woken_Client  => False,
                          Woken_Client      => 1,
                          Consumed          => 0);
               return;
            end if;
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Forward_To_Client,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => Hdr.Total_Size);

         when Msg_Command_Complete | Msg_Data_Row
            | Msg_Function_Call_Response | Msg_Notice_Response
            | Msg_Notification_Response | Msg_Parameter_Description
            | Msg_Parameter_Status | Msg_Row_Description =>
            Result := (Error             => Pool_OK,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Forward_To_Client,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => Hdr.Total_Size);

         when Msg_Unknown | Msg_Authentication | Msg_Backend_Key_Data
            | Msg_Negotiate_Protocol_Version =>
            Taint_Assigned_Pair (Pool, Server, Client_Errored);
            Result := (Error             => Pool_Protocol_Error,
                       Wire_Err          => No_Error,
                       Action            => Backend_Act_Taint_Server,
                       Has_Target_Client => True,
                       Target_Client     => Target_C,
                       Server_Released   => False,
                       Has_Woken_Client  => False,
                       Woken_Client      => 1,
                       Consumed          => 0);
      end case;
   end On_Backend_Frame;

   procedure Disconnect_Client
     (Pool            : in out Pool_State;
      Client          : Client_Id;
      Tainted_Server  : out Boolean;
      Affected_Server : out Server_Id)
   is
      Removed : Boolean;
      Rem_Pos : Queue_Count;
   begin
      if Pool.Clients (Client).State = Client_Assigned then
         Affected_Server := Pool.Clients (Client).Server;
         Tainted_Server  := True;
         Taint_Assigned_Pair (Pool, Affected_Server, Client_Terminated);
      else
         Tainted_Server  := False;
         Affected_Server := 1;
         if Pool.Clients (Client).State = Client_Waiting then
            Remove (Pool.Wait_Queue, Client, Removed, Rem_Pos);
            if not Removed or else Rem_Pos > 0 then
               Tainted_Server := False;
            end if;
         end if;
      end if;

      Pool.Clients (Client) :=
        (State         => Client_Free,
         Version       => Protocol_Version_3_2,
         Synthetic_Key => Zero_Cancel_Key,
         Has_Server    => False,
         Server        => 1);
   end Disconnect_Client;

   procedure Disconnect_Server
     (Pool                 : in out Pool_State;
      Server               : Server_Id;
      Affected_Client_Flag : out Boolean;
      Affected_Client      : out Client_Id)
   is
   begin
      if Pool.Servers (Server).State = Server_Assigned then
         Affected_Client      := Pool.Servers (Server).Client;
         Affected_Client_Flag := True;
         Taint_Assigned_Pair (Pool, Server, Client_Errored);
      else
         Affected_Client_Flag := False;
         Affected_Client      := 1;
      end if;

      Pool.Servers (Server) :=
        (State                 => Server_Free,
         Version               => Protocol_Version_3_2,
         Real_Key              => Zero_Cancel_Key,
         Has_Client            => False,
         Client                => 1,
         Tx_Status             => Tx_Idle,
         Pending_Ready         => 0,
         Has_Unsynced_Extended => False,
         Copy                  => Copy_None);
   end Disconnect_Server;

   procedure Resolve_Cancel_Key
     (Pool          : Pool_State;
      Synthetic_Key : Cancel_Key;
      Result        : out Cancel_Route_Result)
   is
      Target_S : Server_Id;
   begin
      for C in 1 .. Pool.Config.Client_Cap loop
         if Pool.Clients (C).State /= Client_Free
           and then Cancel_Keys_Equal
                      (Pool.Clients (C).Synthetic_Key, Synthetic_Key)
         then
            if Pool.Clients (C).State = Client_Assigned then
               Target_S := Pool.Clients (C).Server;
               Result :=
                 (Action             => Cancel_Forward,
                  Wire_Err           => No_Error,
                  Has_Matched_Client => True,
                  Matched_Client     => C,
                  Has_Target_Server  => True,
                  Target_Server      => Target_S,
                  Target_Version     => Pool.Servers (Target_S).Version,
                  Target_Key         => Pool.Servers (Target_S).Real_Key);
            else
               Result :=
                 (Action             => Cancel_Drop_Unlinked,
                  Wire_Err           => No_Error,
                  Has_Matched_Client => True,
                  Matched_Client     => C,
                  Has_Target_Server  => False,
                  Target_Server      => 1,
                  Target_Version     => Protocol_Version_3_2,
                  Target_Key         => Zero_Cancel_Key);
            end if;
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. C =>
              (if Pool.Clients (K).State /= Client_Free then
                 not Cancel_Keys_Equal
                       (Pool.Clients (K).Synthetic_Key, Synthetic_Key)));
      end loop;

      Result :=
        (Action             => Cancel_Drop_Unknown,
         Wire_Err           => No_Error,
         Has_Matched_Client => False,
         Matched_Client     => 1,
         Has_Target_Server  => False,
         Target_Server      => 1,
         Target_Version     => Protocol_Version_3_2,
         Target_Key         => Zero_Cancel_Key);
   end Resolve_Cancel_Key;

   procedure Route_Cancel_Packet
     (Pool   : Pool_State;
      Packet : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Result : out Cancel_Route_Result)
   is
      Syn_Key  : Cancel_Key;
      W_Status : Wire_Status;
   begin
      Last := 0;
      Decode_Cancel_Request (Packet, Syn_Key, W_Status);
      if not Is_OK (W_Status) then
         Result :=
           (Action             => Cancel_Drop_Invalid,
            Wire_Err           => W_Status.Error,
            Has_Matched_Client => False,
            Matched_Client     => 1,
            Has_Target_Server  => False,
            Target_Server      => 1,
            Target_Version     => Protocol_Version_3_2,
            Target_Key         => Zero_Cancel_Key);
         return;
      end if;

      Resolve_Cancel_Key (Pool, Syn_Key, Result);
      if Result.Action = Cancel_Forward then
         Encode_Cancel_Request
           (Key     => Result.Target_Key,
            Version => Result.Target_Version,
            Output  => Output,
            Last    => Last,
            Status  => W_Status);
         if not Is_OK (W_Status) then
            Last := 0;
            Result :=
              (Action             => Cancel_Drop_Invalid,
               Wire_Err           => W_Status.Error,
               Has_Matched_Client => False,
               Matched_Client     => 1,
               Has_Target_Server  => False,
               Target_Server      => 1,
               Target_Version     => Protocol_Version_3_2,
               Target_Key         => Zero_Cancel_Key);
         end if;
      end if;
   end Route_Cancel_Packet;

   function Active_Client_Count (Pool : Pool_State) return Client_Count is
      Count : Client_Count := 0;
   begin
      for C in 1 .. Pool.Config.Client_Cap loop
         if Pool.Clients (C).State /= Client_Free then
            Count := Count + 1;
         end if;
         pragma Loop_Invariant (Count <= C);
      end loop;
      return Count;
   end Active_Client_Count;

   function Active_Server_Count (Pool : Pool_State) return Server_Count is
      Count : Server_Count := 0;
   begin
      for S in 1 .. Pool.Config.Server_Cap loop
         if Pool.Servers (S).State /= Server_Free then
            Count := Count + 1;
         end if;
         pragma Loop_Invariant (Count <= S);
      end loop;
      return Count;
   end Active_Server_Count;

   function Idle_Server_Count (Pool : Pool_State) return Server_Count is
      Count : Server_Count := 0;
   begin
      for S in 1 .. Pool.Config.Server_Cap loop
         if Pool.Servers (S).State = Server_Idle then
            Count := Count + 1;
         end if;
         pragma Loop_Invariant (Count <= S);
      end loop;
      return Count;
   end Idle_Server_Count;

   function Wait_Queue_Length (Pool : Pool_State) return Queue_Count is
   begin
      return Pool.Wait_Queue.Count;
   end Wait_Queue_Length;

end PG_Pooler.Pool;
