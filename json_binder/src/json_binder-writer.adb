--  Implementation of JSON_Binder.Writer with atomic pre-checked writes,
--  RFC 8259 string escaping, and pure SPARK Gold float64 formatting.

with JSON_Parser.UTF8; use JSON_Parser.UTF8;

package body JSON_Binder.Writer
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Interfaces.IEEE_Float_64;

   Hex_Digits : constant array (Octet range 0 .. 15) of Octet :=
     [Character'Pos ('0'), Character'Pos ('1'), Character'Pos ('2'),
      Character'Pos ('3'), Character'Pos ('4'), Character'Pos ('5'),
      Character'Pos ('6'), Character'Pos ('7'), Character'Pos ('8'),
      Character'Pos ('9'), Character'Pos ('a'), Character'Pos ('b'),
      Character'Pos ('c'), Character'Pos ('d'), Character'Pos ('e'),
      Character'Pos ('f')];

   subtype Num_Buf_Index is Positive range 1 .. 32;
   subtype Num_Buf_Len is Natural range 0 .. 32;
   subtype Num_Buffer is Octet_Array (Num_Buf_Index);

   --  Forward specs for body-local helpers (-gnatys).

   procedure Fail
     (State  : in out Writer_State;
      Err    : Bind_Status;
      Status : out Bind_Status)
     with Pre  => not Is_OK (Err),
          Post => State.Phase = Writer_Failed
                  and then State.Depth = State'Old.Depth
                  and then State.Max_Depth = State'Old.Max_Depth
                  and then State.Stack = State'Old.Stack
                  and then State.Last_Error = Err
                  and then Status = Err
                  and then not Is_OK (Status)
                  and then State.Written = State'Old.Written
                  and then State.Dry_Run = State'Old.Dry_Run;

   function Available_Space
     (State  : Writer_State;
      Output : Octet_Array) return Byte_Count
     with Pre => Writer_Valid (State, Output);

   function Needs_Comma (Phase : Writer_Phase) return Boolean;

   function Can_Write_Value (Phase : Writer_Phase) return Boolean;

   function Next_Phase_After_Value (Phase : Writer_Phase) return Writer_Phase
     with Pre => Can_Write_Value (Phase);

   subtype Esc_Step_Len is Positive range 1 .. 6;

   type Esc_Info is record
      Valid   : Boolean      := False;
      Seq_Len : UTF8_Byte_Len := 1;
      Add_Len : Esc_Step_Len := 1;
   end record;

   function Is_Cont_Byte (B : Octet) return Boolean is
     (B in 16#80# .. 16#BF#);

   function Decode_Esc_Step
     (Data : Octet_Array;
      Pos  : Byte_Index) return Esc_Info
     with Pre  => Pos in Data'Range,
          Post => (if Decode_Esc_Step'Result.Valid then
                     Decode_Esc_Step'Result.Seq_Len - 1 <= Data'Last - Pos
                     and then Decode_Esc_Step'Result.Add_Len >=
                              Decode_Esc_Step'Result.Seq_Len
                     and then
                       (if Decode_Esc_Step'Result.Seq_Len = 1
                          and then
                            (Data (Pos) = 16#22#
                             or else Data (Pos) = 16#5C#
                             or else Data (Pos) = 16#08#
                             or else Data (Pos) = 16#0C#
                             or else Data (Pos) = 16#0A#
                             or else Data (Pos) = 16#0D#
                             or else Data (Pos) = 16#09#)
                        then
                          Decode_Esc_Step'Result.Add_Len = 2
                        elsif Decode_Esc_Step'Result.Seq_Len = 1
                          and then Data (Pos) < 16#20#
                        then
                          Decode_Esc_Step'Result.Add_Len = 6
                        else
                          Decode_Esc_Step'Result.Add_Len =
                            Decode_Esc_Step'Result.Seq_Len));

   function Prefix_Escaped_OK
     (Data   : Octet_Array;
      Pos    : Byte_Index;
      Stop   : Byte_Index;
      Budget : Byte_Count) return Boolean
   is (Decode_Esc_Step (Data, Pos).Valid
       and then Decode_Esc_Step (Data, Pos).Add_Len <= Budget
       and then Decode_Esc_Step (Data, Pos).Seq_Len - 1 <= Stop - Pos
       and then
         (if Decode_Esc_Step (Data, Pos).Seq_Len - 1 = Stop - Pos then
            Decode_Esc_Step (Data, Pos).Add_Len = Budget
          else
            Prefix_Escaped_OK
              (Data,
               Pos + Decode_Esc_Step (Data, Pos).Seq_Len,
               Stop,
               Budget - Decode_Esc_Step (Data, Pos).Add_Len)))
     with Ghost,
          Pre => Pos in Data'Range
                 and then Stop in Data'Range
                 and then Pos <= Stop,
          Subprogram_Variant => (Decreases => Stop - Pos);

   procedure Lemma_Extend_Prefix
     (Data       : Octet_Array;
      P          : Byte_Index;
      Old_Stop   : Byte_Index;
      New_Stop   : Byte_Index;
      Old_Budget : Byte_Count;
      Add_Len    : Esc_Step_Len)
     with Ghost,
          Pre  => P in Data'Range
                  and then Old_Stop in Data'Range
                  and then New_Stop in Data'Range
                  and then P <= Old_Stop
                  and then Old_Stop < New_Stop
                  and then Old_Budget <= Max_Input_Length - Add_Len
                  and then Prefix_Escaped_OK (Data, P, Old_Stop, Old_Budget)
                  and then Decode_Esc_Step (Data, Old_Stop + 1).Valid
                  and then Decode_Esc_Step (Data, Old_Stop + 1).Seq_Len - 1 =
                           New_Stop - (Old_Stop + 1)
                  and then Decode_Esc_Step (Data, Old_Stop + 1).Add_Len =
                           Add_Len,
          Post => Prefix_Escaped_OK (Data, P, New_Stop, Old_Budget + Add_Len),
          Subprogram_Variant => (Decreases => Old_Stop - P);

   procedure Measure_Escaped_UTF8
     (Data    : Octet_Array;
      Esc_Len : out Byte_Count;
      Status  : out Bind_Status)
     with Post => (if Is_OK (Status) then
                     Esc_Len <= Max_Input_Length
                     and then Esc_Len >= Data'Length
                     and then (if Data'Length > 0 then
                                 Prefix_Escaped_OK
                                   (Data, Data'First, Data'Last, Esc_Len)
                               else
                                 Esc_Len = 0));

   procedure Emit_Raw
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Bytes  : Octet_Array)
     with Pre  => Writer_Valid (State, Output)
                  and then Bytes'Length <= Available_Space (State, Output),
          Post => Writer_Valid (State, Output)
                  and then State.Phase = State'Old.Phase
                  and then State.Depth = State'Old.Depth
                  and then State.Max_Depth = State'Old.Max_Depth
                  and then State.Stack = State'Old.Stack
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then State.Last_Error = State'Old.Last_Error
                  and then State.Written = State'Old.Written + Bytes'Length
                  and then
                    (if State.Dry_Run then
                       Output = Output'Old
                     else
                       Buffer_Preserved_Outside
                         (Output'Old, Output,
                          State'Old.Written, State.Written));

   procedure Emit_Byte
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      B      : Octet)
     with Pre  => Writer_Valid (State, Output)
                  and then Available_Space (State, Output) >= 1,
          Post => Writer_Valid (State, Output)
                  and then State.Phase = State'Old.Phase
                  and then State.Depth = State'Old.Depth
                  and then State.Max_Depth = State'Old.Max_Depth
                  and then State.Stack = State'Old.Stack
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then State.Last_Error = State'Old.Last_Error
                  and then State.Written = State'Old.Written + 1
                  and then
                    (if State.Dry_Run then
                       Output = Output'Old
                     else
                       Buffer_Preserved_Outside
                         (Output'Old, Output,
                          State'Old.Written, State.Written));

   procedure Emit_Escaped_String
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Data   : Octet_Array;
      Need   : Byte_Count)
     with Pre  => Writer_Valid (State, Output)
                  and then Need >= 2
                  and then Need <= Available_Space (State, Output)
                  and then (if Data'Length > 0 then
                              Prefix_Escaped_OK
                                (Data, Data'First, Data'Last, Need - 2)
                            else
                              Need = 2),
          Post => Writer_Valid (State, Output)
                  and then State.Phase = State'Old.Phase
                  and then State.Depth = State'Old.Depth
                  and then State.Max_Depth = State'Old.Max_Depth
                  and then State.Stack = State'Old.Stack
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then State.Last_Error = State'Old.Last_Error
                  and then State.Written = State'Old.Written + Need
                  and then
                    (if State.Dry_Run then
                       Output = Output'Old
                     else
                       Buffer_Preserved_Outside
                         (Output'Old, Output,
                          State'Old.Written, State.Written));

   procedure Format_UInt64
     (Value : Interfaces.Unsigned_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
     with Post => Len in 1 .. 20;

   procedure Format_Int64
     (Value : Interfaces.Integer_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
     with Post => Len in 1 .. 21;

   procedure Format_Float64
     (Value : Interfaces.IEEE_Float_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
     with Post => Len in 1 .. 32;

   procedure Emit_Value_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Bytes  : Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Bytes'Length <= Max_Input_Length - 1,
          Post => Writer_Valid (State, Output)
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then (if not Is_OK (Status) then
                              State.Phase = Writer_Failed
                              and then State.Written = State'Old.Written
                              and then Output = Output'Old
                            elsif State.Dry_Run then
                              Output = Output'Old
                              and then State.Written >= State'Old.Written
                            else
                              State.Written >= State'Old.Written
                              and then Buffer_Preserved_Outside
                                (Output'Old, Output,
                                 State'Old.Written, State.Written));

   procedure Emit_Field_Raw_Value
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : Octet_Array;
      Val    : Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Val'Length <= 64,
          Post => Writer_Valid (State, Output)
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then (if not Is_OK (Status) then
                              State.Phase = Writer_Failed
                              and then State.Written = State'Old.Written
                              and then Output = Output'Old
                            elsif State.Dry_Run then
                              Output = Output'Old
                              and then State.Written >= State'Old.Written
                            else
                              State.Written >= State'Old.Written
                              and then Buffer_Preserved_Outside
                                (Output'Old, Output,
                                 State'Old.Written, State.Written));

   --  Helper implementations.

   procedure Fail
     (State  : in out Writer_State;
      Err    : Bind_Status;
      Status : out Bind_Status)
   is
   begin
      State.Phase      := Writer_Failed;
      State.Last_Error := Err;
      Status           := Err;
   end Fail;

   function Available_Space
     (State  : Writer_State;
      Output : Octet_Array) return Byte_Count
   is (if State.Dry_Run then Max_Input_Length - State.Written
       else Output'Length - State.Written);

   function Needs_Comma (Phase : Writer_Phase) return Boolean is
     (Phase in Writer_Array_Next | Writer_Object_Next);

   function Can_Write_Value (Phase : Writer_Phase) return Boolean is
     (Phase in Writer_Root_Value
             | Writer_Array_First
             | Writer_Array_Next
             | Writer_Object_Value);

   function Next_Phase_After_Value (Phase : Writer_Phase) return Writer_Phase
   is (case Phase is
         when Writer_Root_Value                     => Writer_Document_End,
         when Writer_Array_First | Writer_Array_Next => Writer_Array_Next,
         when Writer_Object_Value                   => Writer_Object_Next,
         when others                                => Writer_Failed);

   function Decode_Esc_Step
     (Data : Octet_Array;
      Pos  : Byte_Index) return Esc_Info
   is
      B0        : constant Octet := Data (Pos);
      Rem_After : constant Natural := Data'Last - Pos;
      B1, B2, B3 : Octet;
   begin
      if B0 <= 16#7F# then
         if B0 = 16#22# or else B0 = 16#5C#
           or else B0 = 16#08# or else B0 = 16#0C#
           or else B0 = 16#0A# or else B0 = 16#0D#
           or else B0 = 16#09#
         then
            return (Valid => True, Seq_Len => 1, Add_Len => 2);
         elsif B0 < 16#20# then
            return (Valid => True, Seq_Len => 1, Add_Len => 6);
         else
            return (Valid => True, Seq_Len => 1, Add_Len => 1);
         end if;
      elsif B0 in 16#C2# .. 16#DF# then
         if Rem_After >= 1 and then Is_Cont_Byte (Data (Pos + 1)) then
            return (Valid => True, Seq_Len => 2, Add_Len => 2);
         end if;
      elsif B0 in 16#E0# .. 16#EF# then
         if Rem_After >= 2 then
            B1 := Data (Pos + 1);
            B2 := Data (Pos + 2);
            if Is_Cont_Byte (B1) and then Is_Cont_Byte (B2)
              and then not (B0 = 16#E0# and then B1 < 16#A0#)
              and then not (B0 = 16#ED# and then B1 >= 16#A0#)
            then
               return (Valid => True, Seq_Len => 3, Add_Len => 3);
            end if;
         end if;
      elsif B0 in 16#F0# .. 16#F4# then
         if Rem_After >= 3 then
            B1 := Data (Pos + 1);
            B2 := Data (Pos + 2);
            B3 := Data (Pos + 3);
            if Is_Cont_Byte (B1) and then Is_Cont_Byte (B2)
              and then Is_Cont_Byte (B3)
              and then not (B0 = 16#F0# and then B1 < 16#90#)
              and then not (B0 = 16#F4# and then B1 >= 16#90#)
            then
               return (Valid => True, Seq_Len => 4, Add_Len => 4);
            end if;
         end if;
      end if;

      return (Valid => False, Seq_Len => 1, Add_Len => 1);
   end Decode_Esc_Step;

   procedure Lemma_Extend_Prefix
     (Data       : Octet_Array;
      P          : Byte_Index;
      Old_Stop   : Byte_Index;
      New_Stop   : Byte_Index;
      Old_Budget : Byte_Count;
      Add_Len    : Esc_Step_Len)
   is
      Step : constant Esc_Info := Decode_Esc_Step (Data, P);
   begin
      if Step.Seq_Len - 1 = Old_Stop - P then
         null;
      else
         Lemma_Extend_Prefix
           (Data, P + Step.Seq_Len, Old_Stop, New_Stop,
            Old_Budget - Step.Add_Len, Add_Len);
      end if;
   end Lemma_Extend_Prefix;

   procedure Measure_Escaped_UTF8
     (Data    : Octet_Array;
      Esc_Len : out Byte_Count;
      Status  : out Bind_Status)
   is
      Pos      : Byte_Index;
      Step     : Esc_Info;
      New_Stop : Byte_Index;
      Total    : Byte_Count := 0;
   begin
      Esc_Len := 0;

      if Data'Length = 0 then
         Status := Status_OK;
         return;
      end if;

      Pos := Data'First;
      loop
         pragma Loop_Invariant (Pos in Data'Range);
         pragma Loop_Invariant (Total >= Pos - Data'First);
         pragma Loop_Invariant (Total <= Max_Input_Length);
         pragma Loop_Invariant
           (if Pos > Data'First then
              Prefix_Escaped_OK (Data, Data'First, Pos - 1, Total)
            else
              Total = 0);
         pragma Loop_Variant (Increases => Pos);

         Step := Decode_Esc_Step (Data, Pos);
         if not Step.Valid then
            Status :=
              Make_Error (Error_Invalid_UTF8, Offset => Pos - Data'First);
            return;
         end if;

         if Step.Add_Len > Max_Input_Length - Total then
            Status :=
              Make_Error
                (Error_Buffer_Exhausted, Offset => Pos - Data'First);
            return;
         end if;

         New_Stop := Pos + (Step.Seq_Len - 1);
         if Pos > Data'First then
            Lemma_Extend_Prefix
              (Data, Data'First, Pos - 1, New_Stop, Total, Step.Add_Len);
         end if;

         Total := Total + Step.Add_Len;
         pragma Assert (Total >= (Pos - Data'First) + Step.Seq_Len);
         pragma Assert
           (Prefix_Escaped_OK (Data, Data'First, New_Stop, Total));
         exit when Step.Seq_Len - 1 = Data'Last - Pos;
         Pos := Pos + Step.Seq_Len;
      end loop;

      Esc_Len := Total;
      Status  := Status_OK;
   end Measure_Escaped_UTF8;

   procedure Emit_Raw
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Bytes  : Octet_Array)
   is
      Old_W : constant Byte_Count := State.Written;
   begin
      if not State.Dry_Run and then Bytes'Length > 0 then
         for I in 0 .. Bytes'Length - 1 loop
            pragma Loop_Invariant (State.Written = Old_W);
            pragma Loop_Invariant
              (Buffer_Preserved_Outside
                 (Output'Loop_Entry, Output, Old_W, Old_W + I));
            Output (Output'First + Old_W + I) := Bytes (Bytes'First + I);
         end loop;
      end if;
      State.Written := Old_W + Bytes'Length;
   end Emit_Raw;

   procedure Emit_Byte
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      B      : Octet)
   is
      Old_W : constant Byte_Count := State.Written;
   begin
      if not State.Dry_Run then
         Output (Output'First + Old_W) := B;
      end if;
      State.Written := Old_W + 1;
   end Emit_Byte;

   procedure Emit_Escaped_String
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Data   : Octet_Array;
      Need   : Byte_Count)
   is
      Old_W    : constant Byte_Count := State.Written;
      Orig_Out : constant Octet_Array := Output with Ghost;
      Left     : Byte_Count := Need;
      Pos      : Byte_Index;
      Step     : Esc_Info;
      B        : Octet;
   begin
      if State.Dry_Run then
         State.Written := Old_W + Need;
         return;
      end if;

      Emit_Byte (State, Output, 16#22#);
      Left := Left - 1;

      if Data'Length > 0 then
         Pos := Data'First;
         loop
            pragma Loop_Invariant (Pos in Data'Range);
            pragma Loop_Invariant (Writer_Valid (State, Output));
            pragma Loop_Invariant (State.Phase = State'Loop_Entry.Phase);
            pragma Loop_Invariant (State.Depth = State'Loop_Entry.Depth);
            pragma Loop_Invariant
              (State.Max_Depth = State'Loop_Entry.Max_Depth);
            pragma Loop_Invariant (State.Stack = State'Loop_Entry.Stack);
            pragma Loop_Invariant (not State.Dry_Run);
            pragma Loop_Invariant
              (State.Last_Error = State'Loop_Entry.Last_Error);
            pragma Loop_Invariant (State.Written >= Old_W);
            pragma Loop_Invariant (State.Written <= Old_W + Need);
            pragma Loop_Invariant (Left >= 1);
            pragma Loop_Invariant (Left = (Old_W + Need) - State.Written);
            pragma Loop_Invariant
              (Prefix_Escaped_OK (Data, Pos, Data'Last, Left - 1));
            pragma Loop_Invariant
              (Buffer_Preserved_Outside
                 (Orig_Out, Output, Old_W, State.Written));
            pragma Loop_Variant (Increases => Pos);

            Step := Decode_Esc_Step (Data, Pos);
            B    := Data (Pos);

            if Step.Seq_Len = 1
              and then (B = 16#22# or else B = 16#5C#
                        or else B = 16#08# or else B = 16#0C#
                        or else B = 16#0A# or else B = 16#0D#
                        or else B = 16#09#)
            then
               Emit_Byte (State, Output, 16#5C#);
               case B is
                  when 16#22# => Emit_Byte (State, Output, 16#22#);
                  when 16#5C# => Emit_Byte (State, Output, 16#5C#);
                  when 16#08# => Emit_Byte (State, Output, 16#62#);
                  when 16#0C# => Emit_Byte (State, Output, 16#66#);
                  when 16#0A# => Emit_Byte (State, Output, 16#6E#);
                  when 16#0D# => Emit_Byte (State, Output, 16#72#);
                  when others => Emit_Byte (State, Output, 16#74#);
               end case;
            elsif Step.Seq_Len = 1 and then B < 16#20# then
               Emit_Byte (State, Output, 16#5C#);
               Emit_Byte (State, Output, 16#75#);
               Emit_Byte (State, Output, 16#30#);
               Emit_Byte (State, Output, 16#30#);
               Emit_Byte (State, Output, Hex_Digits (B / 16));
               Emit_Byte (State, Output, Hex_Digits (B mod 16));
            else
               Emit_Raw
                 (State, Output, Data (Pos .. Pos + (Step.Seq_Len - 1)));
            end if;

            Left := Left - Step.Add_Len;
            exit when Step.Seq_Len - 1 = Data'Last - Pos;
            Pos := Pos + Step.Seq_Len;
         end loop;
      end if;

      pragma Assert (Left = 1);
      Emit_Byte (State, Output, 16#22#);
   end Emit_Escaped_String;

   procedure Format_UInt64
     (Value : Interfaces.Unsigned_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
   is
      Tmp : Num_Buffer := [others => 0];
      V   : Interfaces.Unsigned_64 := Value;
      Cnt : Natural range 0 .. 20 := 0;
   begin
      Buf := [others => 0];
      if V = 0 then
         Buf (1) := Character'Pos ('0');
         Len     := 1;
         return;
      end if;

      for Step in 1 .. 20 loop
         pragma Loop_Invariant (Cnt = Step - 1);
         pragma Loop_Invariant (if Step = 1 then V > 0 else Cnt >= 1);
         exit when V = 0;
         Cnt := Cnt + 1;
         Tmp (Cnt) := Character'Pos ('0') + Octet (V mod 10);
         V := V / 10;
      end loop;

      pragma Assert (Cnt >= 1);

      for I in 1 .. Cnt loop
         pragma Loop_Invariant (Cnt in 1 .. 20);
         Buf (I) := Tmp (Cnt - I + 1);
      end loop;
      Len := Cnt;
   end Format_UInt64;

   procedure Format_Int64
     (Value : Interfaces.Integer_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
   is
      Mag     : Interfaces.Unsigned_64;
      Dig_Buf : Num_Buffer;
      Dig_Len : Num_Buf_Len;
   begin
      Buf := [others => 0];
      if Value < 0 then
         if Value = Interfaces.Integer_64'First then
            Mag := 2**63;
         else
            Mag := Interfaces.Unsigned_64 (-Value);
         end if;
         Format_UInt64 (Mag, Dig_Buf, Dig_Len);
         Buf (1) := Character'Pos ('-');
         for I in 1 .. Dig_Len loop
            Buf (1 + I) := Dig_Buf (I);
         end loop;
         Len := Dig_Len + 1;
      else
         Format_UInt64 (Interfaces.Unsigned_64 (Value), Buf, Len);
      end if;
   end Format_Int64;

   subtype Exp_Range is Integer range -600 .. 600;

   procedure Scale_Down_Step
     (Mag       : in out Interfaces.IEEE_Float_64;
      Exp10     : in out Exp_Range;
      Threshold : Interfaces.IEEE_Float_64;
      Step_Exp  : Positive)
     with Pre  => Mag >= 0.0
                  and then Threshold >= 1.0
                  and then Exp10 in 0 .. 512 - Step_Exp,
          Post => Mag >= 0.0 and then Exp10 in 0 .. Exp10'Old + Step_Exp;

   procedure Scale_Down_Step
     (Mag       : in out Interfaces.IEEE_Float_64;
      Exp10     : in out Exp_Range;
      Threshold : Interfaces.IEEE_Float_64;
      Step_Exp  : Positive)
   is
   begin
      if Mag >= Threshold then
         Mag   := Mag / Threshold;
         Exp10 := Exp10 + Step_Exp;
      end if;
   end Scale_Down_Step;

   procedure Scale_Up_Step
     (Mag       : in out Interfaces.IEEE_Float_64;
      Exp10     : in out Exp_Range;
      Threshold : Interfaces.IEEE_Float_64;
      Factor    : Interfaces.IEEE_Float_64;
      Step_Exp  : Positive)
     with Pre  => Mag >= 0.0
                  and then Threshold in 0.0 .. 1.0
                  and then Factor in 1.0 .. 1.0E256
                  and then Exp10 >= Exp_Range'First + Step_Exp,
          Post => Mag >= 0.0
                  and then Exp10 >= Exp10'Old - Step_Exp
                  and then Exp10 <= Exp10'Old;

   procedure Scale_Up_Step
     (Mag       : in out Interfaces.IEEE_Float_64;
      Exp10     : in out Exp_Range;
      Threshold : Interfaces.IEEE_Float_64;
      Factor    : Interfaces.IEEE_Float_64;
      Step_Exp  : Positive)
   is
   begin
      if Mag < Threshold then
         pragma Assert (Mag <= 1.0);
         Mag   := Mag * Factor;
         Exp10 := Exp10 - Step_Exp;
      end if;
   end Scale_Up_Step;

   procedure Normalize_Float64
     (Input : Interfaces.IEEE_Float_64;
      Mag   : out Interfaces.IEEE_Float_64;
      Exp10 : out Exp_Range)
     with Post => Mag >= 1.0 and then Mag < 10.0;

   procedure Normalize_Float64
     (Input : Interfaces.IEEE_Float_64;
      Mag   : out Interfaces.IEEE_Float_64;
      Exp10 : out Exp_Range)
   is
   begin
      Mag   := abs Input;
      Exp10 := 0;

      if Mag = 0.0 then
         Mag := 1.0;
         return;
      end if;

      Scale_Down_Step (Mag, Exp10, 1.0E256, 256);
      Scale_Down_Step (Mag, Exp10, 1.0E128, 128);
      Scale_Down_Step (Mag, Exp10, 1.0E64,  64);
      Scale_Down_Step (Mag, Exp10, 1.0E32,  32);
      Scale_Down_Step (Mag, Exp10, 1.0E16,  16);
      Scale_Down_Step (Mag, Exp10, 1.0E8,   8);
      Scale_Down_Step (Mag, Exp10, 1.0E4,   4);
      Scale_Down_Step (Mag, Exp10, 1.0E2,   2);
      Scale_Down_Step (Mag, Exp10, 1.0E1,   1);

      Scale_Up_Step (Mag, Exp10, 1.0E-256, 1.0E256, 256);
      Scale_Up_Step (Mag, Exp10, 1.0E-128, 1.0E128, 128);
      Scale_Up_Step (Mag, Exp10, 1.0E-64,  1.0E64,  64);
      Scale_Up_Step (Mag, Exp10, 1.0E-32,  1.0E32,  32);
      Scale_Up_Step (Mag, Exp10, 1.0E-16,  1.0E16,  16);
      Scale_Up_Step (Mag, Exp10, 1.0E-8,   1.0E8,   8);
      Scale_Up_Step (Mag, Exp10, 1.0E-4,   1.0E4,   4);
      Scale_Up_Step (Mag, Exp10, 1.0E-2,   1.0E2,   2);
      Scale_Up_Step (Mag, Exp10, 1.0E-1,   1.0E1,   1);
      Scale_Up_Step (Mag, Exp10, 1.0,      10.0,    1);

      if Mag < 1.0 then
         Mag := 1.0;
      elsif Mag >= 10.0 then
         Mag := Mag / 10.0;
         if Exp10 < 308 then
            Exp10 := Exp10 + 1;
         end if;
      end if;
      if Mag < 1.0 then
         Mag := 1.0;
      elsif Mag >= 10.0 then
         Mag := 9.999999999999999;
      end if;
   end Normalize_Float64;

   procedure Format_Float64
     (Value : Interfaces.IEEE_Float_64;
      Buf   : out Num_Buffer;
      Len   : out Num_Buf_Len)
   is
      subtype Sig_Len is Positive range 1 .. 17;

      Mag      : Interfaces.IEEE_Float_64;
      Scaled   : Interfaces.IEEE_Float_64;
      Mant     : Interfaces.Unsigned_64;
      Exp10    : Exp_Range;
      Is_Neg   : constant Boolean := Value < 0.0;
      Digs     : array (Sig_Len) of Octet := [others => Character'Pos ('0')];
      Last_Sig : Sig_Len := 17;
      Pos      : Num_Buf_Len := 0;
   begin
      Buf := [others => 0];

      if Value = 0.0 then
         Buf (1) := Character'Pos ('0');
         Buf (2) := Character'Pos ('.');
         Buf (3) := Character'Pos ('0');
         Len     := 3;
         return;
      end if;

      Normalize_Float64 (Value, Mag, Exp10);

      Scaled := Mag * 1.0E16;
      if Scaled >= 1.0E17 then
         Mant := 99_999_999_999_999_999;
      elsif Scaled < 0.0 then
         Mant := 0;
      else
         Mant := Interfaces.Unsigned_64 (Scaled);
      end if;

      if Mant >= 100_000_000_000_000_000 then
         Mant := 99_999_999_999_999_999;
      end if;

      if Exp10 = 308 and then Mant > 17_976_931_348_623_150 then
         Mant := 17_976_931_348_623_150;
      end if;

      --  Extract 17 decimal digits from Mant.
      declare
         W : Interfaces.Unsigned_64 := Mant;
      begin
         for I in reverse Sig_Len loop
            Digs (I) := Character'Pos ('0') + Octet (W mod 10);
            W := W / 10;
         end loop;
      end;

      while Last_Sig > 1 and then Digs (Last_Sig) = Character'Pos ('0') loop
         pragma Loop_Variant (Decreases => Last_Sig);
         Last_Sig := Last_Sig - 1;
      end loop;

      if Is_Neg then
         Pos := 1;
         Buf (Pos) := Character'Pos ('-');
      end if;

      if Exp10 in -4 .. 15 then
         if Exp10 >= 0 then
            declare
               Int_Len : constant Positive := Exp10 + 1;
            begin
               for I in 1 .. Int_Len loop
                  pragma Loop_Invariant (Pos = (if Is_Neg then 1 else 0)
                                               + (I - 1));
                  Pos := Pos + 1;
                  if I <= Last_Sig then
                     Buf (Pos) := Digs (I);
                  else
                     Buf (Pos) := Character'Pos ('0');
                  end if;
               end loop;

               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('.');

               if Int_Len < Last_Sig then
                  declare
                     Frac_Count : constant Natural := Last_Sig - Int_Len;
                  begin
                     for I in 1 .. Frac_Count loop
                        pragma Loop_Invariant
                          (Pos <= 2 + Int_Len + (I - 1)
                           and then Int_Len + Frac_Count = Last_Sig);
                        Pos := Pos + 1;
                        Buf (Pos) := Digs (Int_Len + I);
                     end loop;
                  end;
               else
                  Pos := Pos + 1;
                  Buf (Pos) := Character'Pos ('0');
               end if;
            end;
         else
            --  Exp10 in -4 .. -1: emit "0.000...<digits>"
            declare
               Lead_Zeros : constant Natural := (-Exp10) - 1;
            begin
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('0');
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('.');

               for I in 1 .. Lead_Zeros loop
                  pragma Loop_Invariant (Pos = (if Is_Neg then 3 else 2)
                                               + (I - 1));
                  Pos := Pos + 1;
                  Buf (Pos) := Character'Pos ('0');
               end loop;

               for I in 1 .. Last_Sig loop
                  pragma Loop_Invariant (Pos <= 6 + (I - 1));
                  Pos := Pos + 1;
                  Buf (Pos) := Digs (I);
               end loop;
            end;
         end if;
      else
         --  Scientific notation: d[.dddd]e(+|-)XX (max 1+1+1+16+1+1+3 = 24)
         Pos := Pos + 1;
         Buf (Pos) := Digs (1);
         if Last_Sig > 1 then
            Pos := Pos + 1;
            Buf (Pos) := Character'Pos ('.');
            for I in 2 .. Last_Sig loop
               pragma Loop_Invariant (Pos <= 3 + (I - 2));
               Pos := Pos + 1;
               Buf (Pos) := Digs (I);
            end loop;
         end if;

         Pos := Pos + 1;
         Buf (Pos) := Character'Pos ('e');
         declare
            Abs_Exp : Natural;
         begin
            if Exp10 < 0 then
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('-');
               Abs_Exp := -Exp10;
            else
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('+');
               Abs_Exp := Exp10;
            end if;

            if Abs_Exp >= 100 then
               Pos := Pos + 1;
               Buf (Pos) :=
                 Character'Pos ('0') + Octet ((Abs_Exp / 100) mod 10);
               Pos := Pos + 1;
               Buf (Pos) :=
                 Character'Pos ('0') + Octet ((Abs_Exp / 10) mod 10);
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('0') + Octet (Abs_Exp mod 10);
            elsif Abs_Exp >= 10 then
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('0') + Octet (Abs_Exp / 10);
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('0') + Octet (Abs_Exp mod 10);
            else
               Pos := Pos + 1;
               Buf (Pos) := Character'Pos ('0') + Octet (Abs_Exp);
            end if;
         end;
      end if;

      Len := Pos;
   end Format_Float64;

   procedure Emit_Value_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Bytes  : Octet_Array;
      Status : out Bind_Status)
   is
      Comma : Byte_Count;
      Need  : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if not Can_Write_Value (State.Phase) then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      Comma := (if Needs_Comma (State.Phase) then 1 else 0);
      Need  := Comma + Bytes'Length;

      if Need > Available_Space (State, Output) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Raw (State, Output, Bytes);
      State.Phase := Next_Phase_After_Value (State.Phase);
      Status      := Status_OK;
   end Emit_Value_Bytes;

   procedure Emit_Field_Raw_Value
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : Octet_Array;
      Val    : Octet_Array;
      Status : out Bind_Status)
   is
      Comma    : Byte_Count;
      Key_Esc  : Byte_Count;
      Key_Need : Byte_Count;
      Need     : Byte_Count;
      Avail    : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase not in Writer_Object_First | Writer_Object_Next then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      Measure_Escaped_UTF8 (Key, Key_Esc, Status);
      if not Is_OK (Status) then
         declare
            Err_Copy : constant Bind_Status := Status;
         begin
            Fail (State, Err_Copy, Status);
         end;
         return;
      end if;

      Comma := (if State.Phase = Writer_Object_Next then 1 else 0);
      Avail := Available_Space (State, Output);

      if Key_Esc > Max_Input_Length - (Comma + 3 + Val'Length) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Key_Need := Key_Esc + 2;
      Need     := Comma + Key_Need + 1 + Val'Length;
      if Need > Avail then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Escaped_String (State, Output, Key, Key_Need);
      Emit_Byte (State, Output, 16#3A#);
      Emit_Raw (State, Output, Val);
      State.Phase := Writer_Object_Next;
      Status      := Status_OK;
   end Emit_Field_Raw_Value;

   --  Public subprograms.

   procedure Initialize
     (State     : out Writer_State;
      Output    : Octet_Array;
      Max_Depth : Depth_Limit := 32)
   is
   begin
      State :=
        (Phase      => Writer_Root_Value,
         Depth      => 0,
         Max_Depth  => Max_Depth,
         Stack      => [others => Container_Array],
         Written    => 0,
         Dry_Run    => False,
         Last_Error => Status_OK);
   end Initialize;

   procedure Initialize_Dry_Run
     (State     : out Writer_State;
      Max_Depth : Depth_Limit := 32)
   is
   begin
      State :=
        (Phase      => Writer_Root_Value,
         Depth      => 0,
         Max_Depth  => Max_Depth,
         Stack      => [others => Container_Array],
         Written    => 0,
         Dry_Run    => True,
         Last_Error => Status_OK);
   end Initialize_Dry_Run;

   procedure Finalize
     (State  : in out Writer_State;
      Output : Octet_Array;
      Length : out Byte_Count;
      Status : out Bind_Status)
   is
   begin
      Length := 0;
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase /= Writer_Document_End or else State.Depth /= 0 then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      State.Phase := Writer_Finished;
      Length      := State.Written;
      Status      := Status_OK;
   end Finalize;

   procedure Begin_Object
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
   is
      Comma : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if not Can_Write_Value (State.Phase) then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      if State.Depth >= State.Max_Depth then
         Fail
           (State,
            Make_Error
              (Error_Max_Depth_Exceeded,
               Offset => State.Written,
               Depth  => State.Depth),
            Status);
         return;
      end if;

      Comma := (if Needs_Comma (State.Phase) then 1 else 0);
      if Comma + 1 > Available_Space (State, Output) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Byte (State, Output, 16#7B#);
      State.Depth := State.Depth + 1;
      State.Stack (State.Depth) := Container_Object;
      State.Phase := Writer_Object_First;
      Status      := Status_OK;
   end Begin_Object;

   procedure End_Object
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
   is
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase not in Writer_Object_First | Writer_Object_Next then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      if Available_Space (State, Output) < 1 then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Emit_Byte (State, Output, 16#7D#);
      State.Depth := State.Depth - 1;
      if State.Depth = 0 then
         State.Phase := Writer_Document_End;
      elsif State.Stack (State.Depth) = Container_Object then
         State.Phase := Writer_Object_Next;
      else
         State.Phase := Writer_Array_Next;
      end if;
      Status := Status_OK;
   end End_Object;

   procedure Begin_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
   is
      Comma : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if not Can_Write_Value (State.Phase) then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      if State.Depth >= State.Max_Depth then
         Fail
           (State,
            Make_Error
              (Error_Max_Depth_Exceeded,
               Offset => State.Written,
               Depth  => State.Depth),
            Status);
         return;
      end if;

      Comma := (if Needs_Comma (State.Phase) then 1 else 0);
      if Comma + 1 > Available_Space (State, Output) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Byte (State, Output, 16#5B#);
      State.Depth := State.Depth + 1;
      State.Stack (State.Depth) := Container_Array;
      State.Phase := Writer_Array_First;
      Status      := Status_OK;
   end Begin_Array;

   procedure End_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
   is
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase not in Writer_Array_First | Writer_Array_Next then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      if Available_Space (State, Output) < 1 then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Emit_Byte (State, Output, 16#5D#);
      State.Depth := State.Depth - 1;
      if State.Depth = 0 then
         State.Phase := Writer_Document_End;
      elsif State.Stack (State.Depth) = Container_Object then
         State.Phase := Writer_Object_Next;
      else
         State.Phase := Writer_Array_Next;
      end if;
      Status := Status_OK;
   end End_Array;

   procedure Write_Key_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : Octet_Array;
      Status : out Bind_Status)
   is
      Comma    : Byte_Count;
      Esc_Len  : Byte_Count;
      Str_Need : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase not in Writer_Object_First | Writer_Object_Next then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      Measure_Escaped_UTF8 (Key, Esc_Len, Status);
      if not Is_OK (Status) then
         declare
            Err_Copy : constant Bind_Status := Status;
         begin
            Fail (State, Err_Copy, Status);
         end;
         return;
      end if;

      Comma := (if State.Phase = Writer_Object_Next then 1 else 0);
      if Esc_Len > Max_Input_Length - (Comma + 3) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Str_Need := Esc_Len + 2;
      if Comma + Str_Need + 1 > Available_Space (State, Output) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Escaped_String (State, Output, Key, Str_Need);
      Emit_Byte (State, Output, 16#3A#);
      State.Phase := Writer_Object_Value;
      Status      := Status_OK;
   end Write_Key_Bytes;

   procedure Write_Key
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Status : out Bind_Status)
   is
   begin
      Write_Key_Bytes (State, Output, From_String (Key), Status);
   end Write_Key;

   procedure Write_Null
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
   is
      Null_Bytes : constant Octet_Array (1 .. 4) :=
        [Character'Pos ('n'), Character'Pos ('u'),
         Character'Pos ('l'), Character'Pos ('l')];
   begin
      Emit_Value_Bytes (State, Output, Null_Bytes, Status);
   end Write_Null;

   procedure Write_Bool
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Boolean;
      Status : out Bind_Status)
   is
      True_Bytes : constant Octet_Array (1 .. 4) :=
        [Character'Pos ('t'), Character'Pos ('r'),
         Character'Pos ('u'), Character'Pos ('e')];
      False_Bytes : constant Octet_Array (1 .. 5) :=
        [Character'Pos ('f'), Character'Pos ('a'), Character'Pos ('l'),
         Character'Pos ('s'), Character'Pos ('e')];
   begin
      if Value then
         Emit_Value_Bytes (State, Output, True_Bytes, Status);
      else
         Emit_Value_Bytes (State, Output, False_Bytes, Status);
      end if;
   end Write_Bool;

   procedure Write_Int64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_Int64 (Value, Buf, Len);
      Emit_Value_Bytes (State, Output, Buf (1 .. Len), Status);
   end Write_Int64;

   procedure Write_UInt64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Unsigned_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_UInt64 (Value, Buf, Len);
      Emit_Value_Bytes (State, Output, Buf (1 .. Len), Status);
   end Write_UInt64;

   procedure Write_Float64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.IEEE_Float_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_Float64 (Value, Buf, Len);
      Emit_Value_Bytes (State, Output, Buf (1 .. Len), Status);
   end Write_Float64;

   procedure Write_String_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Octet_Array;
      Status : out Bind_Status)
   is
      Comma    : Byte_Count;
      Esc_Len  : Byte_Count;
      Str_Need : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if not Can_Write_Value (State.Phase) then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      Measure_Escaped_UTF8 (Value, Esc_Len, Status);
      if not Is_OK (Status) then
         declare
            Err_Copy : constant Bind_Status := Status;
         begin
            Fail (State, Err_Copy, Status);
         end;
         return;
      end if;

      Comma := (if Needs_Comma (State.Phase) then 1 else 0);
      if Esc_Len > Max_Input_Length - (Comma + 2) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Str_Need := Esc_Len + 2;
      if Comma + Str_Need > Available_Space (State, Output) then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Escaped_String (State, Output, Value, Str_Need);
      State.Phase := Next_Phase_After_Value (State.Phase);
      Status      := Status_OK;
   end Write_String_Bytes;

   procedure Write_String
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : String;
      Status : out Bind_Status)
   is
   begin
      Write_String_Bytes (State, Output, From_String (Value), Status);
   end Write_String;

   procedure Write_Optional_Bool
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Bool;
      Status : out Bind_Status)
   is
   begin
      if Value.Is_Present then
         Write_Bool (State, Output, Value.Value, Status);
      else
         Write_Null (State, Output, Status);
      end if;
   end Write_Optional_Bool;

   procedure Write_Optional_Int64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Int64;
      Status : out Bind_Status)
   is
   begin
      if Value.Is_Present then
         Write_Int64 (State, Output, Value.Value, Status);
      else
         Write_Null (State, Output, Status);
      end if;
   end Write_Optional_Int64;

   procedure Write_Optional_UInt64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_UInt64;
      Status : out Bind_Status)
   is
   begin
      if Value.Is_Present then
         Write_UInt64 (State, Output, Value.Value, Status);
      else
         Write_Null (State, Output, Status);
      end if;
   end Write_Optional_UInt64;

   procedure Write_Optional_Float64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Float64;
      Status : out Bind_Status)
   is
   begin
      if Value.Is_Present then
         Write_Float64 (State, Output, Value.Value, Status);
      else
         Write_Null (State, Output, Status);
      end if;
   end Write_Optional_Float64;

   procedure Write_Null_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Status : out Bind_Status)
   is
      Null_Bytes : constant Octet_Array (1 .. 4) :=
        [Character'Pos ('n'), Character'Pos ('u'),
         Character'Pos ('l'), Character'Pos ('l')];
   begin
      Emit_Field_Raw_Value
        (State, Output, From_String (Key), Null_Bytes, Status);
   end Write_Null_Field;

   procedure Write_Bool_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Boolean;
      Status : out Bind_Status)
   is
      True_Bytes : constant Octet_Array (1 .. 4) :=
        [Character'Pos ('t'), Character'Pos ('r'),
         Character'Pos ('u'), Character'Pos ('e')];
      False_Bytes : constant Octet_Array (1 .. 5) :=
        [Character'Pos ('f'), Character'Pos ('a'), Character'Pos ('l'),
         Character'Pos ('s'), Character'Pos ('e')];
   begin
      if Value then
         Emit_Field_Raw_Value
           (State, Output, From_String (Key), True_Bytes, Status);
      else
         Emit_Field_Raw_Value
           (State, Output, From_String (Key), False_Bytes, Status);
      end if;
   end Write_Bool_Field;

   procedure Write_Int64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_Int64 (Value, Buf, Len);
      Emit_Field_Raw_Value
        (State, Output, From_String (Key), Buf (1 .. Len), Status);
   end Write_Int64_Field;

   procedure Write_UInt64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.Unsigned_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_UInt64 (Value, Buf, Len);
      Emit_Field_Raw_Value
        (State, Output, From_String (Key), Buf (1 .. Len), Status);
   end Write_UInt64_Field;

   procedure Write_Float64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.IEEE_Float_64;
      Status : out Bind_Status)
   is
      Buf : Num_Buffer;
      Len : Num_Buf_Len;
   begin
      Format_Float64 (Value, Buf, Len);
      Emit_Field_Raw_Value
        (State, Output, From_String (Key), Buf (1 .. Len), Status);
   end Write_Float64_Field;

   procedure Write_String_Bytes_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Octet_Array;
      Status : out Bind_Status)
   is
      Key_Bytes : constant Octet_Array := From_String (Key);
      Comma     : Byte_Count;
      Key_Esc   : Byte_Count;
      Val_Esc   : Byte_Count;
      Key_Need  : Byte_Count;
      Val_Need  : Byte_Count;
      Avail     : Byte_Count;
   begin
      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      if State.Phase not in Writer_Object_First | Writer_Object_Next then
         Fail
           (State,
            Make_Error (Error_Invalid_State, Offset => State.Written),
            Status);
         return;
      end if;

      Measure_Escaped_UTF8 (Key_Bytes, Key_Esc, Status);
      if not Is_OK (Status) then
         declare
            Err_Copy : constant Bind_Status := Status;
         begin
            Fail (State, Err_Copy, Status);
         end;
         return;
      end if;

      Measure_Escaped_UTF8 (Value, Val_Esc, Status);
      if not Is_OK (Status) then
         declare
            Err_Copy : constant Bind_Status := Status;
         begin
            Fail (State, Err_Copy, Status);
         end;
         return;
      end if;

      Comma := (if State.Phase = Writer_Object_Next then 1 else 0);
      Avail := Available_Space (State, Output);

      if Key_Esc > Max_Input_Length - (Comma + 5)
        or else Val_Esc > Max_Input_Length - (Comma + Key_Esc + 5)
      then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      Key_Need := Key_Esc + 2;
      Val_Need := Val_Esc + 2;
      if Comma + Key_Need + 1 + Val_Need > Avail then
         Fail
           (State,
            Make_Error (Error_Buffer_Exhausted, Offset => State.Written),
            Status);
         return;
      end if;

      if Comma = 1 then
         Emit_Byte (State, Output, 16#2C#);
      end if;
      Emit_Escaped_String (State, Output, Key_Bytes, Key_Need);
      Emit_Byte (State, Output, 16#3A#);
      Emit_Escaped_String (State, Output, Value, Val_Need);
      State.Phase := Writer_Object_Next;
      Status      := Status_OK;
   end Write_String_Bytes_Field;

   procedure Write_String_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : String;
      Status : out Bind_Status)
   is
   begin
      Write_String_Bytes_Field
        (State, Output, Key, From_String (Value), Status);
   end Write_String_Field;

   procedure Encode_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Items  : Element_Array;
      Count  : Natural;
      Status : out Bind_Status)
   is
   begin
      Begin_Array (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Count > 0 then
         for I in 0 .. Count - 1 loop
            pragma Loop_Invariant (Writer_Valid (State, Output));
            Encode_Element (State, Output, Items (Items'First + I), Status);
            if not Is_OK (Status) then
               if State.Phase /= Writer_Failed then
                  declare
                     Err_Copy : constant Bind_Status := Status;
                  begin
                     Fail (State, Err_Copy, Status);
                  end;
               end if;
               return;
            end if;
         end loop;
      end if;

      End_Array (State, Output, Status);
   end Encode_Array;

end JSON_Binder.Writer;
