--  Custom parameterized query support (@Query equivalent) with typed
--  parameter binding, typed row mapping, statically bounded result sets, and
--  strict ReadyForQuery completion framing.

with Interfaces;
with PG_Wire.Types;    use PG_Wire.Types;
with PG_Wire.Frontend; use PG_Wire.Frontend;
with PG_Wire.Codec;    use PG_Wire.Codec;
with PG_Data.Types;    use PG_Data.Types;
with PG_Data.Values;   use PG_Data.Values;
with PG_Data.Protocol; use PG_Data.Protocol;

package PG_Data.Query
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_32;

   --  Non-generic query & command encoders (always unnamed).
   procedure Encode_Query
     (SQL           : Octet_Array;
      Params        : Param_List;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Data_Status;
      Result_Format : Format_Code := Format_Binary;
      Max_Rows      : Row_Limit   := 0)
     with Pre  => Is_Valid_Params (Params) and then SQL'Length > 0,
          Post =>
            (if Status = Data_OK then
               Last >= 41
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Encode_Command
     (SQL    : Octet_Array;
      Params : Param_List;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params) and then SQL'Length > 0,
          Post =>
            (if Status = Data_OK then
               Last >= 34
               and then Last <= Output'Length
               and then Output (Output'First) = Frontend_Tag_Parse
               and then Output (Output'First + Last - 5) = Frontend_Tag_Sync
               and then Decode_Int32 (Output, Output'First + Last - 4) = 4
             else
               Last = 0);

   procedure Decode_Command
     (Buffer   : Octet_Array;
      Result   : out Command_Result;
      Consumed : out Byte_Count)
     with Post =>
       (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
       and then Consumed <= Buffer'Length;

   type Row_Overflow_Policy is (Reject_Overflow, Track_Has_More);

   generic
      type Row_Type is private;
      Default_Row     : Row_Type;
      Max_Rows        : Positive;
      with procedure Map_Row
        (Row    : Row_View;
         Data   : Octet_Array;
         Item   : out Row_Type;
         Status : out Data_Status);
   package Bounded_Query is

      subtype Row_Count_Type is Natural range 0 .. Max_Rows;
      subtype Row_Index is Positive range 1 .. Max_Rows;
      type Row_Array is array (Row_Index) of Row_Type;

      type Query_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Count         : Row_Count_Type     := 0;
         Rows          : Row_Array          := [others => Default_Row];
         Has_More_Rows : Boolean            := False;
         Affected_Rows : UInt64             := 0;
         Backend_Error : Backend_Error_Info :=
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

      type Runner is record
         Exchange      : Query_Exchange;
         Policy        : Row_Overflow_Policy := Reject_Overflow;
         Finished      : Boolean             := False;
         Count         : Row_Count_Type      := 0;
         Rows          : Row_Array           := [others => Default_Row];
         Has_More_Rows : Boolean             := False;
         Failed        : Boolean             := False;
         Fail_Outcome  : Operation_Outcome   := Outcome_OK;
         Fail_Status   : Data_Status         := Data_OK;
      end record;

      function Runner_Valid (R : Runner) return Boolean is
        (Exchange_Invariant (R.Exchange)
         and then R.Finished = not Is_Exchange_Active (R.Exchange)
         and then (if not R.Finished then not R.Exchange.Has_Ready)
         and then
           (R.Failed = False
            or else R.Fail_Outcome in
              Outcome_Buffer_Overflow | Outcome_Decode_Error));

      procedure Start
        (R               : out Runner;
         Expect_Describe : Boolean             := True;
         Overflow_Policy : Row_Overflow_Policy := Reject_Overflow)
        with Post => Runner_Valid (R)
                     and then not R.Finished
                     and then R.Count = 0
                     and then not R.Failed;

      procedure Feed_Frame
        (R        : in out Runner;
         Data     : Octet_Array;
         Consumed : out Byte_Count;
         Status   : out Data_Status)
        with Pre  => Runner_Valid (R) and then not R.Finished,
             Post => Runner_Valid (R) and then Consumed <= Data'Length;

      procedure Extract_Result
        (R      : Runner;
         Result : out Query_Result)
        with Pre  => Runner_Valid (R) and then R.Finished,
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
               and then (if Result.Outcome = Outcome_Empty then
                           Result.Count = 0)
               and then (if Result.Outcome = Outcome_OK then
                           Result.Count >= 1);

      procedure Decode_Response
        (Buffer          : Octet_Array;
         Result          : out Query_Result;
         Consumed        : out Byte_Count;
         Expect_Describe : Boolean             := True;
         Overflow_Policy : Row_Overflow_Policy := Reject_Overflow)
        with Post =>
          (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
          and then Consumed <= Buffer'Length
          and then (if Result.Outcome = Outcome_Empty then
                      Result.Count = 0)
          and then (if Result.Outcome = Outcome_OK then
                      Result.Count >= 1);

   end Bounded_Query;

   generic
      type Row_Type is private;
      Default_Row : Row_Type;
      with procedure Map_Row
        (Row    : Row_View;
         Data   : Octet_Array;
         Item   : out Row_Type;
         Status : out Data_Status);
   package Single_Query is

      type Single_Result is record
         Outcome       : Operation_Outcome  := Outcome_Protocol_Error;
         Status        : Data_Status        := Data_Incomplete_Response;
         Has_Ready     : Boolean            := False;
         Tx_Status     : Transaction_Status := Tx_Idle;
         Item          : Row_Type           := Default_Row;
         Backend_Error : Backend_Error_Info :=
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

      type Runner is record
         Exchange     : Query_Exchange;
         Finished     : Boolean           := False;
         Row_Count    : Natural           := 0;
         Item         : Row_Type          := Default_Row;
         Failed       : Boolean           := False;
         Fail_Outcome : Operation_Outcome := Outcome_OK;
         Fail_Status  : Data_Status       := Data_OK;
      end record;

      function Runner_Valid (R : Runner) return Boolean is
        (Exchange_Invariant (R.Exchange)
         and then R.Finished = not Is_Exchange_Active (R.Exchange)
         and then (if not R.Finished then not R.Exchange.Has_Ready)
         and then
           (R.Failed = False
            or else R.Fail_Outcome in
              Outcome_Too_Many_Rows | Outcome_Buffer_Overflow
              | Outcome_Decode_Error));

      procedure Start
        (R               : out Runner;
         Expect_Describe : Boolean := True)
        with Post => Runner_Valid (R)
                     and then not R.Finished
                     and then R.Row_Count = 0
                     and then not R.Failed;

      procedure Feed_Frame
        (R        : in out Runner;
         Data     : Octet_Array;
         Consumed : out Byte_Count;
         Status   : out Data_Status)
        with Pre  => Runner_Valid (R) and then not R.Finished,
             Post => Runner_Valid (R) and then Consumed <= Data'Length;

      procedure Extract_Result
        (R      : Runner;
         Result : out Single_Result)
        with Pre  => Runner_Valid (R) and then R.Finished,
             Post =>
               (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready;

      procedure Decode_Response
        (Buffer          : Octet_Array;
         Result          : out Single_Result;
         Consumed        : out Byte_Count;
         Expect_Describe : Boolean := True)
        with Post =>
          (Result.Outcome /= Outcome_Protocol_Error) = Result.Has_Ready
          and then Consumed <= Buffer'Length;

   end Single_Query;

end PG_Data.Query;
