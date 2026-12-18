--  Statically bounded typed parameter binding and typed row column decoding
--  supporting PostgreSQL binary and text wire encodings with zero heap usage.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;
with PG_Data.Types; use PG_Data.Types;

package PG_Data.Values
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_16;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;

   subtype Param_Count is Natural range 0 .. Max_Params;
   subtype Param_Index is Positive range 1 .. Max_Params;
   subtype Param_Buf_Count is Natural range 0 .. Max_Param_Buffer;
   subtype Param_Buf_Index is Positive range 1 .. Max_Param_Buffer;

   subtype Param_OID_Array is OID_Array (Param_Index);
   subtype Param_Format_Array is Format_Code_Array (Param_Index);
   subtype Param_Span_Array is Nullable_Span_Array (Param_Index);
   subtype Param_Buffer is Octet_Array (Param_Buf_Index);

   type Param_List is record
      Count    : Param_Count        := 0;
      OIDs     : Param_OID_Array    := [others => OID_Unspecified];
      Formats  : Param_Format_Array := [others => Format_Binary];
      Values   : Param_Span_Array   :=
        [others => (Is_Null => True, Span => (First => 1, Length => 0))];
      Buf_Used : Param_Buf_Count    := 0;
      Buf      : Param_Buffer       := [others => 0];
   end record;

   function Is_Valid_Params (P : Param_List) return Boolean is
     (for all I in 1 .. P.Count =>
        P.Values (I).Is_Null
        or else P.Values (I).Span.Length = 0
        or else
          (P.Values (I).Span.First <= P.Buf_Used
           and then P.Values (I).Span.Length - 1 <=
                      P.Buf_Used - P.Values (I).Span.First));

   procedure Clear (Params : out Param_List)
     with Post => Params.Count = 0
                  and then Params.Buf_Used = 0
                  and then Is_Valid_Params (Params);

   procedure Bind_Null
     (Params   : in out Param_List;
      Type_OID : OID;
      Status   : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Bool
     (Params : in out Param_List;
      Value  : Boolean;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Int16
     (Params : in out Param_List;
      Value  : Int16;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Int32
     (Params : in out Param_List;
      Value  : Int32;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Int64
     (Params : in out Param_List;
      Value  : Int64;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_OID
     (Params : in out Param_List;
      Value  : OID;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Text
     (Params : in out Param_List;
      Value  : Octet_Array;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_String
     (Params : in out Param_List;
      Value  : String;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Ident
     (Params : in out Param_List;
      Value  : Bounded_Ident;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Bytea
     (Params : in out Param_List;
      Value  : Octet_Array;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_UUID
     (Params : in out Param_List;
      Value  : UUID_Bytes;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Timestamp
     (Params : in out Param_List;
      Micros : Int64;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Timestamptz
     (Params : in out Param_List;
      Micros : Int64;
      Status : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   procedure Bind_Numeric_Text
     (Params     : in out Param_List;
      Text_Value : Octet_Array;
      Status     : out Data_Status)
     with Pre  => Is_Valid_Params (Params),
          Post => Is_Valid_Params (Params)
                  and then
                    (if Status = Data_OK then
                       Params.Count = Params.Count'Old + 1
                     else
                       Params.Count = Params.Count'Old
                       and then Params.Buf_Used = Params.Buf_Used'Old);

   --  Column inspection and typed row decoding.
   function Is_Column_Null
     (Row : Row_View;
      Col : Column_Index) return Boolean
   is (if Col > Row.Column_Count then True else Row.Values (Col).Is_Null);

   procedure Read_Bool
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Boolean;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then not Value)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Int16
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int16;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Value = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Int32
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int32;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Value = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Int64
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Int64;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Value = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_OID
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out OID;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Value = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Bytes
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out Octet_Array;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => Len <= Dest'Length
                  and then (if Is_Null then Len = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Text
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Dest       : out String;
      Len        : out Natural;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => Len <= Dest'Length
                  and then (if Is_Null then Len = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_Ident
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out Bounded_Ident;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Value.Length = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

   procedure Read_UUID
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Value      : out UUID_Bytes;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if not Allow_Null and then Status = Data_OK then
                     not Is_Null);

   procedure Read_Timestamp
     (Row        : Row_View;
      Data       : Octet_Array;
      Col        : Column_Index;
      Allow_Null : Boolean;
      Micros     : out Int64;
      Is_Null    : out Boolean;
      Status     : out Data_Status)
     with Pre  => Row_Spans_In_Bounds (Row, Data),
          Post => (if Is_Null then Micros = 0)
                  and then (if not Allow_Null and then Status = Data_OK then
                              not Is_Null);

end PG_Data.Values;
