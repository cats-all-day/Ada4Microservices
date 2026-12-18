--  Core flat error taxonomy, options, schema trackers, and optional scalars.

with Interfaces;
with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Binder.Types
  with Pure, SPARK_Mode => On
is
   --  Flat binding error taxonomy covering syntax, schema, bounds, and state.
   type Bind_Error_Kind is
     (Bind_OK,
      Error_Malformed_JSON,
      Error_Unexpected_EOF,
      Error_Trailing_Data,
      Error_Max_Depth_Exceeded,
      Error_Type_Mismatch,
      Error_Missing_Required_Field,
      Error_Unknown_Field,
      Error_Duplicate_Field,
      Error_String_Overflow,
      Error_Number_Overflow,
      Error_Array_Overflow,
      Error_Buffer_Exhausted,
      Error_Invalid_UTF8,
      Error_Invalid_Value,
      Error_Invalid_State);

   --  Flat non-discriminated status record to keep out-parameter proofs clean.
   type Bind_Status is record
      Error        : Bind_Error_Kind := Bind_OK;
      Parser_Error : JSON_Parser.Types.Error_Kind :=
        JSON_Parser.Types.No_Error;
      Offset       : Byte_Count := 0;
      Field_Index  : Natural := 0;
      Depth        : Nesting_Depth := 0;
   end record;

   function Status_OK return Bind_Status is
     ((Error        => Bind_OK,
       Parser_Error => JSON_Parser.Types.No_Error,
       Offset       => 0,
       Field_Index  => 0,
       Depth        => 0));

   function Is_OK (Status : Bind_Status) return Boolean is
     (Status.Error = Bind_OK);

   function Make_Error
     (Err          : Bind_Error_Kind;
      Offset       : Byte_Count := 0;
      Field_Index  : Natural := 0;
      Depth        : Nesting_Depth := 0;
      Parser_Error : JSON_Parser.Types.Error_Kind :=
        JSON_Parser.Types.No_Error) return Bind_Status
   is ((Error        => Err,
        Parser_Error => Parser_Error,
        Offset       => Offset,
        Field_Index  => Field_Index,
        Depth        => Depth))
     with Pre  => Err /= Bind_OK,
          Post => not Is_OK (Make_Error'Result)
                  and then Make_Error'Result.Error = Err;

   function Map_Parse_Error
     (Err : JSON_Parser.Types.Error_Kind) return Bind_Error_Kind
   is (case Err is
         when No_Error                  => Bind_OK,
         when Error_Unexpected_EOF      => Error_Unexpected_EOF,
         when Error_Trailing_Data       => Error_Trailing_Data,
         when Error_Max_Depth_Exceeded  => Error_Max_Depth_Exceeded,
         when Error_Invalid_UTF8        => Error_Invalid_UTF8,
         when Error_Number_Out_Of_Range => Error_Number_Overflow,
         when Error_Type_Mismatch       => Error_Type_Mismatch,
         when Error_Buffer_Too_Small    => Error_String_Overflow,
         when others                    => Error_Malformed_JSON);

   function From_Parse_Status
     (PS    : Parse_Status;
      Depth : Nesting_Depth := 0) return Bind_Status
   is (if JSON_Parser.Types.Is_OK (PS) then
         Status_OK
       else
         (Error        => Map_Parse_Error (PS.Error),
          Parser_Error => PS.Error,
          Offset       => PS.Offset,
          Field_Index  => 0,
          Depth        => Depth))
     with Post => Is_OK (From_Parse_Status'Result)
                  = JSON_Parser.Types.Is_OK (PS);

   --  Short lowercase ASCII snake_case code name for structured error bodies.
   function Error_Code_Name (Err : Bind_Error_Kind) return String
     with Post => Error_Code_Name'Result'First = 1
                  and then Error_Code_Name'Result'Length in 1 .. 32;

   --  Configurable binding options shared across decoder and codec calls.
   type Bind_Options is record
      Max_Depth              : Depth_Limit := 32;
      Allow_Leading_BOM      : Boolean     := False;
      Allow_Unknown_Fields   : Boolean     := False;
      Allow_Duplicate_Fields : Boolean     := False;
   end record;

   Default_Bind_Options : constant Bind_Options :=
     (Max_Depth              => 32,
      Allow_Leading_BOM      => False,
      Allow_Unknown_Fields   => False,
      Allow_Duplicate_Fields => False);

   function To_Parse_Options (Opts : Bind_Options) return Parse_Options is
     ((Max_Depth         => Opts.Max_Depth,
       Allow_Leading_BOM => Opts.Allow_Leading_BOM));

   --  Statically bounded field presence/required tracking for JSON objects.
   Max_Object_Fields : constant := 64;
   subtype Field_Count_Type is Natural range 0 .. Max_Object_Fields;
   subtype Field_Index_Type is Positive range 1 .. Max_Object_Fields;

   type Field_Flags is array (Field_Index_Type) of Boolean;

   type Object_Tracker is record
      Field_Count : Field_Count_Type := 0;
      Required    : Field_Flags      := [others => False];
      Seen        : Field_Flags      := [others => False];
   end record;

   procedure Init_Tracker
     (Tracker     : out Object_Tracker;
      Field_Count : Field_Count_Type;
      Required    : Field_Flags := [others => False])
     with Post => Tracker.Field_Count = Field_Count
                  and then Tracker.Required = Required
                  and then (for all I in Field_Index_Type =>
                              not Tracker.Seen (I));

   function Field_Was_Seen
     (Tracker   : Object_Tracker;
      Field_Idx : Field_Index_Type) return Boolean
   is (Tracker.Seen (Field_Idx));

   function All_Required_Seen (Tracker : Object_Tracker) return Boolean is
     (for all I in 1 .. Tracker.Field_Count =>
        (if Tracker.Required (I) then Tracker.Seen (I)));

   --  Flat optional scalar wrappers avoiding heap allocations/discriminants.
   type Optional_Bool is record
      Is_Present : Boolean := False;
      Value      : Boolean := False;
   end record;

   type Optional_Int64 is record
      Is_Present : Boolean               := False;
      Value      : Interfaces.Integer_64 := 0;
   end record;

   type Optional_UInt64 is record
      Is_Present : Boolean                := False;
      Value      : Interfaces.Unsigned_64 := 0;
   end record;

   type Optional_Float64 is record
      Is_Present : Boolean                  := False;
      Value      : Interfaces.IEEE_Float_64 := 0.0;
   end record;

   function Absent_Bool return Optional_Bool is
     ((Is_Present => False, Value => False));

   function Some_Bool (V : Boolean) return Optional_Bool is
     ((Is_Present => True, Value => V));

   function Absent_Int64 return Optional_Int64 is
     ((Is_Present => False, Value => 0));

   function Some_Int64 (V : Interfaces.Integer_64) return Optional_Int64 is
     ((Is_Present => True, Value => V));

   function Absent_UInt64 return Optional_UInt64 is
     ((Is_Present => False, Value => 0));

   function Some_UInt64 (V : Interfaces.Unsigned_64) return Optional_UInt64 is
     ((Is_Present => True, Value => V));

   function Absent_Float64 return Optional_Float64 is
     ((Is_Present => False, Value => 0.0));

   function Some_Float64
     (V : Interfaces.IEEE_Float_64) return Optional_Float64
   is ((Is_Present => True, Value => V));

end JSON_Binder.Types;
