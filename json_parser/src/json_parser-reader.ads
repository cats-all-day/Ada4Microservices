--  RFC 8259 Section 2-9: Zero-allocation streaming pull parser & validator.

with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Parser.Reader
  with Pure, SPARK_Mode => On
is

   type Event_Kind is
     (Event_None,
      Event_Null,
      Event_Bool,
      Event_Number,
      Event_String,
      Event_Object_Key,
      Event_Start_Object,
      Event_End_Object,
      Event_Start_Array,
      Event_End_Array,
      Event_End_Of_Document);

   --  Flat event record produced by Next_Event.
   --  For Event_String and Event_Object_Key, Span is the Inner_Span inside
   --  the quotes; for Event_Number, Span covers the raw number token.
   type Token_Event is record
      Kind           : Event_Kind   := Event_None;
      Span           : Byte_Span    := (First => 1, Length => 0);
      Bool_Value     : Boolean      := False;
      Num_Flags      : Number_Flags :=
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False);
      Has_Escapes    : Boolean      := False;
      Decoded_Length : Byte_Count   := 0;
   end record;

   type Container_Kind is (Container_Object, Container_Array);
   type Container_Stack is array (1 .. Max_Allowed_Depth) of Container_Kind;

   type Reader_Phase is
     (State_Root_Value,
      State_Array_First,
      State_Array_Next,
      State_Object_First,
      State_Object_Next,
      State_Object_Colon_Value,
      State_Document_End,
      State_Finished,
      State_Failed);

   type Reader_State is record
      Phase       : Reader_Phase    := State_Root_Value;
      Depth       : Nesting_Depth   := 0;
      Stack       : Container_Stack := [others => Container_Array];
      Pos         : Cursor_Index    := 1;
      Options     : Parse_Options   := Default_Options;
      Last_Error  : Parse_Status    := Status_OK;
      BOM_Checked : Boolean         := False;
   end record;

   function Reader_Valid
     (State : Reader_State;
      Input : Octet_Array) return Boolean
   is (State.Depth <= State.Options.Max_Depth
       and then
         (if Input'Length = 0 then State.Pos = 1
          else State.Pos in Input'First .. Input'Last + 1)
       and then
         (case State.Phase is
            when State_Root_Value | State_Document_End | State_Finished =>
               State.Depth = 0,
            when State_Array_First | State_Array_Next =>
               State.Depth >= 1
               and then State.Stack (State.Depth) = Container_Array,
            when State_Object_First | State_Object_Next
               | State_Object_Colon_Value =>
               State.Depth >= 1
               and then State.Stack (State.Depth) = Container_Object,
            when State_Failed =>
               not Is_OK (State.Last_Error)));

   procedure Initialize
     (State   : out Reader_State;
      Input   : Octet_Array;
      Options : Parse_Options := Default_Options)
     with Post => Reader_Valid (State, Input)
                  and then State.Phase = State_Root_Value
                  and then State.Depth = 0;

   --  Advance the parser by one RFC 8259 token event.
   procedure Next_Event
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Event  : out Token_Event;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Phase not in State_Finished | State_Failed,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       (if Event.Kind = Event_End_Of_Document then
                          State.Phase = State_Finished
                          and then State.Depth = 0
                          and then State.Pos >= State'Old.Pos
                        else
                          State.Phase not in State_Finished | State_Failed
                          and then Input'Length > 0
                          and then State.Pos > State'Old.Pos
                          and then State.Pos <= Input'Last + 1
                          and then
                            (if Event.Kind in
                               Event_Start_Object | Event_Start_Array
                             then
                               State.Depth = State'Old.Depth + 1
                             elsif Event.Kind in
                               Event_End_Object | Event_End_Array
                             then
                               State'Old.Depth >= 1
                               and then State.Depth = State'Old.Depth - 1
                             else
                               State.Depth = State'Old.Depth)
                          and then
                            (if Event.Kind in
                               Event_Null
                               | Event_Bool
                               | Event_Number
                               | Event_String
                               | Event_End_Object
                               | Event_End_Array
                             then
                               State.Phase in
                                 State_Document_End
                                 | State_Array_Next
                                 | State_Object_Next
                             elsif Event.Kind = Event_Object_Key then
                               State.Phase = State_Object_Colon_Value
                             elsif Event.Kind = Event_Start_Object then
                               State.Phase = State_Object_First
                             elsif Event.Kind = Event_Start_Array then
                               State.Phase = State_Array_First)
                          and then
                            (if Event.Kind in Event_String | Event_Object_Key
                             then
                               Span_In_Bounds (Event.Span, Input)
                               and then Event.Decoded_Length <=
                                        Event.Span.Length
                             elsif Event.Kind = Event_Number then
                               Span_In_Bounds (Event.Span, Input)
                               and then Event.Span.Length >= 1))
                     else
                       State.Phase = State_Failed);

   --  Skip a complete JSON value (scalar, array, or object), returning to the
   --  caller's nesting depth. Useful for ignoring unknown keys during
   --  streaming deserialization.
   procedure Skip_Value
     (Input  : Octet_Array;
      State  : in out Reader_State;
      Status : out Parse_Status)
     with Pre  => Reader_Valid (State, Input)
                  and then State.Phase in
                    State_Root_Value
                    | State_Array_First
                    | State_Array_Next
                    | State_Object_Colon_Value,
          Post => Reader_Valid (State, Input)
                  and then
                    (if Is_OK (Status) then
                       State.Depth = State'Old.Depth
                       and then State.Pos > State'Old.Pos
                       and then State.Phase in
                         State_Document_End
                         | State_Array_Next
                         | State_Object_Next
                     else
                       State.Phase = State_Failed);

   --  Validate that Input is a complete, well-formed RFC 8259 JSON text.
   procedure Validate_JSON
     (Input   : Octet_Array;
      Status  : out Parse_Status;
      Options : Parse_Options := Default_Options);

end JSON_Parser.Reader;
