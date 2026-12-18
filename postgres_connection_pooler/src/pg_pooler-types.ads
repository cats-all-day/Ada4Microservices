--  Core bounded types, configuration, state/action records, and constant-time
--  Cancel_Key utilities for the Sans-I/O transaction-mode connection pooler.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Pooler.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   --  Static pool capacities (zero heap allocation).
   Max_Clients        : constant := 64;
   Max_Servers        : constant := 32;
   Max_Queue_Capacity : constant := Max_Clients;

   subtype Client_Count is Natural range 0 .. Max_Clients;
   subtype Client_Id is Positive range 1 .. Max_Clients;

   subtype Server_Count is Natural range 0 .. Max_Servers;
   subtype Server_Id is Positive range 1 .. Max_Servers;

   subtype Queue_Count is Natural range 0 .. Max_Queue_Capacity;
   subtype Queue_Capacity is Positive range 1 .. Max_Queue_Capacity;
   subtype Queue_Index is Positive range 1 .. Max_Queue_Capacity;

   Max_Pending_Ready : constant := 65_535;
   subtype Pending_Ready_Count is Natural range 0 .. Max_Pending_Ready;

   type Pool_Config is record
      Client_Cap : Client_Id      := Max_Clients;
      Server_Cap : Server_Id      := Max_Servers;
      Queue_Cap  : Queue_Capacity := Max_Queue_Capacity;
   end record;

   function Is_Valid_Config (Cfg : Pool_Config) return Boolean is
     (Cfg.Queue_Cap <= Cfg.Client_Cap);

   type Client_State is
     (Client_Free,
      Client_Idle,
      Client_Waiting,
      Client_Assigned,
      Client_Terminated,
      Client_Errored);

   type Server_State is
     (Server_Free,
      Server_Idle,
      Server_Assigned,
      Server_Tainted);

   type Copy_Mode is
     (Copy_None,
      Copy_In,
      Copy_Out,
      Copy_Both);

   type Pool_Error is
     (Pool_OK,
      Pool_Invalid_Config,
      Pool_Full,
      Pool_Wait_Queue_Full,
      Pool_Invalid_Slot,
      Pool_Invalid_Cancel_Key,
      Pool_Duplicate_Cancel_Key,
      Pool_Protocol_Error,
      Pool_Pending_Overflow,
      Pool_Wire_Error);

   type Client_Action_Kind is
     (Client_Act_None,
      Client_Act_Forward_To_Server,
      Client_Act_Queued,
      Client_Act_Queue_Full,
      Client_Act_Close_Client,
      Client_Act_Close_Both);

   type Client_Step_Result is record
      Error             : Pool_Error         := Pool_OK;
      Wire_Err          : Error_Kind         := No_Error;
      Action            : Client_Action_Kind := Client_Act_None;
      Has_Target_Server : Boolean            := False;
      Target_Server     : Server_Id          := 1;
      Consumed          : Byte_Count         := 0;
   end record;

   type Backend_Action_Kind is
     (Backend_Act_None,
      Backend_Act_Consume,
      Backend_Act_Forward_To_Client,
      Backend_Act_Forward_And_Release,
      Backend_Act_Forward_And_Taint,
      Backend_Act_Taint_Server);

   type Backend_Step_Result is record
      Error             : Pool_Error          := Pool_OK;
      Wire_Err          : Error_Kind          := No_Error;
      Action            : Backend_Action_Kind := Backend_Act_None;
      Has_Target_Client : Boolean             := False;
      Target_Client     : Client_Id           := 1;
      Server_Released   : Boolean             := False;
      Has_Woken_Client  : Boolean             := False;
      Woken_Client      : Client_Id           := 1;
      Consumed          : Byte_Count          := 0;
   end record;

   type Cancel_Route_Action is
     (Cancel_Forward,
      Cancel_Drop_Unknown,
      Cancel_Drop_Unlinked,
      Cancel_Drop_Invalid);

   type Cancel_Route_Result is record
      Action             : Cancel_Route_Action := Cancel_Drop_Invalid;
      Wire_Err           : Error_Kind          := No_Error;
      Has_Matched_Client : Boolean             := False;
      Matched_Client     : Client_Id           := 1;
      Has_Target_Server  : Boolean             := False;
      Target_Server      : Server_Id           := 1;
      Target_Version     : Protocol_Version    := Protocol_Version_3_2;
      Target_Key         : Cancel_Key;
   end record;

   type Wakeup_Result is record
      Has_Woken_Client : Boolean   := False;
      Woken_Client     : Client_Id := 1;
   end record;

   Zero_Cancel_Key : constant Cancel_Key :=
     (Backend_PID => 0,
      Key_Length  => Min_Cancel_Key_Length,
      Key_Bytes   => [others => 0]);

   --  Constant-time comparison over active Cancel_Key bytes (1 .. Key_Length).
   function Cancel_Keys_Equal (A, B : Cancel_Key) return Boolean
     with Post =>
       Cancel_Keys_Equal'Result =
         (A.Backend_PID = B.Backend_PID
          and then A.Key_Length = B.Key_Length
          and then
            (for all I in 1 .. A.Key_Length =>
               A.Key_Bytes (I) = B.Key_Bytes (I)));

   --  Zero unused trailing bytes beyond Key.Key_Length for canonical storage.
   function Normalize_Cancel_Key (Key : Cancel_Key) return Cancel_Key
     with Post =>
       Normalize_Cancel_Key'Result.Backend_PID = Key.Backend_PID
       and then Normalize_Cancel_Key'Result.Key_Length = Key.Key_Length
       and then Cancel_Keys_Equal (Normalize_Cancel_Key'Result, Key)
       and then
         (for all I in Key.Key_Length + 1 .. Max_Cancel_Key_Length =>
            Normalize_Cancel_Key'Result.Key_Bytes (I) = 0);

end PG_Pooler.Types;
