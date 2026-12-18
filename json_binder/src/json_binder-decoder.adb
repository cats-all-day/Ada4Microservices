--  Implementation of JSON_Binder.Decoder streaming pull decoder.

with JSON_Parser.Strings;
with JSON_Parser.Numbers;

package body JSON_Binder.Decoder
  with SPARK_Mode => On
is

   function Empty_Event return Token_Event is
     ((Kind           => Event_None,
       Span           => (First => 1, Length => 0),
       Bool_Value     => False,
       Num_Flags      =>
         (Has_Minus    => False,
          Has_Fraction => False,
          Has_Exponent => False),
       Has_Escapes    => False,
       Decoded_Length => 0));

   function Span_Start_Offset
     (Span  : Byte_Span;
      Input : Octet_Array) return Byte_Count
   is (if Input'Length = 0 or else Span.Length = 0 then 0
       else Span.First - Input'First)
     with Pre => Span_In_Bounds (Span, Input);

   procedure Fail
     (State  : in out Decoder_State;
      Err    : Bind_Status;
      Status : out Bind_Status)
     with Pre  => not Is_OK (Err),
          Post => State.Failed
                  and then not State.Has_Lookahead
                  and then State.Last_Status = Err
                  and then Status = Err
                  and then not Is_OK (Status)
                  and then State.Reader = State'Old.Reader
                  and then State.Options = State'Old.Options;

   procedure Fail
     (State  : in out Decoder_State;
      Err    : Bind_Status;
      Status : out Bind_Status)
   is
   begin
      State.Has_Lookahead := False;
      State.Lookahead     := Empty_Event;
      State.Failed        := True;
      State.Last_Status   := Err;
      Status              := Err;
   end Fail;

   function Expects_Value (Phase : Reader_Phase) return Boolean is
     (Phase in State_Root_Value
             | State_Array_First
             | State_Array_Next
             | State_Object_Colon_Value);

   --  Obtain the next value-start event, consuming lookahead if present.
   procedure Acquire_Value_Event
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Event  : out Token_Event;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then Is_Value_Start (Event.Kind)
                              and then Input'Length > 0
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then
                                (if Event.Kind in
                                   Event_Start_Object | Event_Start_Array
                                 then
                                   State.Reader.Depth >= 1
                                   and then
                                     (if Event.Kind = Event_Start_Object then
                                        State.Reader.Phase = State_Object_First
                                      else
                                        State.Reader.Phase = State_Array_First)
                                 else
                                   State.Reader.Phase in
                                     State_Document_End
                                     | State_Array_Next
                                     | State_Object_Next)
                              and then
                                (if Event.Kind = Event_String then
                                   Span_In_Bounds (Event.Span, Input)
                                   and then Event.Decoded_Length <=
                                            Event.Span.Length
                                 elsif Event.Kind = Event_Number then
                                   Span_In_Bounds (Event.Span, Input)
                                   and then Event.Span.Length >= 1)
                            else
                              State.Failed);

   procedure Acquire_Value_Event
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Event  : out Token_Event;
      Status : out Bind_Status)
   is
      PS : Parse_Status;
   begin
      Event := Empty_Event;

      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead then
         Event               := State.Lookahead;
         State.Has_Lookahead := False;
         State.Lookahead     := Empty_Event;
         Status              := Status_OK;
         return;
      end if;

      if not Expects_Value (State.Reader.Phase) then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Next_Event (Input, State.Reader, Event, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         Event := Empty_Event;
         return;
      end if;

      if not Is_Value_Start (Event.Kind) then
         Fail
           (State,
            Make_Error
              (Error_Malformed_JSON,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         Event := Empty_Event;
         return;
      end if;

      Status := Status_OK;
   end Acquire_Value_Event;

   procedure Initialize
     (State   : out Decoder_State;
      Input   : Octet_Array;
      Options : Bind_Options := Default_Bind_Options)
   is
      R : Reader_State;
   begin
      JSON_Parser.Reader.Initialize (R, Input, To_Parse_Options (Options));
      State :=
        (Reader        => R,
         Options       => Options,
         Has_Lookahead => False,
         Lookahead     => Empty_Event,
         Failed        => False,
         Last_Status   => Status_OK);
   end Initialize;

   procedure Finish_Document
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
      PS : Parse_Status;
   begin
      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead
        or else State.Reader.Depth /= 0
        or else State.Reader.Phase /= State_Document_End
      then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => Logical_Depth (State)),
            Status);
         return;
      end if;

      Next_Event (Input, State.Reader, Ev, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Ev.Kind /= Event_End_Of_Document then
         Fail
           (State,
            Make_Error
              (Error_Trailing_Data,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Status := Status_OK;
   end Finish_Document;

   procedure Peek_Kind
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Kind   : out Value_Kind;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
      PS : Parse_Status;
   begin
      Kind := Kind_Null;

      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead then
         Kind   := Event_To_Value_Kind (State.Lookahead.Kind);
         Status := Status_OK;
         return;
      end if;

      if not Expects_Value (State.Reader.Phase) then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Next_Event (Input, State.Reader, Ev, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if not Is_Value_Start (Ev.Kind) then
         Fail
           (State,
            Make_Error
              (Error_Malformed_JSON,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      State.Has_Lookahead := True;
      State.Lookahead     := Ev;
      Kind                := Event_To_Value_Kind (Ev.Kind);
      Status              := Status_OK;
   end Peek_Kind;

   procedure Try_Decode_Null
     (Input   : Octet_Array;
      State   : in out Decoder_State;
      Is_Null : out Boolean;
      Status  : out Bind_Status)
   is
      Kind : Value_Kind;
   begin
      Is_Null := False;
      Peek_Kind (Input, State, Kind, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Kind = Kind_Null then
         State.Has_Lookahead := False;
         State.Lookahead     := Empty_Event;
         Is_Null             := True;
      end if;
   end Try_Decode_Null;

   procedure Decode_Null
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
   begin
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Null then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
      end if;
   end Decode_Null;

   procedure Skip_Value
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
   is
      Start_Pos    : Cursor_Index;
      Target_Depth : Nesting_Depth;
      Ev           : Token_Event;
      PS           : Parse_Status;
   begin
      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead then
         Ev                  := State.Lookahead;
         State.Has_Lookahead := False;
         State.Lookahead     := Empty_Event;

         if Ev.Kind not in Event_Start_Object | Event_Start_Array then
            Status := Status_OK;
            return;
         end if;

         Target_Depth := State.Reader.Depth - 1;
         while State.Reader.Depth > Target_Depth loop
            pragma Loop_Invariant (Reader_Valid (State.Reader, Input));
            pragma Loop_Invariant (State.Reader.Depth > Target_Depth);
            pragma Loop_Invariant
              (State.Reader.Pos >= State'Loop_Entry.Reader.Pos);
            pragma Loop_Variant (Increases => State.Reader.Pos);

            if State.Reader.Phase in State_Finished | State_Failed then
               Fail
                 (State,
                  Make_Error
                    (Error_Unexpected_EOF,
                     Offset => Current_Offset (State, Input),
                     Depth  => State.Reader.Depth),
                  Status);
               return;
            end if;

            Start_Pos := State.Reader.Pos;
            Next_Event (Input, State.Reader, Ev, PS);
            if not JSON_Parser.Types.Is_OK (PS) then
               Fail
                 (State, From_Parse_Status (PS, State.Reader.Depth), Status);
               return;
            end if;

            if Ev.Kind = Event_End_Of_Document then
               Fail
                 (State,
                  Make_Error
                    (Error_Unexpected_EOF,
                     Offset => Current_Offset (State, Input),
                     Depth  => State.Reader.Depth),
                  Status);
               return;
            end if;

            pragma Assert (State.Reader.Pos > Start_Pos);
         end loop;

         Status := Status_OK;
         return;
      end if;

      if not Expects_Value (State.Reader.Phase) then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      JSON_Parser.Reader.Skip_Value (Input, State.Reader, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      Status := Status_OK;
   end Skip_Value;

   procedure Decode_Bool
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Boolean;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
   begin
      Value := False;
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Bool then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Value := Ev.Bool_Value;
   end Decode_Bool;

   procedure Decode_Int64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Integer_64;
      Status : out Bind_Status;
      Min    : Interfaces.Integer_64 := Interfaces.Integer_64'First;
      Max    : Interfaces.Integer_64 := Interfaces.Integer_64'Last)
   is
      Ev     : Token_Event;
      PS     : Parse_Status;
      Parsed : Interfaces.Integer_64;
   begin
      Value := Min;
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Number then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      JSON_Parser.Numbers.Parse_Int64 (Input, Ev.Span, Parsed, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Parsed < Min or else Parsed > Max then
         Fail
           (State,
            Make_Error
              (Error_Number_Overflow,
               Offset => Span_Start_Offset (Ev.Span, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Value := Parsed;
   end Decode_Int64;

   procedure Decode_UInt64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Unsigned_64;
      Status : out Bind_Status;
      Min    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'First;
      Max    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
   is
      Ev     : Token_Event;
      PS     : Parse_Status;
      Parsed : Interfaces.Unsigned_64;
   begin
      Value := Min;
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Number then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      JSON_Parser.Numbers.Parse_UInt64 (Input, Ev.Span, Parsed, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Parsed < Min or else Parsed > Max then
         Fail
           (State,
            Make_Error
              (Error_Number_Overflow,
               Offset => Span_Start_Offset (Ev.Span, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Value := Parsed;
   end Decode_UInt64;

   procedure Decode_Float64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Bind_Status;
      Min    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'First;
      Max    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'Last)
   is
      Ev     : Token_Event;
      PS     : Parse_Status;
      Parsed : Interfaces.IEEE_Float_64;
   begin
      Value := Min;
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Number then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      JSON_Parser.Numbers.Parse_Float64 (Input, Ev.Span, Parsed, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Parsed < Min or else Parsed > Max then
         Fail
           (State,
            Make_Error
              (Error_Number_Overflow,
               Offset => Span_Start_Offset (Ev.Span, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      Value := Parsed;
   end Decode_Float64;

   procedure Decode_String_Bytes
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Output : out Octet_Array;
      Length : out Byte_Count;
      Status : out Bind_Status)
   is
      Ev      : Token_Event;
      PS      : Parse_Status;
      Written : Byte_Count;
   begin
      Output := [others => 0];
      Length := 0;

      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_String then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      if Ev.Decoded_Length > Output'Length then
         Fail
           (State,
            Make_Error
              (Error_String_Overflow,
               Offset => Span_Start_Offset (Ev.Span, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      if Ev.Decoded_Length = 0 then
         Length := 0;
         return;
      end if;

      JSON_Parser.Strings.Unescape_String
        (Input, Ev.Span, Output, Written, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      Length := Written;
   end Decode_String_Bytes;

   procedure Unescape_Into_String
     (Input       : Octet_Array;
      Span        : Byte_Span;
      Decoded_Len : Byte_Count;
      Output      : out String;
      Length      : out Byte_Count;
      Status      : out Parse_Status)
     with Pre  => Span_In_Bounds (Span, Input)
                  and then Decoded_Len in 1 .. Output'Length
                  and then Output'Length <= Max_Input_Length,
          Post => (if JSON_Parser.Types.Is_OK (Status) then
                     Length <= Decoded_Len and then Length <= Output'Length
                   else
                     Length = 0);

   procedure Unescape_Into_String
     (Input       : Octet_Array;
      Span        : Byte_Span;
      Decoded_Len : Byte_Count;
      Output      : out String;
      Length      : out Byte_Count;
      Status      : out Parse_Status)
   is
      Tmp     : Octet_Array (1 .. Decoded_Len);
      Written : Byte_Count;
   begin
      Output := [others => ' '];
      Length := 0;

      JSON_Parser.Strings.Unescape_String (Input, Span, Tmp, Written, Status);
      if not JSON_Parser.Types.Is_OK (Status) then
         return;
      end if;

      if Written > Decoded_Len then
         Status :=
           Make_Error
             (Error_Buffer_Too_Small, Span_Start_Offset (Span, Input));
         return;
      end if;

      if Written = 0 then
         Length := 0;
         return;
      end if;

      for I in 0 .. Written - 1 loop
         Output (Output'First + I) :=
           Character'Val (Natural (Tmp (1 + I)));
      end loop;
      Length := Written;
   end Unescape_Into_String;

   procedure Decode_String
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Output : out String;
      Length : out Byte_Count;
      Status : out Bind_Status)
   is
      Ev      : Token_Event;
      PS      : Parse_Status;
   begin
      Output := [others => ' '];
      Length := 0;

      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_String then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      if Ev.Decoded_Length > Output'Length then
         Fail
           (State,
            Make_Error
              (Error_String_Overflow,
               Offset => Span_Start_Offset (Ev.Span, Input),
               Depth  => State.Reader.Depth),
            Status);
         return;
      end if;

      if Ev.Decoded_Length = 0 then
         Length := 0;
         return;
      end if;

      Unescape_Into_String
        (Input, Ev.Span, Ev.Decoded_Length, Output, Length, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;
   end Decode_String;

   procedure Decode_Optional_Bool
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Bool;
      Status : out Bind_Status)
   is
      Is_Null : Boolean;
      V       : Boolean;
   begin
      Value := Absent_Bool;
      Try_Decode_Null (Input, State, Is_Null, Status);
      if not Is_OK (Status) or else Is_Null then
         return;
      end if;

      Decode_Bool (Input, State, V, Status);
      if Is_OK (Status) then
         Value := Some_Bool (V);
      end if;
   end Decode_Optional_Bool;

   procedure Decode_Optional_Int64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Int64;
      Status : out Bind_Status;
      Min    : Interfaces.Integer_64 := Interfaces.Integer_64'First;
      Max    : Interfaces.Integer_64 := Interfaces.Integer_64'Last)
   is
      Is_Null : Boolean;
      V       : Interfaces.Integer_64;
   begin
      Value := Absent_Int64;
      Try_Decode_Null (Input, State, Is_Null, Status);
      if not Is_OK (Status) or else Is_Null then
         return;
      end if;

      Decode_Int64 (Input, State, V, Status, Min, Max);
      if Is_OK (Status) then
         Value := Some_Int64 (V);
      end if;
   end Decode_Optional_Int64;

   procedure Decode_Optional_UInt64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_UInt64;
      Status : out Bind_Status;
      Min    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'First;
      Max    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
   is
      Is_Null : Boolean;
      V       : Interfaces.Unsigned_64;
   begin
      Value := Absent_UInt64;
      Try_Decode_Null (Input, State, Is_Null, Status);
      if not Is_OK (Status) or else Is_Null then
         return;
      end if;

      Decode_UInt64 (Input, State, V, Status, Min, Max);
      if Is_OK (Status) then
         Value := Some_UInt64 (V);
      end if;
   end Decode_Optional_UInt64;

   procedure Decode_Optional_Float64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Float64;
      Status : out Bind_Status;
      Min    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'First;
      Max    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'Last)
   is
      Is_Null : Boolean;
      V       : Interfaces.IEEE_Float_64;
   begin
      Value := Absent_Float64;
      Try_Decode_Null (Input, State, Is_Null, Status);
      if not Is_OK (Status) or else Is_Null then
         return;
      end if;

      Decode_Float64 (Input, State, V, Status, Min, Max);
      if Is_OK (Status) then
         Value := Some_Float64 (V);
      end if;
   end Decode_Optional_Float64;

   procedure Begin_Object
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
   begin
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Start_Object then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
      end if;
   end Begin_Object;

   procedure Next_Object_Field
     (Input     : Octet_Array;
      State     : in out Decoder_State;
      Has_Field : out Boolean;
      Key_Span  : out Byte_Span;
      Status    : out Bind_Status)
   is
      Ev : Token_Event;
      PS : Parse_Status;
   begin
      Has_Field := False;
      Key_Span  := (First => 1, Length => 0);

      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead
        or else State.Reader.Phase not in
          State_Object_First | State_Object_Next
      then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => Logical_Depth (State)),
            Status);
         return;
      end if;

      Next_Event (Input, State.Reader, Ev, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Ev.Kind = Event_End_Object then
         Has_Field := False;
         Status    := Status_OK;
      elsif Ev.Kind = Event_Object_Key then
         Has_Field := True;
         Key_Span  := Ev.Span;
         Status    := Status_OK;
      else
         Fail
           (State,
            Make_Error
              (Error_Malformed_JSON,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
      end if;
   end Next_Object_Field;

   function Key_Equals
     (Input    : Octet_Array;
      Key_Span : Byte_Span;
      Name     : String) return Boolean
   is (JSON_Parser.Strings.String_Equals (Input, Key_Span, Name));

   procedure Mark_Field_Seen
     (Tracker   : in out Object_Tracker;
      Field_Idx : Field_Index_Type;
      Input     : Octet_Array;
      State     : in out Decoder_State;
      Key_Span  : Byte_Span;
      Status    : out Bind_Status)
   is
   begin
      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if Tracker.Seen (Field_Idx)
        and then not State.Options.Allow_Duplicate_Fields
      then
         Fail
           (State,
            Make_Error
              (Error_Duplicate_Field,
               Offset      => Span_Start_Offset (Key_Span, Input),
               Field_Index => Field_Idx,
               Depth       => Logical_Depth (State)),
            Status);
         return;
      end if;

      Tracker.Seen (Field_Idx) := True;
      Status := Status_OK;
   end Mark_Field_Seen;

   procedure Handle_Unknown_Field
     (Input    : Octet_Array;
      State    : in out Decoder_State;
      Key_Span : Byte_Span;
      Status   : out Bind_Status)
   is
   begin
      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if not State.Options.Allow_Unknown_Fields then
         Fail
           (State,
            Make_Error
              (Error_Unknown_Field,
               Offset => Span_Start_Offset (Key_Span, Input),
               Depth  => Logical_Depth (State)),
            Status);
         return;
      end if;

      Skip_Value (Input, State, Status);
   end Handle_Unknown_Field;

   procedure Validate_Required_Fields
     (Tracker : Object_Tracker;
      Input   : Octet_Array;
      State   : in out Decoder_State;
      Status  : out Bind_Status)
   is
   begin
      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      for I in 1 .. Tracker.Field_Count loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 =>
              (if Tracker.Required (J) then Tracker.Seen (J)));

         if Tracker.Required (I) and then not Tracker.Seen (I) then
            Fail
              (State,
               Make_Error
                 (Error_Missing_Required_Field,
                  Offset      => Current_Offset (State, Input),
                  Field_Index => I,
                  Depth       => Logical_Depth (State)),
               Status);
            return;
         end if;
      end loop;

      Status := Status_OK;
   end Validate_Required_Fields;

   procedure Begin_Array
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
   is
      Ev : Token_Event;
   begin
      Acquire_Value_Event (Input, State, Ev, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Ev.Kind /= Event_Start_Array then
         Fail
           (State,
            Make_Error
              (Error_Type_Mismatch,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
      end if;
   end Begin_Array;

   procedure Next_Array_Element
     (Input       : Octet_Array;
      State       : in out Decoder_State;
      Has_Element : out Boolean;
      Status      : out Bind_Status)
   is
      Ev : Token_Event;
      PS : Parse_Status;
   begin
      Has_Element := False;

      if State.Failed then
         Status := State.Last_Status;
         return;
      end if;

      if State.Has_Lookahead
        or else State.Reader.Phase not in State_Array_First | State_Array_Next
      then
         Fail
           (State,
            Make_Error
              (Error_Invalid_State,
               Offset => Current_Offset (State, Input),
               Depth  => Logical_Depth (State)),
            Status);
         return;
      end if;

      Next_Event (Input, State.Reader, Ev, PS);
      if not JSON_Parser.Types.Is_OK (PS) then
         Fail (State, From_Parse_Status (PS, State.Reader.Depth), Status);
         return;
      end if;

      if Ev.Kind = Event_End_Array then
         Has_Element := False;
         Status      := Status_OK;
      elsif Is_Value_Start (Ev.Kind) then
         State.Has_Lookahead := True;
         State.Lookahead     := Ev;
         Has_Element         := True;
         Status              := Status_OK;
      else
         Fail
           (State,
            Make_Error
              (Error_Malformed_JSON,
               Offset => Current_Offset (State, Input),
               Depth  => State.Reader.Depth),
            Status);
      end if;
   end Next_Array_Element;

   procedure Decode_Bounded_Int
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Target_Int;
      Status : out Bind_Status)
   is
      Raw : Interfaces.Integer_64;
   begin
      Value := Target_Int'First;
      Decode_Int64
        (Input  => Input,
         State  => State,
         Value  => Raw,
         Status => Status,
         Min    => Interfaces.Integer_64 (Target_Int'First),
         Max    => Interfaces.Integer_64 (Target_Int'Last));
      if Is_OK (Status) then
         Value := Target_Int (Raw);
      end if;
   end Decode_Bounded_Int;

   procedure Decode_Bounded_Mod
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Target_Mod;
      Status : out Bind_Status)
   is
      Raw : Interfaces.Unsigned_64;
   begin
      Value := 0;
      Decode_UInt64
        (Input  => Input,
         State  => State,
         Value  => Raw,
         Status => Status,
         Min    => 0,
         Max    => Interfaces.Unsigned_64 (Target_Mod'Last));
      if Is_OK (Status) then
         Value := Target_Mod (Raw);
      end if;
   end Decode_Bounded_Mod;

   procedure Decode_Nullable
     (Input      : Octet_Array;
      State      : in out Decoder_State;
      Is_Present : out Boolean;
      Value      : out Inner_Type;
      Status     : out Bind_Status)
   is
      Is_Null : Boolean;
   begin
      Is_Present := False;
      Value      := Default_Inner;

      Try_Decode_Null (Input, State, Is_Null, Status);
      if not Is_OK (Status) or else Is_Null then
         return;
      end if;

      Decode_Inner (Input, State, Value, Status);
      if not Is_OK (Status) then
         Value := Default_Inner;
         if not State.Failed then
            declare
               Err_Copy : constant Bind_Status := Status;
            begin
               Fail (State, Err_Copy, Status);
            end;
         end if;
         return;
      end if;

      Is_Present := True;
   end Decode_Nullable;

   procedure Decode_Array
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Items  : out Element_Array;
      Count  : out Natural;
      Status : out Bind_Status)
   is
      Has_Elem : Boolean;
      Elem     : Element_Type;
      Idx      : Natural := 0;
   begin
      Items := [others => Default_Element];
      Count := 0;

      Begin_Array (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      for Step in 1 .. Max_Elements + 1 loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Idx = Step - 1);
         pragma Loop_Invariant (Idx <= Max_Elements);

         Next_Array_Element (Input, State, Has_Elem, Status);
         if not Is_OK (Status) then
            Items := [others => Default_Element];
            Count := 0;
            return;
         end if;

         if not Has_Elem then
            Count  := Idx;
            Status := Status_OK;
            return;
         end if;

         if Idx = Max_Elements then
            Items := [others => Default_Element];
            Count := 0;
            Fail
              (State,
               Make_Error
                 (Error_Array_Overflow,
                  Offset => Current_Offset (State, Input),
                  Depth  => Logical_Depth (State)),
               Status);
            return;
         end if;

         Decode_Element (Input, State, Elem, Status);
         if not Is_OK (Status) then
            Items := [others => Default_Element];
            Count := 0;
            if not State.Failed then
               declare
                  Err_Copy : constant Bind_Status := Status;
               begin
                  Fail (State, Err_Copy, Status);
               end;
            end if;
            return;
         end if;

         if State.Failed then
            Items  := [others => Default_Element];
            Count  := 0;
            Status := State.Last_Status;
            return;
         end if;

         Items (Items'First + Idx) := Elem;
         Idx := Idx + 1;
      end loop;

      Items := [others => Default_Element];
      Count := 0;
      Fail
        (State,
         Make_Error
           (Error_Array_Overflow,
            Offset => Current_Offset (State, Input),
            Depth  => Logical_Depth (State)),
         Status);
   end Decode_Array;

end JSON_Binder.Decoder;
