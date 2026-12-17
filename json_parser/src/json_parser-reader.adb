--  Implementation of RFC 8259 streaming pull parser and validator.

with Interfaces;
with JSON_Parser.Strings; use JSON_Parser.Strings;
with JSON_Parser.Numbers; use JSON_Parser.Numbers;

package body JSON_Parser.Reader
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   Empty_Event : constant Token_Event :=
     (Kind           => Event_None,
      Span           => (First => 1, Length => 0),
      Bool_Value     => False,
      Num_Flags      =>
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False),
      Has_Escapes    => False,
      Decoded_Length => 0);

   function Current_Offset
     (State : Reader_State;
      Input : Octet_Array) return Byte_Count
   is (if Input'Length = 0 then 0 else State.Pos - Input'First)
     with Pre => Reader_Valid (State, Input);

   procedure Fail
     (State  : in out Reader_State;
      Err    : Parse_Status;
      Status : out Parse_Status)
     with Pre  => not Is_OK (Err),
          Post => State.Phase = State_Failed
                  and then not Is_OK (State.Last_Error)
                  and then Status = Err
                  and then State.Depth = State'Old.Depth
                  and then State.Pos = State'Old.Pos
                  and then State.Options = State'Old.Options;

   procedure Fail
     (State  : in out Reader_State;
      Err    : Parse_Status;
      Status : out Parse_Status)
   is
   begin
      State.Phase      := State_Failed;
      State.Last_Error := Err;
      Status           := Err;
   end Fail;

   procedure Skip_Whitespace
     (Input : Octet_Array;
      Pos   : in out Cursor_Index)
     with Pre  => Input'Length > 0
                  and then Pos in Input'First .. Input'Last + 1,
          Post => Pos in Pos'Old .. Input'Last + 1
                  and then (if Pos <= Input'Last then
                              not Is_Whitespace (Input (Pos)));

   procedure Skip_Whitespace
     (Input : Octet_Array;
      Pos   : in out Cursor_Index)
   is
   begin
      while Pos <= Input'Last and then Is_Whitespace (Input (Pos)) loop
         pragma Loop_Invariant (Pos in Pos'Loop_Entry .. Input'Last);
         pragma Loop_Variant (Increases => Pos);
         Pos := Pos + 1;
      end loop;
   end Skip_Whitespace;

   procedure Set_After_Value_Phase (State : in out Reader_State)
     with Pre  => State.Depth <= State.Options.Max_Depth
                  and then
                    (if State.Depth >= 1 then
                       State.Stack (State.Depth) in
                         Container_Array | Container_Object),
          Post => State.Depth = State'Old.Depth
                  and then State.Pos = State'Old.Pos
                  and then State.Stack = State'Old.Stack
                  and then State.Options = State'Old.Options
                  and then
                    (case State.Depth is
                       when 0 => State.Phase = State_Document_End,
                       when others =>
                         (if State.Stack (State.Depth) = Container_Array then
                            State.Phase = State_Array_Next
                          else
                            State.Phase = State_Object_Next));

   procedure Set_After_Value_Phase (State : in out Reader_State) is
   begin
      if State.Depth = 0 then
         State.Phase := State_Document_End;
      elsif State.Stack (State.Depth) = Container_Array then
         State.Phase := State_Array_Next;
      else
         State.Phase := State_Object_Next;
      end if;
   end Set_After_Value_Phase;

   procedure Parse_Literal_True
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Pos in Input'Range
                  and then Input (State.Pos) = 16#74#,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       State.Phase in
                         State_Document_End
                         | State_Array_Next
                         | State_Object_Next
                       and then State.Depth = State'Old.Depth
                       and then State.Pos = State'Old.Pos + 4
                       and then State.Pos <= Input'Last + 1
                       and then Event.Kind = Event_Bool
                       and then Event.Bool_Value
                     else
                       State.Phase = State_Failed);

   procedure Parse_Literal_True
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
   is
      P         : constant Byte_Index := State.Pos;
      Rem_Bytes : constant Natural    := Input'Last - P;
   begin
      Event := Empty_Event;
      if Rem_Bytes < 1 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 1) /= 16#72# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 2 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 2) /= 16#75# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 3 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 3) /= 16#65# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      end if;

      State.Pos := P + 4;
      Set_After_Value_Phase (State);
      Event               := Empty_Event;
      Event.Kind          := Event_Bool;
      Event.Bool_Value    := True;
      Status              := Status_OK;
   end Parse_Literal_True;

   procedure Parse_Literal_False
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Pos in Input'Range
                  and then Input (State.Pos) = 16#66#,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       State.Phase in
                         State_Document_End
                         | State_Array_Next
                         | State_Object_Next
                       and then State.Depth = State'Old.Depth
                       and then State.Pos = State'Old.Pos + 5
                       and then State.Pos <= Input'Last + 1
                       and then Event.Kind = Event_Bool
                       and then not Event.Bool_Value
                     else
                       State.Phase = State_Failed);

   procedure Parse_Literal_False
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
   is
      P         : constant Byte_Index := State.Pos;
      Rem_Bytes : constant Natural    := Input'Last - P;
   begin
      Event := Empty_Event;
      if Rem_Bytes < 1 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 1) /= 16#61# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 2 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 2) /= 16#6C# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 3 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 3) /= 16#73# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 4 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 4) /= 16#65# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      end if;

      State.Pos := P + 5;
      Set_After_Value_Phase (State);
      Event            := Empty_Event;
      Event.Kind       := Event_Bool;
      Event.Bool_Value := False;
      Status           := Status_OK;
   end Parse_Literal_False;

   procedure Parse_Literal_Null
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Pos in Input'Range
                  and then Input (State.Pos) = 16#6E#,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       State.Phase in
                         State_Document_End
                         | State_Array_Next
                         | State_Object_Next
                       and then State.Depth = State'Old.Depth
                       and then State.Pos = State'Old.Pos + 4
                       and then State.Pos <= Input'Last + 1
                       and then Event.Kind = Event_Null
                     else
                       State.Phase = State_Failed);

   procedure Parse_Literal_Null
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
   is
      P         : constant Byte_Index := State.Pos;
      Rem_Bytes : constant Natural    := Input'Last - P;
   begin
      Event := Empty_Event;
      if Rem_Bytes < 1 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 1) /= 16#75# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 2 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 2) /= 16#6C# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      elsif Rem_Bytes < 3 then
         Fail (State, Make_Error (Error_Unexpected_EOF, Input'Length), Status);
         return;
      elsif Input (P + 3) /= 16#6C# then
         Fail (State, Make_Error (Error_Invalid_Literal, P - Input'First),
               Status);
         return;
      end if;

      State.Pos := P + 4;
      Set_After_Value_Phase (State);
      Event      := Empty_Event;
      Event.Kind := Event_Null;
      Status     := Status_OK;
   end Parse_Literal_Null;

   procedure Parse_Value_Token
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Pos in Input'Range
                  and then State.Phase not in State_Finished | State_Failed,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       State.Phase not in State_Finished | State_Failed
                       and then State.Pos > State'Old.Pos
                       and then State.Pos <= Input'Last + 1
                       and then
                         (if Event.Kind in
                            Event_Start_Object | Event_Start_Array
                          then
                            State.Depth = State'Old.Depth + 1
                            and then
                              (if Event.Kind = Event_Start_Object then
                                 State.Phase = State_Object_First
                               else
                                 State.Phase = State_Array_First)
                          else
                            State.Depth = State'Old.Depth
                            and then State.Phase in
                              State_Document_End
                              | State_Array_Next
                              | State_Object_Next)
                       and then
                         (if Event.Kind = Event_String then
                            Span_In_Bounds (Event.Span, Input)
                            and then Event.Decoded_Length <= Event.Span.Length
                          elsif Event.Kind = Event_Number then
                            Span_In_Bounds (Event.Span, Input)
                            and then Event.Span.Length >= 1)
                       and then Event.Kind not in
                         Event_None
                         | Event_Object_Key
                         | Event_End_Object
                         | Event_End_Array
                         | Event_End_Of_Document
                     else
                       State.Phase = State_Failed);

   procedure Parse_Value_Token
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
   is
      B        : constant Octet := Input (State.Pos);
      Str_Info : String_Token_Info;
      Num_Info : Number_Token_Info;
      Next_Pos : Cursor_Index;
      Sub_Stat : Parse_Status;
   begin
      Event := Empty_Event;

      if B = 16#7B# then
         if State.Depth >= State.Options.Max_Depth then
            Fail (State,
                  Make_Error (Error_Max_Depth_Exceeded,
                              State.Pos - Input'First),
                  Status);
            return;
         end if;
         State.Depth               := State.Depth + 1;
         State.Stack (State.Depth) := Container_Object;
         State.Phase               := State_Object_First;
         State.Pos                 := State.Pos + 1;
         Event.Kind                := Event_Start_Object;
         Status                    := Status_OK;
      elsif B = 16#5B# then
         if State.Depth >= State.Options.Max_Depth then
            Fail (State,
                  Make_Error (Error_Max_Depth_Exceeded,
                              State.Pos - Input'First),
                  Status);
            return;
         end if;
         State.Depth               := State.Depth + 1;
         State.Stack (State.Depth) := Container_Array;
         State.Phase               := State_Array_First;
         State.Pos                 := State.Pos + 1;
         Event.Kind                := Event_Start_Array;
         Status                    := Status_OK;
      elsif B = 16#22# then
         Scan_String (Input, State.Pos, Str_Info, Next_Pos, Sub_Stat);
         if not Is_OK (Sub_Stat) then
            Fail (State, Sub_Stat, Status);
            return;
         end if;
         State.Pos := Next_Pos;
         Set_After_Value_Phase (State);
         Event.Kind           := Event_String;
         Event.Span           := Str_Info.Inner_Span;
         Event.Has_Escapes    := Str_Info.Has_Escapes;
         Event.Decoded_Length := Str_Info.Decoded_Length;
         Status               := Status_OK;
      elsif B = 16#74# then
         Parse_Literal_True (Input, State, Event, Status);
      elsif B = 16#66# then
         Parse_Literal_False (Input, State, Event, Status);
      elsif B = 16#6E# then
         Parse_Literal_Null (Input, State, Event, Status);
      elsif B = 16#2D# or else (B in 16#30# .. 16#39#) then
         Scan_Number (Input, State.Pos, Num_Info, Next_Pos, Sub_Stat);
         if not Is_OK (Sub_Stat) then
            Fail (State, Sub_Stat, Status);
            return;
         end if;
         State.Pos       := Next_Pos;
         Set_After_Value_Phase (State);
         Event.Kind      := Event_Number;
         Event.Span      := Num_Info.Span;
         Event.Num_Flags := Num_Info.Flags;
         Status          := Status_OK;
      else
         Fail (State,
               Make_Error (Error_Unexpected_Token, State.Pos - Input'First),
               Status);
      end if;
   end Parse_Value_Token;

   procedure Initialize
     (State   : out Reader_State;
      Input   : Octet_Array;
      Options : Parse_Options := Default_Options)
   is
   begin
      State :=
        (Phase       => State_Root_Value,
         Depth       => 0,
         Stack       => [others => Container_Array],
         Pos         => (if Input'Length = 0 then 1 else Input'First),
         Options     => Options,
         Last_Error  => Status_OK,
         BOM_Checked => False);
   end Initialize;

   procedure Next_Event
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
   is
      Str_Info : String_Token_Info;
      Next_Pos : Cursor_Index;
      Sub_Stat : Parse_Status;
      B        : Octet;
   begin
      Event := Empty_Event;

      if Input'Length = 0 then
         Fail (State, Make_Error (Error_Empty_Input, 0), Status);
         return;
      end if;

      case State.Phase is
         when State_Root_Value =>
            if not State.BOM_Checked then
               State.BOM_Checked := True;
               if Input'Last - State.Pos >= 2
                 and then Input (State.Pos) = 16#EF#
                 and then Input (State.Pos + 1) = 16#BB#
                 and then Input (State.Pos + 2) = 16#BF#
               then
                  if State.Options.Allow_Leading_BOM then
                     State.Pos := State.Pos + 3;
                  else
                     Fail (State,
                           Make_Error (Error_Unexpected_Token,
                                       State.Pos - Input'First),
                           Status);
                     return;
                  end if;
               end if;
            end if;

            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Empty_Input, Input'Length),
                     Status);
               return;
            end if;

            Parse_Value_Token (Input, State, Event, Status);

         when State_Document_End =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos <= Input'Last then
               Fail (State,
                     Make_Error (Error_Trailing_Data,
                                 State.Pos - Input'First),
                     Status);
               return;
            end if;

            State.Phase := State_Finished;
            Event.Kind  := Event_End_Of_Document;
            Status      := Status_OK;

         when State_Array_First =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            if Input (State.Pos) = 16#5D# then
               State.Pos   := State.Pos + 1;
               State.Depth := State.Depth - 1;
               Set_After_Value_Phase (State);
               Event.Kind := Event_End_Array;
               Status     := Status_OK;
            else
               Parse_Value_Token (Input, State, Event, Status);
            end if;

         when State_Array_Next =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            B := Input (State.Pos);
            if B = 16#5D# then
               State.Pos   := State.Pos + 1;
               State.Depth := State.Depth - 1;
               Set_After_Value_Phase (State);
               Event.Kind := Event_End_Array;
               Status     := Status_OK;
            elsif B = 16#2C# then
               State.Pos := State.Pos + 1;
               Skip_Whitespace (Input, State.Pos);
               if State.Pos > Input'Last then
                  Fail (State,
                        Make_Error (Error_Unexpected_EOF, Input'Length),
                        Status);
                  return;
               end if;
               Parse_Value_Token (Input, State, Event, Status);
            else
               Fail (State,
                     Make_Error (Error_Expected_Comma_Or_End,
                                 State.Pos - Input'First),
                     Status);
            end if;

         when State_Object_First =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            B := Input (State.Pos);
            if B = 16#7D# then
               State.Pos   := State.Pos + 1;
               State.Depth := State.Depth - 1;
               Set_After_Value_Phase (State);
               Event.Kind := Event_End_Object;
               Status     := Status_OK;
            elsif B = 16#22# then
               Scan_String (Input, State.Pos, Str_Info, Next_Pos, Sub_Stat);
               if not Is_OK (Sub_Stat) then
                  Fail (State, Sub_Stat, Status);
                  return;
               end if;
               State.Pos            := Next_Pos;
               State.Phase          := State_Object_Colon_Value;
               Event.Kind           := Event_Object_Key;
               Event.Span           := Str_Info.Inner_Span;
               Event.Has_Escapes    := Str_Info.Has_Escapes;
               Event.Decoded_Length := Str_Info.Decoded_Length;
               Status               := Status_OK;
            else
               Fail (State,
                     Make_Error (Error_Expected_Object_Key,
                                 State.Pos - Input'First),
                     Status);
            end if;

         when State_Object_Next =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            B := Input (State.Pos);
            if B = 16#7D# then
               State.Pos   := State.Pos + 1;
               State.Depth := State.Depth - 1;
               Set_After_Value_Phase (State);
               Event.Kind := Event_End_Object;
               Status     := Status_OK;
            elsif B = 16#2C# then
               State.Pos := State.Pos + 1;
               Skip_Whitespace (Input, State.Pos);
               if State.Pos > Input'Last then
                  Fail (State,
                        Make_Error (Error_Unexpected_EOF, Input'Length),
                        Status);
                  return;
               end if;
               if Input (State.Pos) /= 16#22# then
                  Fail (State,
                        Make_Error (Error_Expected_Object_Key,
                                    State.Pos - Input'First),
                        Status);
                  return;
               end if;
               Scan_String (Input, State.Pos, Str_Info, Next_Pos, Sub_Stat);
               if not Is_OK (Sub_Stat) then
                  Fail (State, Sub_Stat, Status);
                  return;
               end if;
               State.Pos            := Next_Pos;
               State.Phase          := State_Object_Colon_Value;
               Event.Kind           := Event_Object_Key;
               Event.Span           := Str_Info.Inner_Span;
               Event.Has_Escapes    := Str_Info.Has_Escapes;
               Event.Decoded_Length := Str_Info.Decoded_Length;
               Status               := Status_OK;
            else
               Fail (State,
                     Make_Error (Error_Expected_Comma_Or_End,
                                 State.Pos - Input'First),
                     Status);
            end if;

         when State_Object_Colon_Value =>
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            if Input (State.Pos) /= 16#3A# then
               Fail (State,
                     Make_Error (Error_Expected_Colon,
                                 State.Pos - Input'First),
                     Status);
               return;
            end if;

            State.Pos := State.Pos + 1;
            Skip_Whitespace (Input, State.Pos);
            if State.Pos > Input'Last then
               Fail (State,
                     Make_Error (Error_Unexpected_EOF, Input'Length),
                     Status);
               return;
            end if;

            Parse_Value_Token (Input, State, Event, Status);

         when State_Finished | State_Failed =>
            Fail (State, Make_Error (Error_Unexpected_Token, 0), Status);
      end case;
   end Next_Event;

   procedure Skip_Value
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Status : out Parse_Status)
   is
      Start_Depth : constant Nesting_Depth := State.Depth;
      Entry_Pos   : constant Cursor_Index  := State.Pos;
      Ev          : Token_Event;
      Ev_Stat     : Parse_Status;
   begin
      Next_Event (Input, State, Ev, Ev_Stat);
      if not Is_OK (Ev_Stat) then
         Status := Ev_Stat;
         return;
      end if;

      if Ev.Kind in Event_Null | Event_Bool | Event_Number | Event_String then
         Status := Status_OK;
         return;
      elsif Ev.Kind not in Event_Start_Object | Event_Start_Array then
         Fail (State,
               Make_Error (Error_Unexpected_Token,
                           Current_Offset (State, Input)),
               Status);
         return;
      end if;

      while State.Depth > Start_Depth loop
         pragma Loop_Invariant (Reader_Valid (State, Input));
         pragma Loop_Invariant
           (State.Phase not in State_Finished | State_Failed);
         pragma Loop_Invariant (State.Depth >= Start_Depth);
         pragma Loop_Invariant (State.Pos > Entry_Pos);
         pragma Loop_Variant (Increases => State.Pos);

         Next_Event (Input, State, Ev, Ev_Stat);
         if not Is_OK (Ev_Stat) then
            Status := Ev_Stat;
            return;
         end if;

         if Ev.Kind = Event_End_Of_Document then
            Fail (State,
                  Make_Error (Error_Unexpected_EOF, Input'Length),
                  Status);
            return;
         end if;
      end loop;

      if State.Phase not in
        State_Document_End | State_Array_Next | State_Object_Next
      then
         Fail (State,
               Make_Error (Error_Unexpected_Token,
                           Current_Offset (State, Input)),
               Status);
         return;
      end if;

      Status := Status_OK;
   end Skip_Value;

   procedure Validate_JSON
     (Input   : Octet_Array;
      Status  : out Parse_Status;
      Options : Parse_Options := Default_Options)
   is
      State   : Reader_State;
      Ev      : Token_Event;
      Ev_Stat : Parse_Status;
   begin
      Initialize (State, Input, Options);

      loop
         pragma Loop_Invariant (Reader_Valid (State, Input));
         pragma Loop_Invariant
           (State.Phase not in State_Finished | State_Failed);
         pragma Loop_Variant (Increases => State.Pos);

         Next_Event (Input, State, Ev, Ev_Stat);
         if not Is_OK (Ev_Stat) then
            Status := Ev_Stat;
            return;
         end if;

         if Ev.Kind = Event_End_Of_Document then
            Status := Status_OK;
            return;
         end if;
      end loop;
   end Validate_JSON;

end JSON_Parser.Reader;
