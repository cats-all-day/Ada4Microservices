--  Statically bounded zero-allocation UTF-8 string type with JSON_Binder
--  decoder and writer adapters.

with Interfaces;
with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;

generic
   Max_Length : Byte_Index;
package JSON_Binder.Bounded_Strings
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   subtype Length_Type is Byte_Count range 0 .. Max_Length;
   subtype Char_Index is Positive range 1 .. Max_Length;
   subtype Storage_Array is Octet_Array (Char_Index);

   type Bounded_String is record
      Length : Length_Type   := 0;
      Data   : Storage_Array := [others => 0];
   end record;

   function Empty_String return Bounded_String is
     ((Length => 0, Data => [others => 0]));

   procedure From_Bytes
     (Bytes  : Octet_Array;
      Result : out Bounded_String;
      Status : out Bind_Status)
     with Post => (if Is_OK (Status) then Result.Length = Bytes'Length
                   else Result.Length = 0);

   procedure From_String
     (S      : String;
      Result : out Bounded_String;
      Status : out Bind_Status)
     with Post => (if Is_OK (Status) then Result.Length = S'Length
                   else Result.Length = 0);

   function To_String (Value : Bounded_String) return String
     with Post => To_String'Result'First = 1
                  and then To_String'Result'Length = Value.Length;

   function Slice (Value : Bounded_String) return Octet_Array
     with Post => Slice'Result'First = 1
                  and then Slice'Result'Length = Value.Length;

   function Equals
     (Left  : Bounded_String;
      Right : Bounded_String) return Boolean;

   function Equals_String
     (Left  : Bounded_String;
      Right : String) return Boolean;

   procedure Decode
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Bounded_String;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input)
                  and then (if Is_OK (Status) then
                              not State.Failed
                              and then not State.Has_Lookahead
                            else
                              State.Failed and then Value.Length = 0);

   procedure Encode
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Bounded_String;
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

   procedure Encode_Field
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Key    : String;
      Value  : Bounded_String;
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

end JSON_Binder.Bounded_Strings;
