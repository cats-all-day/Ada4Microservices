--  Zero-allocation streaming pull decoder over JSON_Parser.Reader with a
--  single-token value-start lookahead, subtype bounds validation, and strict
--  object field tracking.

with Interfaces;
with JSON_Parser.Types;  use JSON_Parser.Types;
with JSON_Parser.Reader; use JSON_Parser.Reader;
with JSON_Binder.Types;  use JSON_Binder.Types;

package JSON_Binder.Decoder
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Interfaces.IEEE_Float_64;

   function Is_Value_Start (K : Event_Kind) return Boolean is
     (K in Event_Null
         | Event_Bool
         | Event_Number
         | Event_String
         | Event_Start_Object
         | Event_Start_Array);

   function Event_To_Value_Kind (K : Event_Kind) return Value_Kind is
     (case K is
        when Event_Null         => Kind_Null,
        when Event_Bool         => Kind_Bool,
        when Event_Number       => Kind_Number,
        when Event_String       => Kind_String,
        when Event_Start_Object => Kind_Object,
        when Event_Start_Array  => Kind_Array,
        when others             => Kind_Null)
     with Pre => Is_Value_Start (K);

   type Decoder_State is record
      Reader        : Reader_State;
      Options       : Bind_Options := Default_Bind_Options;
      Has_Lookahead : Boolean      := False;
      Lookahead     : Token_Event  :=
        (Kind           => Event_None,
         Span           => (First => 1, Length => 0),
         Bool_Value     => False,
         Num_Flags      =>
           (Has_Minus    => False,
            Has_Fraction => False,
            Has_Exponent => False),
         Has_Escapes    => False,
         Decoded_Length => 0);
      Failed        : Boolean     := False;
      Last_Status   : Bind_Status := Status_OK;
   end record;

   function Logical_Depth (State : Decoder_State) return Nesting_Depth is
     (if State.Has_Lookahead
        and then State.Lookahead.Kind in Event_Start_Object | Event_Start_Array
        and then State.Reader.Depth >= 1
      then State.Reader.Depth - 1
      else State.Reader.Depth);

   function Decoder_Valid
     (State : Decoder_State;
      Input : Octet_Array) return Boolean
   is (Reader_Valid (State.Reader, Input)
       and then
         (if State.Failed then
            not Is_OK (State.Last_Status) and then not State.Has_Lookahead)
       and then
         (if State.Has_Lookahead then
            not State.Failed
            and then Is_Value_Start (State.Lookahead.Kind)
            and then Input'Length > 0
            and then State.Reader.Phase not in State_Finished | State_Failed
            and then
              (if State.Lookahead.Kind in
                 Event_Start_Object | Event_Start_Array
               then
                 State.Reader.Depth >= 1
                 and then
                   (if State.Lookahead.Kind = Event_Start_Object then
                      State.Reader.Phase = State_Object_First
                    else
                      State.Reader.Phase = State_Array_First)
               else
                 State.Reader.Phase in
                   State_Document_End | State_Array_Next | State_Object_Next)
            and then
              (if State.Lookahead.Kind = Event_String then
                 Span_In_Bounds (State.Lookahead.Span, Input)
                 and then State.Lookahead.Decoded_Length <=
                          State.Lookahead.Span.Length
               elsif State.Lookahead.Kind = Event_Number then
                 Span_In_Bounds (State.Lookahead.Span, Input)
                 and then State.Lookahead.Span.Length >= 1)));

   function Current_Offset
     (State : Decoder_State;
      Input : Octet_Array) return Byte_Count
   is (if Input'Length = 0 then 0
       else State.Reader.Pos - Input'First)
     with Pre => Decoder_Valid (State, Input);

   procedure Initialize
     (State   : out Decoder_State;
      Input   : Octet_Array;
      Options : Bind_Options := Default_Bind_Options)
     with Post => Decoder_Valid (State, Input)
                  and then not State.Failed
                  and then not State.Has_Lookahead
                  and then Logical_Depth (State) = 0;

   procedure Finish_Document
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Phase = State_Finished
                              and then State.Reader.Depth = 0
                            else
                              State.Failed);

   procedure Peek_Kind
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Kind   : out Value_Kind;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Event_To_Value_Kind
                                         (State.Lookahead.Kind) = Kind
                            else
                              State.Failed);

   procedure Try_Decode_Null
     (Input   : Octet_Array;
      State   : in out Decoder_State;
      Is_Null : out Boolean;
      Status  : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then (if Is_Null then not State.Has_Lookahead
                                        else State.Has_Lookahead)
                            else
                              State.Failed and then not Is_Null);

   procedure Decode_Null
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed);

   procedure Skip_Value
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then State.Options = State'Old.Options
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed);

   procedure Decode_Bool
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Boolean;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed and then not Value);

   procedure Decode_Int64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Integer_64;
      Status : out Bind_Status;
      Min    : Interfaces.Integer_64 := Interfaces.Integer_64'First;
      Max    : Interfaces.Integer_64 := Interfaces.Integer_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Value in Min .. Max
                            else
                              State.Failed);

   procedure Decode_UInt64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Unsigned_64;
      Status : out Bind_Status;
      Min    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'First;
      Max    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Value in Min .. Max
                            else
                              State.Failed);

   procedure Decode_Float64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Bind_Status;
      Min    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'First;
      Max    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Value in Min .. Max
                            else
                              State.Failed);

   procedure Decode_String_Bytes
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Output : out Octet_Array;
      Length : out Byte_Count;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Output'Length <= Max_Input_Length,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Length <= Output'Length
                            else
                              State.Failed and then Length = 0);

   procedure Decode_String
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Output : out String;
      Length : out Byte_Count;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Output'Length <= Max_Input_Length,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then Length <= Output'Length
                            else
                              State.Failed and then Length = 0);

   procedure Decode_Optional_Bool
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Bool;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed and then not Value.Is_Present);

   procedure Decode_Optional_Int64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Int64;
      Status : out Bind_Status;
      Min    : Interfaces.Integer_64 := Interfaces.Integer_64'First;
      Max    : Interfaces.Integer_64 := Interfaces.Integer_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then (if Value.Is_Present then
                                          Value.Value in Min .. Max)
                            else
                              State.Failed and then not Value.Is_Present);

   procedure Decode_Optional_UInt64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_UInt64;
      Status : out Bind_Status;
      Min    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'First;
      Max    : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then (if Value.Is_Present then
                                          Value.Value in Min .. Max)
                            else
                              State.Failed and then not Value.Is_Present);

   procedure Decode_Optional_Float64
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Optional_Float64;
      Status : out Bind_Status;
      Min    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'First;
      Max    : Interfaces.IEEE_Float_64 := Interfaces.IEEE_Float_64'Last)
     with Pre  => Decoder_Valid (State, Input) and then Min <= Max,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                              and then (if Value.Is_Present then
                                          Value.Value in Min .. Max)
                            else
                              State.Failed and then not Value.Is_Present);

   procedure Begin_Object
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Depth >= 1
                              and then State.Reader.Phase = State_Object_First
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed);

   procedure Next_Object_Field
     (Input     : Octet_Array;
      State     : in out Decoder_State;
      Has_Field : out Boolean;
      Key_Span  : out Byte_Span;
      Status    : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Pos > State'Old.Reader.Pos
                              and then (if Has_Field then
                                          Span_In_Bounds (Key_Span, Input))
                            else
                              State.Failed and then not Has_Field);

   function Key_Equals
     (Input    : Octet_Array;
      Key_Span : Byte_Span;
      Name     : String) return Boolean
     with Pre => Span_In_Bounds (Key_Span, Input)
                 and then Name'Length <= Max_Input_Length;

   procedure Mark_Field_Seen
     (Tracker   : in out Object_Tracker;
      Field_Idx : Field_Index_Type;
      Input     : Octet_Array;
      State     : in out Decoder_State;
      Key_Span  : Byte_Span;
      Status    : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Field_Idx <= Tracker.Field_Count
                  and then Span_In_Bounds (Key_Span, Input),
          Post => Decoder_Valid (State, Input)
                  and then Tracker.Field_Count = Tracker'Old.Field_Count
                  and then Tracker.Required = Tracker'Old.Required
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then Tracker.Seen (Field_Idx)
                            else
                              State.Failed);

   procedure Handle_Unknown_Field
     (Input    : Octet_Array;
      State    : in out Decoder_State;
      Key_Span : Byte_Span;
      Status   : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Span_In_Bounds (Key_Span, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Options.Allow_Unknown_Fields
                            else
                              State.Failed);

   procedure Validate_Required_Fields
     (Tracker : Object_Tracker;
      Input   : Octet_Array;
      State   : in out Decoder_State;
      Status  : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then All_Required_Seen (Tracker)
                            else
                              State.Failed);

   procedure Begin_Array
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                              and then State.Reader.Depth >= 1
                              and then State.Reader.Phase = State_Array_First
                              and then State.Reader.Pos >= State'Old.Reader.Pos
                            else
                              State.Failed);

   procedure Next_Array_Element
     (Input       : Octet_Array;
      State       : in out Decoder_State;
      Has_Element : out Boolean;
      Status      : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then State.Reader.Pos > State'Old.Reader.Pos
                              and then (if Has_Element then State.Has_Lookahead
                                        else not State.Has_Lookahead)
                            else
                              State.Failed and then not Has_Element);

   generic
      type Target_Int is range <>;
   procedure Decode_Bounded_Int
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Target_Int;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Target_Int'First <= Target_Int'Last,
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                            else
                              State.Failed);

   generic
      type Target_Mod is mod <>;
   procedure Decode_Bounded_Mod
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Target_Mod;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                            else
                              State.Failed);

   generic
      type Inner_Type is private;
      Default_Inner : Inner_Type;
      with procedure Decode_Inner
        (Input  : Octet_Array;
         State  : in out Decoder_State;
         Value  : out Inner_Type;
         Status : out Bind_Status);
   procedure Decode_Nullable
     (Input      : Octet_Array;
      State      : in out Decoder_State;
      Is_Present : out Boolean;
      Value      : out Inner_Type;
      Status     : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if not Is_OK (Status) then
                              State.Failed and then not Is_Present);

   generic
      type Element_Type is private;
      Default_Element : Element_Type;
      Max_Elements    : Positive;
      type Element_Array is array (Positive range <>) of Element_Type;
      with procedure Decode_Element
        (Input  : Octet_Array;
         State  : in out Decoder_State;
         Value  : out Element_Type;
         Status : out Bind_Status);
   procedure Decode_Array
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Items  : out Element_Array;
      Count  : out Natural;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input)
                  and then Items'Length >= Max_Elements,
          Post => Decoder_Valid (State, Input)
                  and then Count <= Max_Elements
                  and then (if not Is_OK (Status) then
                              State.Failed and then Count = 0);

end JSON_Binder.Decoder;
