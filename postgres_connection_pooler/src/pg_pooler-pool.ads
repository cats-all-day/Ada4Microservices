--  Formally verified Sans-I/O transaction-mode PostgreSQL connection pooler
--  enforcing: (1) Slot Mutual Exclusion, (2) Strict ReadyForQuery release,
--  (3) Bounded FIFO wait queue, (4) PG v3.2 CancelRequest routing, and
--  (5) Zero heap allocations.

with Interfaces;
with PG_Wire.Types;   use PG_Wire.Types;
with PG_Wire.Codec;   use PG_Wire.Codec;
with PG_Pooler.Types; use PG_Pooler.Types;
with PG_Pooler.Queue; use PG_Pooler.Queue;

package PG_Pooler.Pool
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_32;

   type Client_Entry is record
      State         : Client_State     := Client_Free;
      Version       : Protocol_Version := Protocol_Version_3_2;
      Synthetic_Key : Cancel_Key       := Zero_Cancel_Key;
      Has_Server    : Boolean          := False;
      Server        : Server_Id        := 1;
   end record;

   type Server_Entry is record
      State                 : Server_State       := Server_Free;
      Version               : Protocol_Version   := Protocol_Version_3_2;
      Real_Key              : Cancel_Key         := Zero_Cancel_Key;
      Has_Client            : Boolean            := False;
      Client                : Client_Id          := 1;
      Tx_Status             : Transaction_Status := Tx_Idle;
      Pending_Ready         : Pending_Ready_Count := 0;
      Has_Unsynced_Extended : Boolean            := False;
      Copy                  : Copy_Mode          := Copy_None;
   end record;

   type Client_Array is array (Client_Id) of Client_Entry;
   type Server_Array is array (Server_Id) of Server_Entry;

   type Pool_State is record
      Config     : Pool_Config;
      Clients    : Client_Array;
      Servers    : Server_Array;
      Wait_Queue : PG_Pooler.Queue.Wait_Queue;
   end record;

   --  1. Configuration & queue capacity consistency.
   function Config_Valid (Pool : Pool_State) return Boolean is
     (Is_Valid_Config (Pool.Config)
      and then Pool.Wait_Queue.Capacity = Pool.Config.Queue_Cap);

   --  2. Configured slot capacity bounds.
   function Capacity_Bounds_Valid (Pool : Pool_State) return Boolean is
     ((for all C in Client_Id =>
         (if C > Pool.Config.Client_Cap then
            Pool.Clients (C).State = Client_Free
            and then not Pool.Clients (C).Has_Server))
      and then
        (for all S in Server_Id =>
           (if S > Pool.Config.Server_Cap then
              Pool.Servers (S).State = Server_Free
              and then not Pool.Servers (S).Has_Client)));

   --  3. Exact bidirectional 1-to-1 slot links.
   function Slot_Links_Consistent (Pool : Pool_State) return Boolean is
     ((for all C in Client_Id =>
         Pool.Clients (C).Has_Server =
           (Pool.Clients (C).State = Client_Assigned)
         and then
           (if Pool.Clients (C).Has_Server then
              Pool.Clients (C).Server <= Pool.Config.Server_Cap
              and then Pool.Servers (Pool.Clients (C).Server).State =
                         Server_Assigned
              and then Pool.Servers (Pool.Clients (C).Server).Has_Client
              and then Pool.Servers (Pool.Clients (C).Server).Client = C))
      and then
        (for all S in Server_Id =>
           Pool.Servers (S).Has_Client =
             (Pool.Servers (S).State = Server_Assigned)
           and then
             (if Pool.Servers (S).Has_Client then
                Pool.Servers (S).Client <= Pool.Config.Client_Cap
                and then Pool.Clients (Pool.Servers (S).Client).State =
                           Client_Assigned
                and then Pool.Clients (Pool.Servers (S).Client).Has_Server
                and then Pool.Clients (Pool.Servers (S).Client).Server = S)));

   --  4. Invariant 1: Slot Mutual Exclusion (pairwise injectivity).
   function Slot_Mutual_Exclusion (Pool : Pool_State) return Boolean is
     ((for all C1 in Client_Id =>
         (for all C2 in Client_Id =>
            (if C1 /= C2
               and then Pool.Clients (C1).Has_Server
               and then Pool.Clients (C2).Has_Server
             then
               Pool.Clients (C1).Server /= Pool.Clients (C2).Server)))
      and then
        (for all S1 in Server_Id =>
           (for all S2 in Server_Id =>
              (if S1 /= S2
                 and then Pool.Servers (S1).Has_Client
                 and then Pool.Servers (S2).Has_Client
               then
                 Pool.Servers (S1).Client /= Pool.Servers (S2).Client))));

   --  5. Idle backend servers are strictly clean.
   function Idle_Servers_Clean (Pool : Pool_State) return Boolean is
     (for all S in Server_Id =>
        (if Pool.Servers (S).State = Server_Idle then
           Pool.Servers (S).Tx_Status = Tx_Idle
           and then Pool.Servers (S).Pending_Ready = 0
           and then not Pool.Servers (S).Has_Unsynced_Extended
           and then Pool.Servers (S).Copy = Copy_None
           and then not Pool.Servers (S).Has_Client));

   --  6. Invariant 3: Bounded duplicate-free FIFO wait queue & work
   --     conservation.
   function Wait_Queue_Consistent (Pool : Pool_State) return Boolean is
     (PG_Pooler.Queue.Is_Valid (Pool.Wait_Queue)
      and then
        (for all C in Client_Id =>
           (Pool.Clients (C).State = Client_Waiting) =
             Contains (Pool.Wait_Queue, C))
      and then
        (if Pool.Wait_Queue.Count > 0 then
           (for all S in Server_Id =>
              Pool.Servers (S).State /= Server_Idle)));

   --  7. Invariant 4 prerequisite: Valid & unique synthetic cancel keys.
   function Cancel_Keys_Valid_And_Unique (Pool : Pool_State) return Boolean is
     ((for all C in Client_Id =>
         (if Pool.Clients (C).State /= Client_Free then
            Is_Supported_Version (Pool.Clients (C).Version)
            and then Is_Valid_Cancel_Key
                       (Pool.Clients (C).Synthetic_Key,
                        Pool.Clients (C).Version)))
      and then
        (for all S in Server_Id =>
           (if Pool.Servers (S).State /= Server_Free then
              Is_Supported_Version (Pool.Servers (S).Version)
              and then Is_Valid_Cancel_Key
                         (Pool.Servers (S).Real_Key,
                          Pool.Servers (S).Version)))
      and then
        (for all C1 in Client_Id =>
           (for all C2 in Client_Id =>
              (if C1 /= C2
                 and then Pool.Clients (C1).State /= Client_Free
                 and then Pool.Clients (C2).State /= Client_Free
               then
                 not Cancel_Keys_Equal
                       (Pool.Clients (C1).Synthetic_Key,
                        Pool.Clients (C2).Synthetic_Key)))));

   function Pool_Invariant (Pool : Pool_State) return Boolean is
     (Config_Valid (Pool)
      and then Capacity_Bounds_Valid (Pool)
      and then Slot_Links_Consistent (Pool)
      and then Slot_Mutual_Exclusion (Pool)
      and then Idle_Servers_Clean (Pool)
      and then Wait_Queue_Consistent (Pool)
      and then Cancel_Keys_Valid_And_Unique (Pool));

   --  Invariant 2: Strict ReadyForQuery release condition.
   function Ready_To_Release
     (S_Entry : Server_Entry;
      Tx      : Transaction_Status) return Boolean
   is
     (S_Entry.State = Server_Assigned
      and then S_Entry.Copy = Copy_None
      and then S_Entry.Pending_Ready = 1
      and then not S_Entry.Has_Unsynced_Extended
      and then Tx = Tx_Idle);

   procedure Initialize
     (Pool   : out Pool_State;
      Config : Pool_Config)
     with Pre  => Is_Valid_Config (Config),
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Config
                  and then Pool.Wait_Queue.Count = 0;

   procedure Register_Client
     (Pool          : in out Pool_State;
      Version       : Protocol_Version;
      Synthetic_Key : Cancel_Key;
      Client        : out Client_Id;
      Error         : out Pool_Error)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then
                    (if Error = Pool_OK then
                       Client <= Pool.Config.Client_Cap
                       and then Pool.Clients (Client).State = Client_Idle
                       and then Pool.Clients (Client).Version = Version
                       and then
                         Cancel_Keys_Equal
                           (Pool.Clients (Client).Synthetic_Key,
                            Synthetic_Key)
                       and then Pool.Wait_Queue = Pool.Wait_Queue'Old
                     else
                       Pool.Clients = Pool.Clients'Old
                       and then Pool.Servers = Pool.Servers'Old
                       and then Pool.Wait_Queue = Pool.Wait_Queue'Old);

   procedure Register_Server
     (Pool     : in out Pool_State;
      Version  : Protocol_Version;
      Real_Key : Cancel_Key;
      Server   : out Server_Id;
      Wakeup   : out Wakeup_Result;
      Error    : out Pool_Error)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then
                    (if Error = Pool_OK then
                       Server <= Pool.Config.Server_Cap
                       and then Pool.Servers (Server).Version = Version
                       and then
                         Cancel_Keys_Equal
                           (Pool.Servers (Server).Real_Key, Real_Key)
                       and then
                         (if Pool.Wait_Queue'Old.Count > 0 then
                            Wakeup.Has_Woken_Client
                            and then Wakeup.Woken_Client =
                                       Element_At (Pool.Wait_Queue'Old, 0)
                            and then Pool.Servers (Server).State =
                                       Server_Assigned
                            and then Pool.Servers (Server).Client =
                                       Wakeup.Woken_Client
                            and then
                              Pool.Clients (Wakeup.Woken_Client).State =
                                Client_Assigned
                            and then
                              Pool.Clients (Wakeup.Woken_Client).Server =
                                Server
                          else
                            not Wakeup.Has_Woken_Client
                            and then Pool.Servers (Server).State = Server_Idle)
                     else
                       not Wakeup.Has_Woken_Client
                       and then Pool.Clients = Pool.Clients'Old
                       and then Pool.Servers = Pool.Servers'Old
                       and then Pool.Wait_Queue = Pool.Wait_Queue'Old);

   procedure Register_Server_From_Key_Data
     (Pool             : in out Pool_State;
      Version          : Protocol_Version;
      Key_Data_Payload : Octet_Array;
      Server           : out Server_Id;
      Wakeup           : out Wakeup_Result;
      Error            : out Pool_Error;
      Wire_Err         : out Error_Kind)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then
                    (if Error = Pool_OK then
                       Wire_Err = No_Error
                       and then Server <= Pool.Config.Server_Cap
                     else
                       not Wakeup.Has_Woken_Client);

   procedure On_Client_Frame
     (Pool   : in out Pool_State;
      Client : Client_Id;
      Frame  : Octet_Array;
      Result : out Client_Step_Result)
     with Pre  => Pool_Invariant (Pool),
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
                       and then
                         (if Pool.Clients'Old (Client).State = Client_Assigned
                          then
                            Result.Target_Server =
                              Pool.Clients'Old (Client).Server
                            and then Pool.Servers (Result.Target_Server)
                                       .Tx_Status =
                                     Pool.Servers'Old (Result.Target_Server)
                                       .Tx_Status)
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

   procedure On_Backend_Frame
     (Pool   : in out Pool_State;
      Server : Server_Id;
      Frame  : Octet_Array;
      Result : out Backend_Step_Result)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then
                    (if Result.Server_Released then
                       Result.Action = Backend_Act_Forward_And_Release
                       and then Result.Has_Target_Client
                       and then Result.Target_Client =
                                  Pool.Servers'Old (Server).Client
                       and then Pool.Servers'Old (Server).State =
                                  Server_Assigned
                       and then Pool.Servers'Old (Server).Copy = Copy_None
                       and then Pool.Servers'Old (Server).Pending_Ready = 1
                       and then not Pool.Servers'Old (Server)
                                      .Has_Unsynced_Extended
                       and then Pool.Clients (Result.Target_Client).State =
                                  Client_Idle
                       and then
                         (if Pool.Wait_Queue'Old.Count > 0 then
                            Result.Has_Woken_Client
                            and then Result.Woken_Client =
                                       Element_At (Pool.Wait_Queue'Old, 0)
                            and then Pool.Servers (Server).State =
                                       Server_Assigned
                            and then Pool.Servers (Server).Client =
                                       Result.Woken_Client
                            and then
                              Pool.Clients (Result.Woken_Client).State =
                                Client_Assigned
                            and then
                              Pool.Clients (Result.Woken_Client).Server =
                                Server
                          else
                            not Result.Has_Woken_Client
                            and then Pool.Servers (Server).State =
                                       Server_Idle)
                     else
                       not Result.Has_Woken_Client
                       and then
                         (if Pool.Servers'Old (Server).State =
                               Server_Assigned
                          then
                            Pool.Servers (Server).State /= Server_Idle
                            and then
                              (if Result.Action =
                                    Backend_Act_Forward_To_Client
                               then
                                 Pool.Servers (Server).State =
                                   Server_Assigned
                                 and then Pool.Servers (Server).Client =
                                   Pool.Servers'Old (Server).Client)));

   procedure Disconnect_Client
     (Pool            : in out Pool_State;
      Client          : Client_Id;
      Tainted_Server  : out Boolean;
      Affected_Server : out Server_Id)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then Pool.Config = Pool.Config'Old
                  and then Pool.Clients (Client).State = Client_Free
                  and then not Pool.Clients (Client).Has_Server
                  and then not Contains (Pool.Wait_Queue, Client)
                  and then
                    (if Pool.Clients'Old (Client).State = Client_Assigned then
                       Tainted_Server
                       and then Affected_Server =
                                  Pool.Clients'Old (Client).Server
                       and then Pool.Servers (Affected_Server).State =
                                  Server_Tainted
                       and then not Pool.Servers (Affected_Server).Has_Client
                     else
                       not Tainted_Server);

   procedure Disconnect_Server
     (Pool                 : in out Pool_State;
      Server               : Server_Id;
      Affected_Client_Flag : out Boolean;
      Affected_Client      : out Client_Id)
     with Pre  => Pool_Invariant (Pool),
          Post => Pool_Invariant (Pool)
                  and then Pool.Servers (Server).State = Server_Free
                  and then not Pool.Servers (Server).Has_Client
                  and then
                    (if Pool.Servers'Old (Server).State = Server_Assigned then
                       Affected_Client_Flag
                       and then Affected_Client =
                                  Pool.Servers'Old (Server).Client
                       and then Pool.Clients (Affected_Client).State =
                                  Client_Errored
                       and then not Pool.Clients (Affected_Client).Has_Server
                     else
                       not Affected_Client_Flag);

   procedure Resolve_Cancel_Key
     (Pool          : Pool_State;
      Synthetic_Key : Cancel_Key;
      Result        : out Cancel_Route_Result)
     with Pre  => Pool_Invariant (Pool),
          Post =>
            (case Result.Action is
               when Cancel_Forward =>
                 Result.Has_Matched_Client
                 and then Result.Has_Target_Server
                 and then
                   Pool.Clients (Result.Matched_Client).State =
                     Client_Assigned
                 and then
                   Cancel_Keys_Equal
                     (Pool.Clients (Result.Matched_Client).Synthetic_Key,
                      Synthetic_Key)
                 and then
                   Pool.Clients (Result.Matched_Client).Server =
                     Result.Target_Server
                 and then
                   Pool.Servers (Result.Target_Server).State =
                     Server_Assigned
                 and then
                   Pool.Servers (Result.Target_Server).Client =
                     Result.Matched_Client
                 and then
                   Result.Target_Version =
                     Pool.Servers (Result.Target_Server).Version
                 and then
                   Is_Supported_Version (Result.Target_Version)
                 and then
                   Is_Valid_Cancel_Key
                     (Result.Target_Key, Result.Target_Version)
                 and then
                   Cancel_Keys_Equal
                     (Result.Target_Key,
                      Pool.Servers (Result.Target_Server).Real_Key),
               when Cancel_Drop_Unlinked =>
                 Result.Has_Matched_Client
                 and then not Result.Has_Target_Server
                 and then
                   Pool.Clients (Result.Matched_Client).State /= Client_Free
                 and then
                   Pool.Clients (Result.Matched_Client).State /=
                     Client_Assigned
                 and then
                   Cancel_Keys_Equal
                     (Pool.Clients (Result.Matched_Client).Synthetic_Key,
                      Synthetic_Key),
               when Cancel_Drop_Unknown | Cancel_Drop_Invalid =>
                 not Result.Has_Matched_Client
                 and then not Result.Has_Target_Server
                 and then
                   (for all C in Client_Id =>
                      (if Pool.Clients (C).State /= Client_Free then
                         not Cancel_Keys_Equal
                               (Pool.Clients (C).Synthetic_Key,
                                Synthetic_Key))));

   procedure Route_Cancel_Packet
     (Pool   : Pool_State;
      Packet : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Result : out Cancel_Route_Result)
     with Pre  => Pool_Invariant (Pool),
          Post =>
            (if Result.Action = Cancel_Forward then
               Result.Has_Matched_Client
               and then Result.Has_Target_Server
               and then Last = 12 + Result.Target_Key.Key_Length
               and then Last <= Output'Length
               and then Decode_UInt32 (Output, Output'First + 4) =
                          Cancel_Request_Code
               and then Decode_Int32 (Output, Output'First + 8) =
                          Pool.Servers (Result.Target_Server)
                            .Real_Key.Backend_PID
               and then
                 Cancel_Keys_Equal
                   (Result.Target_Key,
                    Pool.Servers (Result.Target_Server).Real_Key)
             else
               Last = 0);

   --  Pure pool observers.
   function Active_Client_Count (Pool : Pool_State) return Client_Count
     with Pre => Pool_Invariant (Pool);

   function Active_Server_Count (Pool : Pool_State) return Server_Count
     with Pre => Pool_Invariant (Pool);

   function Idle_Server_Count (Pool : Pool_State) return Server_Count
     with Pre => Pool_Invariant (Pool);

   function Wait_Queue_Length (Pool : Pool_State) return Queue_Count
     with Pre => Pool_Invariant (Pool);

   function Client_Status
     (Pool   : Pool_State;
      Client : Client_Id) return Client_State
   is (Pool.Clients (Client).State);

   function Server_Status
     (Pool   : Pool_State;
      Server : Server_Id) return Server_State
   is (Pool.Servers (Server).State);

end PG_Pooler.Pool;
