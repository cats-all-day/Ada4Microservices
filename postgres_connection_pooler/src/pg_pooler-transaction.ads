--  Explicit PostgreSQL Unit-of-Work (BEGIN / COMMIT / ROLLBACK) transaction
--  state machine integrated with PG_Pooler.Pool (enforcing the Tx_Status = 'I'
--  server release invariant) and transaction-local RLS context bindings
--  (PG_Pooler.RLS: SELECT set_config($1, $2, true)).

with PG_Wire.Types;   use PG_Wire.Types;
with PG_Pooler.Types; use PG_Pooler.Types;
with PG_Pooler.Pool;  use PG_Pooler.Pool;
with PG_Pooler.RLS;   use PG_Pooler.RLS;

package PG_Pooler.Transaction
  with Pure, SPARK_Mode => On
is

   type Tx_Isolation_Level is
     (Isolation_Default,
      Isolation_Read_Committed,
      Isolation_Repeatable_Read,
      Isolation_Serializable);

   type Tx_Access_Mode is
     (Access_Read_Write,
      Access_Read_Only);

   type Tx_Options is record
      Isolation   : Tx_Isolation_Level := Isolation_Default;
      Access_Mode : Tx_Access_Mode     := Access_Read_Write;
      Deferrable  : Boolean            := False;
   end record;

   Default_Tx_Options : constant Tx_Options :=
     (Isolation   => Isolation_Default,
      Access_Mode => Access_Read_Write,
      Deferrable  => False);

   --  PostgreSQL DEFERRABLE only has effect for SERIALIZABLE READ ONLY.
   function Is_Valid_Tx_Options (Opts : Tx_Options) return Boolean is
     (if Opts.Deferrable then
        Opts.Isolation = Isolation_Serializable
        and then Opts.Access_Mode = Access_Read_Only);

   type UoW_Phase is
     (UoW_Idle,
      UoW_Begin_Queued,
      UoW_Begin_Pending,
      UoW_RLS_Pending,
      UoW_Active,
      UoW_Failed,
      UoW_Commit_Pending,
      UoW_Rollback_Pending,
      UoW_Committed,
      UoW_Rolled_Back,
      UoW_Errored);

   type UoW_Error is
     (UoW_OK,
      UoW_Invalid_State,
      UoW_Invalid_Options,
      UoW_Invalid_RLS_Binding,
      UoW_Pool_Error,
      UoW_Wire_Error,
      UoW_Commit_Aborted,
      UoW_Unexpected_Release,
      UoW_Server_Tainted);

   Max_RLS_Applied : constant := 65_535;
   subtype RLS_Applied_Count is Natural range 0 .. Max_RLS_Applied;

   type Unit_Of_Work is record
      Client              : Client_Id         := 1;
      Has_Server          : Boolean           := False;
      Server              : Server_Id         := 1;
      Phase               : UoW_Phase         := UoW_Idle;
      Options             : Tx_Options        := Default_Tx_Options;
      RLS_Applied         : RLS_Applied_Count := 0;
      Saw_Error_In_Commit : Boolean           := False;
   end record;

   type UoW_Frontend_Result is record
      Error             : UoW_Error          := UoW_OK;
      Pool_Err          : Pool_Error         := Pool_OK;
      Wire_Err          : Error_Kind         := No_Error;
      Action            : Client_Action_Kind := Client_Act_None;
      Has_Target_Server : Boolean            := False;
      Target_Server     : Server_Id          := 1;
      Bytes_Written     : Byte_Count         := 0;
   end record;

   type UoW_Backend_Result is record
      Error            : UoW_Error           := UoW_OK;
      Pool_Err         : Pool_Error          := Pool_OK;
      Wire_Err         : Error_Kind          := No_Error;
      Action           : Backend_Action_Kind := Backend_Act_None;
      Server_Released  : Boolean             := False;
      Has_Woken_Client : Boolean             := False;
      Woken_Client     : Client_Id           := 1;
      Commit_Aborted   : Boolean             := False;
      Consumed         : Byte_Count          := 0;
   end record;

   function UoW_Has_Active_Server (Phase : UoW_Phase) return Boolean is
     (Phase in UoW_Begin_Pending | UoW_RLS_Pending | UoW_Active
             | UoW_Failed | UoW_Commit_Pending | UoW_Rollback_Pending);

   function UoW_Is_Terminal (Phase : UoW_Phase) return Boolean is
     (Phase in UoW_Committed | UoW_Rolled_Back | UoW_Errored);

   --  Server is synchronized with no in-flight ReadyForQuery, unsynced
   --  extended query, or active COPY stream.
   function Server_Ready_For_Control
     (Pool   : Pool_State;
      Server : Server_Id) return Boolean
   is
     (Pool.Servers (Server).State = Server_Assigned
      and then Pool.Servers (Server).Pending_Ready = 0
      and then not Pool.Servers (Server).Has_Unsynced_Extended
      and then Pool.Servers (Server).Copy = Copy_None);

   --  Core Unit-of-Work invariant tying UoW lifecycle strictly to Pool_State:
   --   * Active transaction phases hold an exclusive 1-to-1 Server_Assigned
   --     link with Pool.Clients (UoW.Client).
   --   * UoW_Active requires backend Tx_Status = Tx_In_Transaction ('T').
   --   * UoW_Failed requires backend Tx_Status = Tx_Failed_Transaction ('E').
   --   * UoW_Committed and UoW_Rolled_Back require the server to have been
   --     released back to the pool (Client_Idle, not Has_Server).
   function UoW_Invariant
     (UoW  : Unit_Of_Work;
      Pool : Pool_State) return Boolean
   is
     (UoW.Client <= Pool.Config.Client_Cap
      and then Is_Valid_Tx_Options (UoW.Options)
      and then UoW.Has_Server = UoW_Has_Active_Server (UoW.Phase)
      and then
        (case UoW.Phase is
           when UoW_Idle =>
             Pool.Clients (UoW.Client).State = Client_Idle,
           when UoW_Begin_Queued =>
             Pool.Clients (UoW.Client).State in
               Client_Waiting | Client_Assigned,
           when UoW_Begin_Pending | UoW_RLS_Pending
              | UoW_Commit_Pending | UoW_Rollback_Pending =>
             UoW.Server <= Pool.Config.Server_Cap
             and then Pool.Clients (UoW.Client).State = Client_Assigned
             and then Pool.Clients (UoW.Client).Has_Server
             and then Pool.Clients (UoW.Client).Server = UoW.Server
             and then Pool.Servers (UoW.Server).State = Server_Assigned
             and then Pool.Servers (UoW.Server).Has_Client
             and then Pool.Servers (UoW.Server).Client = UoW.Client,
           when UoW_Active =>
             UoW.Server <= Pool.Config.Server_Cap
             and then Pool.Clients (UoW.Client).State = Client_Assigned
             and then Pool.Clients (UoW.Client).Has_Server
             and then Pool.Clients (UoW.Client).Server = UoW.Server
             and then Pool.Servers (UoW.Server).State = Server_Assigned
             and then Pool.Servers (UoW.Server).Has_Client
             and then Pool.Servers (UoW.Server).Client = UoW.Client
             and then Pool.Servers (UoW.Server).Tx_Status = Tx_In_Transaction,
           when UoW_Failed =>
             UoW.Server <= Pool.Config.Server_Cap
             and then Pool.Clients (UoW.Client).State = Client_Assigned
             and then Pool.Clients (UoW.Client).Has_Server
             and then Pool.Clients (UoW.Client).Server = UoW.Server
             and then Pool.Servers (UoW.Server).State = Server_Assigned
             and then Pool.Servers (UoW.Server).Has_Client
             and then Pool.Servers (UoW.Server).Client = UoW.Client
             and then
               Pool.Servers (UoW.Server).Tx_Status = Tx_Failed_Transaction,
           when UoW_Committed | UoW_Rolled_Back =>
             Pool.Clients (UoW.Client).State = Client_Idle
             and then not Pool.Clients (UoW.Client).Has_Server,
           when UoW_Errored =>
             not Pool.Clients (UoW.Client).Has_Server));

   --  Wire frame encoders for transaction boundary statements.
   procedure Encode_Begin_Frame
     (Options : Tx_Options;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Is_Valid_Tx_Options (Options)
          and then Last >= 11
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Encode_Commit_Frame
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 12
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Encode_Rollback_Frame
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 14
          and then Last <= Output'Length
        else
          Last = 0);

   --  Bind a fresh Unit_Of_Work to a registered idle pool client.
   procedure Initialize_UoW
     (Pool   : Pool_State;
      Client : Client_Id;
      UoW    : out Unit_Of_Work)
     with Pre  => Pool_Invariant (Pool)
                  and then Client <= Pool.Config.Client_Cap
                  and then Pool.Clients (Client).State = Client_Idle,
          Post => UoW_Invariant (UoW, Pool)
                  and then UoW.Client = Client
                  and then UoW.Phase = UoW_Idle
                  and then not UoW.Has_Server
                  and then UoW.RLS_Applied = 0;

   --  Start a Unit-of-Work by encoding BEGIN and submitting it to Pool.
   --  Transitions to UoW_Begin_Pending (forwarded to assigned server) or
   --  UoW_Begin_Queued (placed in Pool.Wait_Queue when all servers are busy).
   procedure Begin_Unit_Of_Work
     (Pool    : in out Pool_State;
      UoW     : in out Unit_Of_Work;
      Options : Tx_Options;
      Output  : in out Octet_Array;
      Result  : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Idle,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Action = Client_Act_Forward_To_Server then
                       Result.Error = UoW_OK
                       and then UoW.Phase = UoW_Begin_Pending
                       and then UoW.Has_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server
                       and then Result.Bytes_Written > 0
                       and then Result.Bytes_Written <= Output'Length
                     elsif Result.Action = Client_Act_Queued then
                       Result.Error = UoW_OK
                       and then UoW.Phase = UoW_Begin_Queued
                       and then not UoW.Has_Server);

   --  Resume a queued BEGIN once the pooler has woken UoW.Client and
   --  assigned a clean backend server to it.
   procedure Resume_Queued_Begin
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Begin_Queued,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Error = UoW_OK then
                       Result.Action = Client_Act_Forward_To_Server
                       and then UoW.Phase = UoW_Begin_Pending
                       and then UoW.Has_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server
                       and then Result.Bytes_Written > 0
                       and then Result.Bytes_Written <= Output'Length);

   --  Apply a parameterized transaction-local RLS binding:
   --    SELECT set_config($1, $2, true)
   --  Enforced by precondition to run ONLY inside an active transaction
   --  (UoW_Active => Tx_Status = Tx_In_Transaction).
   procedure Apply_RLS_Binding
     (Pool    : in out Pool_State;
      UoW     : in out Unit_Of_Work;
      Binding : RLS_Binding;
      Output  : in out Octet_Array;
      Frames  : out Set_Config_Frames;
      Result  : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Active,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Error = UoW_OK then
                       Is_Valid_Binding (Binding)
                       and then UoW.Phase = UoW_RLS_Pending
                       and then UoW.Has_Server
                       and then UoW.Server = UoW.Server'Old
                       and then Result.Action = Client_Act_Forward_To_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server
                       and then Frames_In_Bounds (Frames, Output)
                       and then Result.Bytes_Written = Frames.Total_Length
                     else
                       Frames.Total_Length = 0);

   --  Submit an application query frame while inside an active transaction.
   procedure On_Work_Frame
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Frame  : Octet_Array;
      Result : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Active,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Error = UoW_OK then
                       UoW.Phase = UoW_Active
                       and then UoW.Has_Server
                       and then UoW.Server = UoW.Server'Old
                       and then Result.Action = Client_Act_Forward_To_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server);

   --  Issue COMMIT for an active, synchronized Unit-of-Work.
   procedure Commit_Unit_Of_Work
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Active,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Error = UoW_OK then
                       UoW.Phase = UoW_Commit_Pending
                       and then UoW.Has_Server
                       and then UoW.Server = UoW.Server'Old
                       and then Result.Action = Client_Act_Forward_To_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server
                       and then Result.Bytes_Written = 12
                       and then Result.Bytes_Written <= Output'Length);

   --  Issue ROLLBACK for an active or failed (Tx_Status = 'E') Unit-of-Work.
   procedure Rollback_Unit_Of_Work
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase in UoW_Active | UoW_Failed,
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if Result.Error = UoW_OK then
                       UoW.Phase = UoW_Rollback_Pending
                       and then UoW.Has_Server
                       and then UoW.Server = UoW.Server'Old
                       and then Result.Action = Client_Act_Forward_To_Server
                       and then Result.Has_Target_Server
                       and then Result.Target_Server = UoW.Server
                       and then Result.Bytes_Written = 14
                       and then Result.Bytes_Written <= Output'Length);

   --  Advance both Pool and Unit_Of_Work on a backend frame from UoW.Server.
   --  Proves end-to-end that UoW_Committed / UoW_Rolled_Back are reachable
   --  ONLY when PG_Pooler.Pool releases the server on ReadyForQuery('I').
   procedure On_Backend_Frame
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Frame  : Octet_Array;
      Result : out UoW_Backend_Result)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW_Has_Active_Server (UoW.Phase),
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then
                    (if UoW.Phase in UoW_Committed | UoW_Rolled_Back then
                       Result.Server_Released
                       and then not UoW.Has_Server
                       and then Pool.Clients (UoW.Client).State = Client_Idle);

   --  Abort an in-progress Unit-of-Work by disconnecting the client from Pool
   --  (tainting the assigned server if one is held).
   procedure Abort_Unit_Of_Work
     (Pool            : in out Pool_State;
      UoW             : in out Unit_Of_Work;
      Tainted_Server  : out Boolean;
      Affected_Server : out Server_Id)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool),
          Post => Pool_Invariant (Pool)
                  and then UoW_Invariant (UoW, Pool)
                  and then UoW.Phase = UoW_Errored
                  and then not UoW.Has_Server
                  and then Pool.Clients (UoW.Client).State = Client_Free;

end PG_Pooler.Transaction;
