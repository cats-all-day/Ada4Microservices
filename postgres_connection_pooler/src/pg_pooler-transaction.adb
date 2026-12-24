--  Implementation of PG_Pooler.Transaction explicit Unit-of-Work state
--  machine integrated with PG_Pooler.Pool and PG_Pooler.RLS.

with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Wire.Frontend; use PG_Wire.Frontend;
with PG_Wire.Backend;  use PG_Wire.Backend;
with PG_Pooler.Wire;   use PG_Pooler.Wire;

package body PG_Pooler.Transaction
  with SPARK_Mode => On
is

   Empty_Frontend_Result : constant UoW_Frontend_Result :=
     (Error             => UoW_OK,
      Pool_Err          => Pool_OK,
      Wire_Err          => No_Error,
      Action            => Client_Act_None,
      Has_Target_Server => False,
      Target_Server     => 1,
      Bytes_Written     => 0);

   Empty_Backend_Result : constant UoW_Backend_Result :=
     (Error            => UoW_OK,
      Pool_Err         => Pool_OK,
      Wire_Err         => No_Error,
      Action           => Backend_Act_None,
      Server_Released  => False,
      Has_Woken_Client => False,
      Woken_Client     => 1,
      Commit_Aborted   => False,
      Consumed         => 0);

   Empty_Frames : constant Set_Config_Frames :=
     (Parse_Frame   => (First => 1, Length => 0),
      Bind_Frame    => (First => 1, Length => 0),
      Execute_Frame => (First => 1, Length => 0),
      Sync_Frame    => (First => 1, Length => 0),
      Total_Length  => 0);

   function Begin_SQL_Text (Options : Tx_Options) return String
     with Pre  => Is_Valid_Tx_Options (Options),
          Post => Begin_SQL_Text'Result'Length >= 5
                  and then Begin_SQL_Text'Result'Length <= 64;

   procedure Reconcile_UoW_After_Error
     (Pool : Pool_State;
      UoW  : in out Unit_Of_Work)
     with Pre  => Pool_Invariant (Pool)
                  and then UoW.Client <= Pool.Config.Client_Cap
                  and then Is_Valid_Tx_Options (UoW.Options),
          Post => UoW_Invariant (UoW, Pool)
                  and then UoW.Client = UoW.Client'Old
                  and then UoW.Phase not in UoW_Committed | UoW_Rolled_Back;

   procedure Reconcile_UoW_After_Error
     (Pool : Pool_State;
      UoW  : in out Unit_Of_Work)
   is
      C_State : constant Client_State := Pool.Clients (UoW.Client).State;
      Srv     : Server_Id;
   begin
      if C_State = Client_Assigned then
         Srv            := Pool.Clients (UoW.Client).Server;
         UoW.Has_Server := True;
         UoW.Server     := Srv;
         case Pool.Servers (Srv).Tx_Status is
            when Tx_In_Transaction =>
               UoW.Phase := UoW_Active;
            when Tx_Failed_Transaction =>
               UoW.Phase := UoW_Failed;
            when Tx_Idle =>
               UoW.Phase := UoW_Begin_Pending;
         end case;
      else
         UoW.Phase      := UoW_Errored;
         UoW.Has_Server := False;
         UoW.Server     := 1;
      end if;
   end Reconcile_UoW_After_Error;

   function Begin_SQL_Text (Options : Tx_Options) return String is
   begin
      case Options.Isolation is
         when Isolation_Default =>
            case Options.Access_Mode is
               when Access_Read_Write =>
                  return "BEGIN";
               when Access_Read_Only =>
                  return "BEGIN READ ONLY";
            end case;
         when Isolation_Read_Committed =>
            case Options.Access_Mode is
               when Access_Read_Write =>
                  return "BEGIN ISOLATION LEVEL READ COMMITTED READ WRITE";
               when Access_Read_Only =>
                  return "BEGIN ISOLATION LEVEL READ COMMITTED READ ONLY";
            end case;
         when Isolation_Repeatable_Read =>
            case Options.Access_Mode is
               when Access_Read_Write =>
                  return "BEGIN ISOLATION LEVEL REPEATABLE READ READ WRITE";
               when Access_Read_Only =>
                  return "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY";
            end case;
         when Isolation_Serializable =>
            case Options.Access_Mode is
               when Access_Read_Write =>
                  return "BEGIN ISOLATION LEVEL SERIALIZABLE READ WRITE";
               when Access_Read_Only =>
                  if Options.Deferrable then
                     return "BEGIN ISOLATION LEVEL SERIALIZABLE "
                       & "READ ONLY DEFERRABLE";
                  else
                     return "BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY";
                  end if;
            end case;
      end case;
   end Begin_SQL_Text;

   procedure Encode_Begin_Frame
     (Options : Tx_Options;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
   is
   begin
      Last := 0;
      if not Is_Valid_Tx_Options (Options) then
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      declare
         SQL : constant Octet_Array := From_String (Begin_SQL_Text (Options));
      begin
         Encode_Query (SQL, Output, Last, Status);
         if Is_OK (Status) and then Last < 11 then
            Last   := 0;
            Status := Make_Error (Malformed_Payload);
         end if;
      end;
   end Encode_Begin_Frame;

   procedure Encode_Commit_Frame
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      SQL : constant Octet_Array := From_String ("COMMIT");
   begin
      Encode_Query (SQL, Output, Last, Status);
      if Is_OK (Status) and then Last /= 12 then
         Last   := 0;
         Status := Make_Error (Malformed_Payload);
      end if;
   end Encode_Commit_Frame;

   procedure Encode_Rollback_Frame
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      SQL : constant Octet_Array := From_String ("ROLLBACK");
   begin
      Encode_Query (SQL, Output, Last, Status);
      if Is_OK (Status) and then Last /= 14 then
         Last   := 0;
         Status := Make_Error (Malformed_Payload);
      end if;
   end Encode_Rollback_Frame;

   procedure Initialize_UoW
     (Pool   : Pool_State;
      Client : Client_Id;
      UoW    : out Unit_Of_Work)
   is
   begin
      if Pool.Clients (Client).State = Client_Idle then
         UoW :=
           (Client              => Client,
            Has_Server          => False,
            Server              => 1,
            Phase               => UoW_Idle,
            Options             => Default_Tx_Options,
            RLS_Applied         => 0,
            Saw_Error_In_Commit => False);
      else
         UoW :=
           (Client              => Client,
            Has_Server          => False,
            Server              => 1,
            Phase               => UoW_Idle,
            Options             => Default_Tx_Options,
            RLS_Applied         => 0,
            Saw_Error_In_Commit => False);
      end if;
   end Initialize_UoW;

   procedure Begin_Unit_Of_Work
     (Pool    : in out Pool_State;
      UoW     : in out Unit_Of_Work;
      Options : Tx_Options;
      Output  : in out Octet_Array;
      Result  : out UoW_Frontend_Result)
   is
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      Step   : Client_Step_Result;
   begin
      Result := Empty_Frontend_Result;

      if not Is_Valid_Tx_Options (Options) then
         Result.Error := UoW_Invalid_Options;
         return;
      end if;

      Encode_Begin_Frame (Options, Output, Last, W_Stat);
      if not Is_OK (W_Stat) then
         Result.Error    := UoW_Wire_Error;
         Result.Wire_Err := W_Stat.Error;
         return;
      end if;

      PG_Pooler.Pool.On_Client_Frame
        (Pool   => Pool,
         Client => UoW.Client,
         Frame  => Output (Output'First .. Output'First + Last - 1),
         Result => Step);

      if Step.Action = Client_Act_Forward_To_Server then
         UoW.Options             := Options;
         UoW.Phase               := UoW_Begin_Pending;
         UoW.Has_Server          := True;
         UoW.Server              := Step.Target_Server;
         UoW.RLS_Applied         := 0;
         UoW.Saw_Error_In_Commit := False;
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Forward_To_Server,
            Has_Target_Server => True,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => Last);
      elsif Step.Action = Client_Act_Queued then
         UoW.Options             := Options;
         UoW.Phase               := UoW_Begin_Queued;
         UoW.Has_Server          := False;
         UoW.Server              := 1;
         UoW.RLS_Applied         := 0;
         UoW.Saw_Error_In_Commit := False;
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Queued,
            Has_Target_Server => False,
            Target_Server     => 1,
            Bytes_Written     => 0);
      elsif Step.Action = Client_Act_Queue_Full then
         if Pool.Clients (UoW.Client).State /= Client_Idle then
            Reconcile_UoW_After_Error (Pool, UoW);
         end if;
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Client_Act_Queue_Full,
            Has_Target_Server => False,
            Target_Server     => 1,
            Bytes_Written     => 0);
      else
         Reconcile_UoW_After_Error (Pool, UoW);
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Step.Action,
            Has_Target_Server => Step.Has_Target_Server,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => 0);
      end if;
   end Begin_Unit_Of_Work;

   procedure Resume_Queued_Begin
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
   is
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      Step   : Client_Step_Result;
   begin
      Result := Empty_Frontend_Result;

      if Pool.Clients (UoW.Client).State /= Client_Assigned then
         Result.Error := UoW_Invalid_State;
         return;
      end if;

      Encode_Begin_Frame (UoW.Options, Output, Last, W_Stat);
      if not Is_OK (W_Stat) then
         Result.Error    := UoW_Wire_Error;
         Result.Wire_Err := W_Stat.Error;
         return;
      end if;

      PG_Pooler.Pool.On_Client_Frame
        (Pool   => Pool,
         Client => UoW.Client,
         Frame  => Output (Output'First .. Output'First + Last - 1),
         Result => Step);

      if Step.Action = Client_Act_Forward_To_Server then
         UoW.Phase      := UoW_Begin_Pending;
         UoW.Has_Server := True;
         UoW.Server     := Step.Target_Server;
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Forward_To_Server,
            Has_Target_Server => True,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => Last);
      else
         Reconcile_UoW_After_Error (Pool, UoW);
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Step.Action,
            Has_Target_Server => Step.Has_Target_Server,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => 0);
      end if;
   end Resume_Queued_Begin;

   procedure Apply_RLS_Binding
     (Pool    : in out Pool_State;
      UoW     : in out Unit_Of_Work;
      Binding : RLS_Binding;
      Output  : in out Octet_Array;
      Frames  : out Set_Config_Frames;
      Result  : out UoW_Frontend_Result)
   is
      W_Stat : Wire_Status;

      procedure Submit_One
        (Span : Byte_Span;
         OK   : out Boolean)
        with Pre  => Pool_Invariant (Pool)
                     and then UoW_Invariant (UoW, Pool)
                     and then UoW.Phase = UoW_Active
                     and then Span.Length > 0
                     and then Span_In_Bounds (Span, Output),
             Post => Pool_Invariant (Pool)
                     and then UoW_Invariant (UoW, Pool)
                     and then UoW.Client = UoW.Client'Old
                     and then
                       (if OK then
                          UoW.Phase = UoW_Active
                          and then UoW.Has_Server
                          and then UoW.Server = UoW.Server'Old
                        else
                          Result.Error /= UoW_OK);

      procedure Submit_One
        (Span : Byte_Span;
         OK   : out Boolean)
      is
         Step : Client_Step_Result;
      begin
         PG_Pooler.Pool.On_Client_Frame
           (Pool   => Pool,
            Client => UoW.Client,
            Frame  => Output (Span.First .. Span.First + Span.Length - 1),
            Result => Step);

         if Step.Action = Client_Act_Forward_To_Server then
            OK := True;
         else
            OK := False;
            Reconcile_UoW_After_Error (Pool, UoW);
            Result :=
              (Error             => UoW_Pool_Error,
               Pool_Err          => Step.Error,
               Wire_Err          => Step.Wire_Err,
               Action            => Step.Action,
               Has_Target_Server => Step.Has_Target_Server,
               Target_Server     => Step.Target_Server,
               Bytes_Written     => 0);
         end if;
      end Submit_One;

      Step_OK : Boolean;
   begin
      Frames := Empty_Frames;
      Result := Empty_Frontend_Result;

      if not Is_Valid_Binding (Binding) then
         Result.Error := UoW_Invalid_RLS_Binding;
         return;
      end if;

      if not Server_Ready_For_Control (Pool, UoW.Server) then
         Result.Error := UoW_Invalid_State;
         return;
      end if;

      Encode_Set_Config (Binding, Output, Frames, W_Stat);
      if not Is_OK (W_Stat) then
         Frames          := Empty_Frames;
         Result.Error    := UoW_Wire_Error;
         Result.Wire_Err := W_Stat.Error;
         return;
      end if;

      Submit_One (Frames.Parse_Frame, Step_OK);
      if not Step_OK then
         Frames := Empty_Frames;
         return;
      end if;

      Submit_One (Frames.Bind_Frame, Step_OK);
      if not Step_OK then
         Frames := Empty_Frames;
         return;
      end if;

      Submit_One (Frames.Execute_Frame, Step_OK);
      if not Step_OK then
         Frames := Empty_Frames;
         return;
      end if;

      Submit_One (Frames.Sync_Frame, Step_OK);
      if not Step_OK then
         Frames := Empty_Frames;
         return;
      end if;

      UoW.Phase := UoW_RLS_Pending;
      Result :=
        (Error             => UoW_OK,
         Pool_Err          => Pool_OK,
         Wire_Err          => No_Error,
         Action            => Client_Act_Forward_To_Server,
         Has_Target_Server => True,
         Target_Server     => UoW.Server,
         Bytes_Written     => Frames.Total_Length);
   end Apply_RLS_Binding;

   procedure On_Work_Frame
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Frame  : Octet_Array;
      Result : out UoW_Frontend_Result)
   is
      Step : Client_Step_Result;
   begin
      PG_Pooler.Pool.On_Client_Frame
        (Pool   => Pool,
         Client => UoW.Client,
         Frame  => Frame,
         Result => Step);

      if Step.Action = Client_Act_Forward_To_Server then
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Forward_To_Server,
            Has_Target_Server => True,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => Step.Consumed);
      else
         Reconcile_UoW_After_Error (Pool, UoW);
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Step.Action,
            Has_Target_Server => Step.Has_Target_Server,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => 0);
      end if;
   end On_Work_Frame;

   procedure Commit_Unit_Of_Work
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
   is
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      Step   : Client_Step_Result;
   begin
      Result := Empty_Frontend_Result;

      if not Server_Ready_For_Control (Pool, UoW.Server) then
         Result.Error := UoW_Invalid_State;
         return;
      end if;

      Encode_Commit_Frame (Output, Last, W_Stat);
      if not Is_OK (W_Stat) then
         Result.Error    := UoW_Wire_Error;
         Result.Wire_Err := W_Stat.Error;
         return;
      end if;

      PG_Pooler.Pool.On_Client_Frame
        (Pool   => Pool,
         Client => UoW.Client,
         Frame  => Output (Output'First .. Output'First + Last - 1),
         Result => Step);

      if Step.Action = Client_Act_Forward_To_Server then
         UoW.Phase               := UoW_Commit_Pending;
         UoW.Saw_Error_In_Commit := False;
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Forward_To_Server,
            Has_Target_Server => True,
            Target_Server     => UoW.Server,
            Bytes_Written     => Last);
      else
         Reconcile_UoW_After_Error (Pool, UoW);
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Step.Action,
            Has_Target_Server => Step.Has_Target_Server,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => 0);
      end if;
   end Commit_Unit_Of_Work;

   procedure Rollback_Unit_Of_Work
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Output : in out Octet_Array;
      Result : out UoW_Frontend_Result)
   is
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      Step   : Client_Step_Result;
   begin
      Result := Empty_Frontend_Result;

      if not Server_Ready_For_Control (Pool, UoW.Server) then
         Result.Error := UoW_Invalid_State;
         return;
      end if;

      Encode_Rollback_Frame (Output, Last, W_Stat);
      if not Is_OK (W_Stat) then
         Result.Error    := UoW_Wire_Error;
         Result.Wire_Err := W_Stat.Error;
         return;
      end if;

      PG_Pooler.Pool.On_Client_Frame
        (Pool   => Pool,
         Client => UoW.Client,
         Frame  => Output (Output'First .. Output'First + Last - 1),
         Result => Step);

      if Step.Action = Client_Act_Forward_To_Server then
         UoW.Phase := UoW_Rollback_Pending;
         Result :=
           (Error             => UoW_OK,
            Pool_Err          => Pool_OK,
            Wire_Err          => No_Error,
            Action            => Client_Act_Forward_To_Server,
            Has_Target_Server => True,
            Target_Server     => UoW.Server,
            Bytes_Written     => Last);
      else
         Reconcile_UoW_After_Error (Pool, UoW);
         Result :=
           (Error             => UoW_Pool_Error,
            Pool_Err          => Step.Error,
            Wire_Err          => Step.Wire_Err,
            Action            => Step.Action,
            Has_Target_Server => Step.Has_Target_Server,
            Target_Server     => Step.Target_Server,
            Bytes_Written     => 0);
      end if;
   end Rollback_Unit_Of_Work;

   procedure On_Backend_Frame
     (Pool   : in out Pool_State;
      UoW    : in out Unit_Of_Work;
      Frame  : Octet_Array;
      Result : out UoW_Backend_Result)
   is
      B_Kind   : Backend_Message_Kind;
      Hdr      : Message_Header;
      W_Stat   : Wire_Status;
      Pool_Res : Backend_Step_Result;
      Srv      : constant Server_Id := UoW.Server;
      Tx       : Transaction_Status;
   begin
      Result := Empty_Backend_Result;

      Inspect_Backend_Frame (Frame, B_Kind, Hdr, W_Stat);
      if not Is_OK (W_Stat) or else Hdr.Total_Size = 0 then
         B_Kind := Msg_Unknown;
      end if;

      PG_Pooler.Pool.On_Backend_Frame
        (Pool   => Pool,
         Server => Srv,
         Frame  => Frame,
         Result => Pool_Res);

      Result.Pool_Err         := Pool_Res.Error;
      Result.Wire_Err         := Pool_Res.Wire_Err;
      Result.Action           := Pool_Res.Action;
      Result.Server_Released  := Pool_Res.Server_Released;
      Result.Has_Woken_Client := Pool_Res.Has_Woken_Client;
      Result.Woken_Client     := Pool_Res.Woken_Client;
      Result.Consumed         := Pool_Res.Consumed;

      if Pool_Res.Server_Released then
         UoW.Has_Server := False;
         UoW.Server     := 1;

         case UoW.Phase is
            when UoW_Commit_Pending =>
               if UoW.Saw_Error_In_Commit then
                  UoW.Phase             := UoW_Rolled_Back;
                  Result.Commit_Aborted := True;
                  Result.Error          := UoW_Commit_Aborted;
               else
                  UoW.Phase    := UoW_Committed;
                  Result.Error := UoW_OK;
               end if;

            when UoW_Rollback_Pending =>
               UoW.Phase    := UoW_Rolled_Back;
               Result.Error := UoW_OK;

            when UoW_Begin_Pending | UoW_RLS_Pending
               | UoW_Active | UoW_Failed =>
               UoW.Phase    := UoW_Errored;
               Result.Error := UoW_Unexpected_Release;

            when UoW_Idle | UoW_Begin_Queued
               | UoW_Committed | UoW_Rolled_Back | UoW_Errored =>
               UoW.Phase    := UoW_Errored;
               Result.Error := UoW_Invalid_State;
         end case;
         return;
      end if;

      if Pool_Res.Action /= Backend_Act_Forward_To_Client then
         Reconcile_UoW_After_Error (Pool, UoW);
         Result.Error := UoW_Server_Tainted;
         return;
      end if;

      --  Non-fatal ErrorResponse during COMMIT means PostgreSQL will roll back
      --  and follow up with ReadyForQuery('I').
      if B_Kind = Msg_Error_Response and then UoW.Phase = UoW_Commit_Pending
      then
         UoW.Saw_Error_In_Commit := True;
         Result.Error            := UoW_OK;
         return;
      end if;

      Tx := Pool.Servers (Srv).Tx_Status;

      if B_Kind = Msg_Ready_For_Query then
         case UoW.Phase is
            when UoW_Begin_Pending =>
               if Tx = Tx_In_Transaction then
                  UoW.Phase    := UoW_Active;
                  Result.Error := UoW_OK;
               elsif Tx = Tx_Failed_Transaction then
                  UoW.Phase    := UoW_Failed;
                  Result.Error := UoW_OK;
               else
                  Result.Error := UoW_OK;
               end if;

            when UoW_RLS_Pending =>
               if Tx = Tx_In_Transaction then
                  if UoW.RLS_Applied < Max_RLS_Applied then
                     UoW.RLS_Applied := UoW.RLS_Applied + 1;
                  end if;
                  UoW.Phase    := UoW_Active;
                  Result.Error := UoW_OK;
               elsif Tx = Tx_Failed_Transaction then
                  UoW.Phase    := UoW_Failed;
                  Result.Error := UoW_OK;
               else
                  Result.Error := UoW_OK;
               end if;

            when UoW_Active =>
               if Tx = Tx_Failed_Transaction then
                  UoW.Phase    := UoW_Failed;
                  Result.Error := UoW_OK;
               elsif Tx = Tx_In_Transaction then
                  Result.Error := UoW_OK;
               else
                  --  Unexpected Tx_Idle without release (e.g., pipelined):
                  --  transition to UoW_Begin_Pending is wrong; keep pooler
                  --  invariant by marking UoW_Rollback_Pending only if
                  --  needed, or tainting via protocol state. Here UoW_Active
                  --  requires Tx_In_Transaction, so UoW_Rollback_Pending
                  --  holds the server until final ReadyForQuery('I') release.
                  UoW.Phase    := UoW_Rollback_Pending;
                  Result.Error := UoW_Unexpected_Release;
               end if;

            when UoW_Failed =>
               if Tx = Tx_Failed_Transaction then
                  Result.Error := UoW_OK;
               elsif Tx = Tx_In_Transaction then
                  UoW.Phase    := UoW_Active;
                  Result.Error := UoW_OK;
               else
                  UoW.Phase    := UoW_Rollback_Pending;
                  Result.Error := UoW_Unexpected_Release;
               end if;

            when UoW_Commit_Pending | UoW_Rollback_Pending =>
               Result.Error := UoW_OK;

            when UoW_Idle | UoW_Begin_Queued
               | UoW_Committed | UoW_Rolled_Back | UoW_Errored =>
               Result.Error := UoW_Invalid_State;
         end case;
      else
         --  Non-ReadyForQuery frame (CommandComplete, DataRow, etc.).
         --  Maintain UoW_Invariant on Tx_Status for UoW_Active / UoW_Failed.
         if UoW.Phase = UoW_Active and then Tx /= Tx_In_Transaction then
            if Tx = Tx_Failed_Transaction then
               UoW.Phase := UoW_Failed;
            else
               UoW.Phase := UoW_Rollback_Pending;
            end if;
         elsif UoW.Phase = UoW_Failed and then Tx /= Tx_Failed_Transaction
         then
            if Tx = Tx_In_Transaction then
               UoW.Phase := UoW_Active;
            else
               UoW.Phase := UoW_Rollback_Pending;
            end if;
         end if;
         Result.Error := UoW_OK;
      end if;
   end On_Backend_Frame;

   procedure Abort_Unit_Of_Work
     (Pool            : in out Pool_State;
      UoW             : in out Unit_Of_Work;
      Tainted_Server  : out Boolean;
      Affected_Server : out Server_Id)
   is
   begin
      Disconnect_Client (Pool, UoW.Client, Tainted_Server, Affected_Server);
      UoW.Phase      := UoW_Errored;
      UoW.Has_Server := False;
      UoW.Server     := 1;
   end Abort_Unit_Of_Work;

end PG_Pooler.Transaction;
