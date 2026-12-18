--  Pooler-safe unnamed Extended Query encoder, strict ReadyForQuery response
--  framing state machine, and non-generic command response decoder.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Wire.Frontend; use PG_Wire.Frontend;
with PG_Wire.Backend;  use PG_Wire.Backend;
with PG_Data.Types;   use PG_Data.Types;
with PG_Data.Values;  use PG_Data.Values;

package PG_Data.Protocol
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Integer_32;

   --  Pooler-compatible Extended Query batch encoder:
   --    Parse("", SQL, Param_OIDs)
   --    Bind("", "", Param_Formats, Param_Values, Param_Buf, [Result_Format])
   --    [Describe(Target_Portal, "")]
   --    Execute("", Max_Rows)
   --    Sync
   procedure Encode_Extended_Query
     (SQL              : Octet_Array;
      Params           : Param_List;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Data_Status;
      Result_Format    : Format_Code := Format_Binary;
      Include_Describe : Boolean     := True;
      Max_Rows         : Row_Limit   := 0)
     with Pre  => Is_Valid_Params (Params) and then SQL'Length > 0,
          Post =>
            (if Status = Data_OK then
               (if Include_Describe then Last >= 41 else Last >= 34)
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   type Transaction_Command is
     (Tx_Cmd_Begin,
      Tx_Cmd_Commit,
      Tx_Cmd_Rollback);

   procedure Encode_Transaction_Command
     (Cmd    : Transaction_Command;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          Last >= 34
          and then Last <= Output'Length
          and then Output (Output'First) = Frontend_Tag_Parse
          and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
          and then Decode_Int32 (Output, Output'First + Last - 4) = 4
        else
          Last = 0);

   --  Audits an encoded frontend batch to confirm all Parse/Bind/Describe/
   --  Execute/Close frames use unnamed ("") statements/portals and that the
   --  batch ends cleanly with a single Sync frame.
   procedure Verify_Pooler_Safe_Batch
     (Data        : Octet_Array;
      Is_Safe     : out Boolean;
      Frame_Count : out Natural;
      Status      : out Data_Status);

   type Exchange_Phase is
     (Ex_Idle,
      Ex_Awaiting_Parse,
      Ex_Awaiting_Bind,
      Ex_Awaiting_Describe,
      Ex_Reading_Rows,
      Ex_Awaiting_Ready,
      Ex_Error_Awaiting_Ready,
      Ex_Completed,
      Ex_Completed_With_Error,
      Ex_Protocol_Error);

   type Exchange_Event_Kind is
     (Event_Need_More_Data,
      Event_Progress,
      Event_Row_Description,
      Event_Data_Row,
      Event_Command_Complete,
      Event_Error_Response,
      Event_Completed,
      Event_Protocol_Error);

   type Exchange_Event is record
      Kind        : Exchange_Event_Kind := Event_Need_More_Data;
      Consumed    : Byte_Count          := 0;
      Has_Ready   : Boolean             := False;
      Tx_Status   : Transaction_Status  := Tx_Idle;
      Status      : Data_Status         := Data_OK;
      Wire_Error  : Error_Kind          := No_Error;
      Column_Overflow : Boolean         := False;
   end record;

   type Query_Exchange is record
      Phase            : Exchange_Phase     := Ex_Idle;
      Expect_Describe  : Boolean            := True;
      Has_Row_Desc     : Boolean            := False;
      Column_Count     : Column_Count_Type  := 0;
      Columns          : Column_Meta_Array  :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Row_Count        : UInt64             := 0;
      Has_Command_Tag  : Boolean            := False;
      Command_Kind     : PG_Wire.Backend.Command_Kind := Cmd_Other;
      Has_Row_Count    : Boolean            := False;
      Affected_Rows    : UInt64             := 0;
      Portal_Suspended : Boolean            := False;
      Has_Error        : Boolean            := False;
      Backend_Error    : Backend_Error_Info :=
        (Has_Error       => False,
         SQLSTATE        => Empty_SQLSTATE,
         Constraint_Kind => Constraint_None,
         Severity        => (Length => 0, Data => [others => 0]),
         Message         => (Length => 0, Data => [others => 0]),
         Detail          => (Length => 0, Data => [others => 0]),
         Constraint_Name => (Length => 0, Data => [others => 0]),
         Table_Name      => (Length => 0, Data => [others => 0]),
         Column_Name     => (Length => 0, Data => [others => 0]),
         Truncated       => False);
      Has_Ready        : Boolean            := False;
      Tx_Status        : Transaction_Status := Tx_Idle;
      Notice_Count     : Natural            := 0;
      Last_Status      : Data_Status        := Data_OK;
      Last_Wire_Error  : Error_Kind         := No_Error;
   end record;

   function Exchange_Invariant (Ex : Query_Exchange) return Boolean is
     (Ex.Has_Ready = (Ex.Phase in Ex_Completed | Ex_Completed_With_Error)
      and then Ex.Has_Error =
                 (Ex.Phase in Ex_Error_Awaiting_Ready
                            | Ex_Completed_With_Error)
      and then Ex.Backend_Error.Has_Error = Ex.Has_Error
      and then (if not Ex.Has_Row_Desc then Ex.Column_Count = 0));

   function Is_Exchange_Active (Ex : Query_Exchange) return Boolean is
     (Ex.Phase in Ex_Awaiting_Parse | Ex_Awaiting_Bind | Ex_Awaiting_Describe
                | Ex_Reading_Rows | Ex_Awaiting_Ready
                | Ex_Error_Awaiting_Ready);

   procedure Begin_Exchange
     (Ex              : out Query_Exchange;
      Expect_Describe : Boolean := True)
     with Post => Exchange_Invariant (Ex)
                  and then Ex.Phase = Ex_Awaiting_Parse
                  and then Is_Exchange_Active (Ex)
                  and then not Ex.Has_Ready;

   --  Consumes at most one backend frame from Data, enforces strict Extended
   --  Query protocol order, and surfaces ReadyForQuery only on completion.
   procedure Step_Backend
     (Ex    : in out Query_Exchange;
      Data  : Octet_Array;
      Event : out Exchange_Event;
      Row   : out Row_View)
     with Pre  => Exchange_Invariant (Ex) and then Is_Exchange_Active (Ex),
          Post =>
            Exchange_Invariant (Ex)
            and then
              (if Event.Kind = Event_Data_Row then
                 Row_Spans_In_Bounds (Row, Data)
                 and then not Ex.Has_Ready
                 and then Is_Exchange_Active (Ex)
                 and then Event.Consumed > 0
                 and then Event.Consumed <= Data'Length
               elsif Event.Kind = Event_Completed then
                 Ex.Has_Ready
                 and then Event.Has_Ready
                 and then Event.Tx_Status = Ex.Tx_Status
                 and then Ex.Phase in Ex_Completed | Ex_Completed_With_Error
                 and then Event.Consumed > 0
                 and then Event.Consumed <= Data'Length
               elsif Event.Kind = Event_Protocol_Error then
                 Event.Consumed = 0
                 and then not Ex.Has_Ready
                 and then not Event.Has_Ready
                 and then Ex.Phase = Ex_Protocol_Error
               elsif Event.Kind = Event_Need_More_Data then
                 Event.Consumed = 0
                 and then not Ex.Has_Ready
                 and then Is_Exchange_Active (Ex)
               else
                 Event.Consumed > 0
                 and then Event.Consumed <= Data'Length
                 and then not Ex.Has_Ready
                 and then Is_Exchange_Active (Ex));

   type Command_Result is record
      Outcome       : Operation_Outcome            := Outcome_Protocol_Error;
      Status        : Data_Status                  := Data_Incomplete_Response;
      Has_Ready     : Boolean                      := False;
      Tx_Status     : Transaction_Status           := Tx_Idle;
      Command_Kind  : PG_Wire.Backend.Command_Kind := Cmd_Other;
      Has_Row_Count : Boolean                      := False;
      Affected_Rows : UInt64                       := 0;
      Backend_Error : Backend_Error_Info           :=
        (Has_Error       => False,
         SQLSTATE        => Empty_SQLSTATE,
         Constraint_Kind => Constraint_None,
         Severity        => (Length => 0, Data => [others => 0]),
         Message         => (Length => 0, Data => [others => 0]),
         Detail          => (Length => 0, Data => [others => 0]),
         Constraint_Name => (Length => 0, Data => [others => 0]),
         Table_Name      => (Length => 0, Data => [others => 0]),
         Column_Name     => (Length => 0, Data => [others => 0]),
         Truncated       => False);
   end record;

   procedure Decode_Command_Response
     (Buffer          : Octet_Array;
      Result          : out Command_Result;
      Consumed        : out Byte_Count;
      Expect_Describe : Boolean := False)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

end PG_Data.Protocol;
