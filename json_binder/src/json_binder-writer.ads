--  Zero-allocation atomic JSON writer with RFC 8259 string escaping, pure
--  SPARK Gold IEEE 754 binary64 formatting, dry-run sizing, and strict
--  buffer-bounds & frame-preservation postconditions.

with Interfaces;
with JSON_Parser.Types; use JSON_Parser.Types;
with JSON_Binder.Types; use JSON_Binder.Types;

package JSON_Binder.Writer
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   type Container_Kind is (Container_Object, Container_Array);
   type Container_Stack is array (1 .. Max_Allowed_Depth) of Container_Kind;

   type Writer_Phase is
     (Writer_Root_Value,
      Writer_Array_First,
      Writer_Array_Next,
      Writer_Object_First,
      Writer_Object_Next,
      Writer_Object_Value,
      Writer_Document_End,
      Writer_Finished,
      Writer_Failed);

   type Writer_State is record
      Phase      : Writer_Phase    := Writer_Root_Value;
      Depth      : Nesting_Depth   := 0;
      Max_Depth  : Depth_Limit     := 32;
      Stack      : Container_Stack := [others => Container_Array];
      Written    : Byte_Count      := 0;
      Dry_Run    : Boolean         := False;
      Last_Error : Bind_Status     := Status_OK;
   end record;

   function Writer_Valid
     (State  : Writer_State;
      Output : Octet_Array) return Boolean
   is (State.Depth <= State.Max_Depth
       and then
         (if not State.Dry_Run then State.Written <= Output'Length)
       and then
         (case State.Phase is
            when Writer_Root_Value | Writer_Document_End | Writer_Finished =>
               State.Depth = 0,
            when Writer_Array_First | Writer_Array_Next =>
               State.Depth >= 1
               and then State.Stack (State.Depth) = Container_Array,
            when Writer_Object_First | Writer_Object_Next
               | Writer_Object_Value =>
               State.Depth >= 1
               and then State.Stack (State.Depth) = Container_Object,
            when Writer_Failed =>
               not Is_OK (State.Last_Error)));

   function Buffer_Preserved_Outside
     (Before   : Octet_Array;
      After    : Octet_Array;
      Old_Used : Byte_Count;
      New_Used : Byte_Count) return Boolean
   is (Before'First = After'First
       and then Before'Last = After'Last
       and then
         (for all K in After'Range =>
            (if K < After'First + Old_Used
               or else K >= After'First + New_Used
             then After (K) = Before (K))))
     with Pre => Before'First = After'First
                 and then Before'Last = After'Last
                 and then Old_Used <= After'Length
                 and then New_Used <= After'Length;

   procedure Initialize
     (State     : out Writer_State;
      Output    : Octet_Array;
      Max_Depth : Depth_Limit := 32)
     with Post => Writer_Valid (State, Output)
                  and then not State.Dry_Run
                  and then State.Phase = Writer_Root_Value
                  and then State.Depth = 0
                  and then State.Written = 0
                  and then State.Max_Depth = Max_Depth;

   procedure Initialize_Dry_Run
     (State     : out Writer_State;
      Max_Depth : Depth_Limit := 32)
     with Post => State.Dry_Run
                  and then State.Phase = Writer_Root_Value
                  and then State.Depth = 0
                  and then State.Written = 0
                  and then State.Max_Depth = Max_Depth;

   procedure Finalize
     (State  : in out Writer_State;
      Output : Octet_Array;
      Length : out Byte_Count;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output)
                  and then State.Dry_Run = State'Old.Dry_Run
                  and then (if Is_OK (Status) then
                              State.Phase = Writer_Finished
                              and then State.Depth = 0
                              and then Length = State.Written
                              and then State.Written = State'Old.Written
                            else
                              State.Phase = Writer_Failed
                              and then Length = 0);

   procedure Begin_Object
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure End_Object
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Begin_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure End_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Key_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Key
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_Null
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Bool
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Boolean;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Int64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_UInt64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Unsigned_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Float64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.IEEE_Float_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_String_Bytes
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_String
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : String;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Value'Length <= Max_Input_Length,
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

   procedure Write_Optional_Bool
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Bool;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Optional_Int64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Int64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Optional_UInt64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_UInt64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   procedure Write_Optional_Float64
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Optional_Float64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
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

   --  Atomic key + value field writers (never leave a dangling "key": on
   --  buffer exhaustion or invalid UTF-8 in either key or value).

   procedure Write_Null_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_Bool_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Boolean;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_Int64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_UInt64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.Unsigned_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_Float64_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Interfaces.IEEE_Float_64;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_String_Bytes_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Octet_Array;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length,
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

   procedure Write_String_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : String;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Key'Length <= Max_Input_Length
                  and then Value'Length <= Max_Input_Length,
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

   --  Generic bounded array encoder.
   generic
      type Element_Type is private;
      type Element_Array is array (Positive range <>) of Element_Type;
      with procedure Encode_Element
        (State  : in out Writer_State;
         Output : in out Octet_Array;
         Value  : Element_Type;
         Status : out Bind_Status);
   procedure Encode_Array
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Items  : Element_Array;
      Count  : Natural;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output)
                  and then Count <= Items'Length,
          Post => Writer_Valid (State, Output)
                  and then (if not Is_OK (Status) then
                              State.Phase = Writer_Failed);

end JSON_Binder.Writer;
