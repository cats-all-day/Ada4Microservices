--  Core bounded types, identifiers, status/outcome taxonomies, backend error
--  details, column metadata, and zero-copy row views for PG_Data.

with Interfaces;
with PG_Wire.Types;   use PG_Wire.Types;
with PG_Wire.Backend; use PG_Wire.Backend;

package PG_Data.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   --  Static bounds (zero heap allocations).
   Max_Ident_Length : constant := 63;    --  PostgreSQL NAMEDATALEN - 1
   Max_Columns      : constant := 32;
   Max_Params       : constant := 32;
   Max_Param_Buffer : constant := 4096;
   Max_SQL_Length   : constant := 4096;
   Max_Error_Text   : constant := 256;

   Empty_Octets : constant Octet_Array (1 .. 0) := [];

   subtype UUID_Bytes is Octet_Array (1 .. 16);

   subtype Ident_Length is Natural range 0 .. Max_Ident_Length;
   subtype Ident_Index is Positive range 1 .. Max_Ident_Length;
   subtype Ident_Buffer is Octet_Array (Ident_Index);

   type Bounded_Ident is record
      Length : Ident_Length := 0;
      Data   : Ident_Buffer := [others => 0];
   end record;

   Empty_Ident : constant Bounded_Ident :=
     (Length => 0,
      Data   => [others => 0]);

   function Is_Ident_Start_Byte (B : Octet) return Boolean is
     ((B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else B = Character'Pos ('_'));

   function Is_Ident_Body_Byte (B : Octet) return Boolean is
     (Is_Ident_Start_Byte (B)
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9')));

   function Is_Valid_Ident (Id : Bounded_Ident) return Boolean is
     (Id.Length >= 1
      and then Is_Ident_Start_Byte (Id.Data (1))
      and then
        (for all I in 2 .. Id.Length =>
           Is_Ident_Body_Byte (Id.Data (I))));

   function Ident_Equals (A, B : Bounded_Ident) return Boolean is
     (A.Length = B.Length
      and then
        (for all I in 1 .. A.Length => A.Data (I) = B.Data (I)));

   function Ident_Matches_Span
     (Id   : Bounded_Ident;
      Buf  : Octet_Array;
      Span : Byte_Span) return Boolean
   is
     (Span.Length = Id.Length
      and then
        (for all I in 0 .. Id.Length - 1 =>
           Buf (Span.First + I) = Id.Data (1 + I)))
     with Pre => Span_In_Bounds (Span, Buf);

   function Make_Ident (S : String) return Bounded_Ident
     with Pre  => S'Length <= Max_Ident_Length,
          Post => Make_Ident'Result.Length = S'Length
                  and then
                    (for all K in 0 .. S'Length - 1 =>
                       Make_Ident'Result.Data (1 + K) =
                         Octet (Character'Pos (S (S'First + K))));

   subtype SQL_Length is Natural range 0 .. Max_SQL_Length;
   subtype SQL_Index is Positive range 1 .. Max_SQL_Length;
   subtype SQL_Buffer is Octet_Array (SQL_Index);

   type Bounded_SQL is record
      Length : SQL_Length := 0;
      Data   : SQL_Buffer := [others => 0];
   end record;

   Empty_SQL : constant Bounded_SQL :=
     (Length => 0,
      Data   => [others => 0]);

   subtype Error_Text_Length is Natural range 0 .. Max_Error_Text;
   subtype Error_Text_Index is Positive range 1 .. Max_Error_Text;
   subtype Error_Text_Buffer is Octet_Array (Error_Text_Index);

   type Bounded_Error_Text is record
      Length : Error_Text_Length := 0;
      Data   : Error_Text_Buffer := [others => 0];
   end record;

   Empty_Error_Text : constant Bounded_Error_Text :=
     (Length => 0,
      Data   => [others => 0]);

   --  Detailed technical status for encoding, binding, and value decoding.
   type Data_Status is
     (Data_OK,
      Data_Buffer_Overflow,
      Data_Param_Limit_Exceeded,
      Data_Column_Limit_Exceeded,
      Data_Row_Limit_Exceeded,
      Data_Invalid_Identifier,
      Data_Invalid_Metadata,
      Data_Invalid_Page_Request,
      Data_Invalid_SQL,
      Data_Unexpected_Null,
      Data_Type_Mismatch,
      Data_Type_Decode_Error,
      Data_Column_Out_Of_Range,
      Data_Incomplete_Response,
      Data_Wire_Error,
      Data_Protocol_Error);

   --  High-level operation outcome separating domain, backend, buffer,
   --  decoding, and protocol failures.
   type Operation_Outcome is
     (Outcome_OK,
      Outcome_Not_Found,
      Outcome_Empty,
      Outcome_Too_Many_Rows,
      Outcome_Constraint_Error,
      Outcome_Backend_Error,
      Outcome_Buffer_Overflow,
      Outcome_Decode_Error,
      Outcome_Protocol_Error);

   type Constraint_Violation_Kind is
     (Constraint_None,
      Constraint_Unique,
      Constraint_Foreign_Key,
      Constraint_Not_Null,
      Constraint_Check,
      Constraint_Exclusion,
      Constraint_Other);

   subtype SQLSTATE_Code is String (1 .. 5);
   Empty_SQLSTATE : constant SQLSTATE_Code := "00000";

   type Backend_Error_Info is record
      Has_Error       : Boolean                   := False;
      SQLSTATE        : SQLSTATE_Code             := Empty_SQLSTATE;
      Constraint_Kind : Constraint_Violation_Kind := Constraint_None;
      Severity        : Bounded_Error_Text        := Empty_Error_Text;
      Message         : Bounded_Error_Text        := Empty_Error_Text;
      Detail          : Bounded_Error_Text        := Empty_Error_Text;
      Constraint_Name : Bounded_Ident             := Empty_Ident;
      Table_Name      : Bounded_Ident             := Empty_Ident;
      Column_Name     : Bounded_Ident             := Empty_Ident;
      Truncated       : Boolean                   := False;
   end record;

   function Empty_Backend_Error return Backend_Error_Info is
     ((Has_Error       => False,
       SQLSTATE        => Empty_SQLSTATE,
       Constraint_Kind => Constraint_None,
       Severity        => (Length => 0, Data => [others => 0]),
       Message         => (Length => 0, Data => [others => 0]),
       Detail          => (Length => 0, Data => [others => 0]),
       Constraint_Name => (Length => 0, Data => [others => 0]),
       Table_Name      => (Length => 0, Data => [others => 0]),
       Column_Name     => (Length => 0, Data => [others => 0]),
       Truncated       => False));

   function Classify_SQLSTATE
     (Code : SQLSTATE_Code) return Constraint_Violation_Kind;

   function Is_Constraint_Violation (Info : Backend_Error_Info) return Boolean
   is (Info.Has_Error and then Info.Constraint_Kind /= Constraint_None);

   function Is_Serialization_Failure
     (Info : Backend_Error_Info) return Boolean
   is (Info.Has_Error and then Info.SQLSTATE = "40001");

   function Is_Deadlock (Info : Backend_Error_Info) return Boolean is
     (Info.Has_Error and then Info.SQLSTATE = "40P01");

   function Tx_Status_Char (Tx : Transaction_Status) return Character is
     (case Tx is
        when Tx_Idle               => 'I',
        when Tx_In_Transaction     => 'T',
        when Tx_Failed_Transaction => 'E');

   procedure To_Ident
     (S      : String;
      Id     : out Bounded_Ident;
      Status : out Data_Status)
     with Post =>
       (if Status = Data_OK then
          Is_Valid_Ident (Id) and then Id.Length = S'Length
        else
          Id.Length = 0);

   procedure Copy_Span_To_Ident
     (Buf       : Octet_Array;
      Span      : Byte_Span;
      Id        : out Bounded_Ident;
      Truncated : out Boolean)
     with Pre  => Span_In_Bounds (Span, Buf),
          Post => Id.Length <= Max_Ident_Length
                  and then Truncated = (Span.Length > Max_Ident_Length);

   procedure Copy_Span_To_Error_Text
     (Buf       : Octet_Array;
      Span      : Byte_Span;
      Text      : out Bounded_Error_Text;
      Truncated : out Boolean)
     with Pre  => Span_In_Bounds (Span, Buf),
          Post => Text.Length <= Max_Error_Text
                  and then Truncated = (Span.Length > Max_Error_Text);

   procedure Populate_Backend_Error
     (Payload : Octet_Array;
      Fields  : Error_Notice_Fields;
      Info    : out Backend_Error_Info)
     with Pre  => All_Error_Spans_In_Bounds (Fields, Payload),
          Post => Info.Has_Error;

   --  Bounded column metadata and zero-copy row view.
   subtype Column_Count_Type is Natural range 0 .. Max_Columns;
   subtype Column_Index is Positive range 1 .. Max_Columns;

   type Column_Meta is record
      Name           : Bounded_Ident := Empty_Ident;
      Type_OID       : OID           := OID_Unspecified;
      Format         : Format_Code   := Format_Text;
      Name_Truncated : Boolean       := False;
   end record;

   function Empty_Column_Meta return Column_Meta is
     ((Name           => (Length => 0, Data => [others => 0]),
       Type_OID       => OID_Unspecified,
       Format         => Format_Text,
       Name_Truncated => False));

   type Column_Meta_Array is array (Column_Index) of Column_Meta;
   type Row_Value_Array is array (Column_Index) of Nullable_Span;

   type Row_View is record
      Column_Count : Column_Count_Type := 0;
      Has_Meta     : Boolean           := False;
      Meta         : Column_Meta_Array :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Values       : Row_Value_Array   :=
        [others => (Is_Null => True, Span => (First => 1, Length => 0))];
   end record;

   function Empty_Row_View return Row_View is
     ((Column_Count => 0,
       Has_Meta     => False,
       Meta         =>
         [others =>
            (Name           => (Length => 0, Data => [others => 0]),
             Type_OID       => OID_Unspecified,
             Format         => Format_Text,
             Name_Truncated => False)],
       Values       =>
         [others => (Is_Null => True, Span => (First => 1, Length => 0))]));

   function Row_Spans_In_Bounds
     (Row  : Row_View;
      Data : Octet_Array) return Boolean
   is (for all C in 1 .. Row.Column_Count =>
         Row.Values (C).Is_Null
         or else Span_In_Bounds (Row.Values (C).Span, Data));

end PG_Data.Types;
