--  Self-contained, bounded-arena, zero-heap RFC 8259 JSON DOM for
--  deserialization and random-access member/element queries.

with Interfaces;
with JSON_Parser.Types; use JSON_Parser.Types;

package JSON_Parser.Document
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   Max_Document_Nodes : constant := 2**20;

   subtype Node_Count is Natural range 0 .. Max_Document_Nodes;
   subtype Node_Index is Node_Count;
   No_Node : constant Node_Index := 0;
   subtype Valid_Node_Index is Node_Index range 1 .. Max_Document_Nodes;

   --  Flat DOM node record (no default discriminants).
   --  All spans index into the owning Document's internal Pool buffer.
   type Node_Record is record
      Kind         : Value_Kind   := Kind_Null;
      Bool_Val     : Boolean      := False;
      Num_Flags    : Number_Flags :=
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False);
      Data_Span    : Byte_Span    := (First => 1, Length => 0);
      Has_Key      : Boolean      := False;
      Key_Span     : Byte_Span    := (First => 1, Length => 0);
      Parent       : Node_Index   := No_Node;
      First_Child  : Node_Index   := No_Node;
      Next_Sibling : Node_Index   := No_Node;
      Child_Count  : Node_Count   := 0;
   end record;

   Default_Node : constant Node_Record :=
     (Kind         => Kind_Null,
      Bool_Val     => False,
      Num_Flags    =>
        (Has_Minus => False, Has_Fraction => False, Has_Exponent => False),
      Data_Span    => (First => 1, Length => 0),
      Has_Key      => False,
      Key_Span     => (First => 1, Length => 0),
      Parent       => No_Node,
      First_Child  => No_Node,
      Next_Sibling => No_Node,
      Child_Count  => 0);

   type Node_Array is array (Valid_Node_Index range <>) of Node_Record;

   --  Constrained bounded-arena DOM (no default discriminants).
   --  Pool holds unescaped UTF-8 strings/keys and raw validated ASCII numbers.
   type Document
     (Max_Nodes      : Valid_Node_Index;
      Max_Pool_Bytes : Byte_Count)
   is record
      Parsed    : Boolean    := False;
      Count     : Node_Count := 0;
      Pool_Used : Byte_Count := 0;
      Nodes     : Node_Array (1 .. Max_Nodes)      := [others => Default_Node];
      Pool      : Octet_Array (1 .. Max_Pool_Bytes) := [others => 0];
   end record;

   function Pool_Span_Valid
     (Span      : Byte_Span;
      Pool_Used : Byte_Count) return Boolean
   is (Span.Length = 0
       or else
         (Span.First <= Pool_Used
          and then Span.Length - 1 <= Pool_Used - Span.First));

   function Node_Links_Valid
     (N     : Node_Record;
      Idx   : Valid_Node_Index;
      Count : Node_Count;
      Used  : Byte_Count) return Boolean
   is (Pool_Span_Valid (N.Data_Span, Used)
       and then Pool_Span_Valid (N.Key_Span, Used)
       and then N.Parent < Idx
       and then
         (N.First_Child = No_Node
          or else (N.First_Child > Idx and then N.First_Child <= Count))
       and then
         (N.Next_Sibling = No_Node
          or else (N.Next_Sibling > Idx and then N.Next_Sibling <= Count))
       and then N.Child_Count <= Count);

   function Document_Valid (Doc : Document) return Boolean is
     (Doc.Count <= Doc.Max_Nodes
      and then Doc.Pool_Used <= Doc.Max_Pool_Bytes
      and then (if Doc.Parsed then Doc.Count >= 1)
      and then
        (for all I in 1 .. Doc.Count =>
           Node_Links_Valid (Doc.Nodes (I), I, Doc.Count, Doc.Pool_Used)));

   --  Parse an RFC 8259 JSON document into a self-contained Document arena.
   procedure Parse
     (Input   : Octet_Array;
      Doc     : out Document;
      Status  : out Parse_Status;
      Options : Parse_Options := Default_Options)
     with Post => Document_Valid (Doc)
                  and then (if Is_OK (Status) then Doc.Parsed
                            else not Doc.Parsed);

   function Root (Doc : Document) return Valid_Node_Index is (1)
     with Pre => Document_Valid (Doc) and then Doc.Parsed;

   function Kind
     (Doc : Document;
      Idx : Valid_Node_Index) return Value_Kind
   is (Doc.Nodes (Idx).Kind)
     with Pre => Document_Valid (Doc) and then Idx <= Doc.Count;

   function Child_Count
     (Doc : Document;
      Idx : Valid_Node_Index) return Node_Count
   is (Doc.Nodes (Idx).Child_Count)
     with Pre => Document_Valid (Doc) and then Idx <= Doc.Count;

   function First_Child
     (Doc : Document;
      Idx : Valid_Node_Index) return Node_Index
   is (Doc.Nodes (Idx).First_Child)
     with Pre  => Document_Valid (Doc) and then Idx <= Doc.Count,
          Post => First_Child'Result = No_Node
                  or else First_Child'Result in Idx + 1 .. Doc.Count;

   function Next_Sibling
     (Doc : Document;
      Idx : Valid_Node_Index) return Node_Index
   is (Doc.Nodes (Idx).Next_Sibling)
     with Pre  => Document_Valid (Doc) and then Idx <= Doc.Count,
          Post => Next_Sibling'Result = No_Node
                  or else Next_Sibling'Result in Idx + 1 .. Doc.Count;

   function Parent
     (Doc : Document;
      Idx : Valid_Node_Index) return Node_Index
   is (Doc.Nodes (Idx).Parent)
     with Pre  => Document_Valid (Doc) and then Idx <= Doc.Count,
          Post => Parent'Result < Idx;

   function Array_Element
     (Doc      : Document;
      Arr_Idx  : Valid_Node_Index;
      Position : Natural) return Node_Index
     with Pre  => Document_Valid (Doc)
                  and then Arr_Idx <= Doc.Count
                  and then Kind (Doc, Arr_Idx) = Kind_Array,
          Post => Array_Element'Result = No_Node
                  or else Array_Element'Result in Arr_Idx + 1 .. Doc.Count;

   function Has_Key
     (Doc : Document;
      Idx : Valid_Node_Index) return Boolean
   is (Doc.Nodes (Idx).Has_Key)
     with Pre => Document_Valid (Doc) and then Idx <= Doc.Count;

   function Key_Length
     (Doc : Document;
      Idx : Valid_Node_Index) return Byte_Count
   is (Doc.Nodes (Idx).Key_Span.Length)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Has_Key (Doc, Idx);

   function Key_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : Octet_Array) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Has_Key (Doc, Idx);

   function Key_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : String) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Has_Key (Doc, Idx)
                 and then Expected'Length <= Max_Input_Length;

   procedure Copy_Key
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then Idx <= Doc.Count
                  and then Has_Key (Doc, Idx)
                  and then Output'Length <= Max_Input_Length,
          Post => (if Is_OK (Status) then
                     Written = Key_Length (Doc, Idx)
                     and then Written <= Output'Length
                   else
                     Written = 0);

   --  RFC 8259 Section 4: Returns the last member whose unescaped key
   --  matches Key, or No_Node if absent.
   function Find_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : Octet_Array) return Node_Index
     with Pre  => Document_Valid (Doc)
                  and then Obj_Idx <= Doc.Count
                  and then Kind (Doc, Obj_Idx) = Kind_Object,
          Post => Find_Member'Result = No_Node
                  or else Find_Member'Result in Obj_Idx + 1 .. Doc.Count;

   function Find_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : String) return Node_Index
     with Pre  => Document_Valid (Doc)
                  and then Obj_Idx <= Doc.Count
                  and then Kind (Doc, Obj_Idx) = Kind_Object
                  and then Key'Length <= Max_Input_Length,
          Post => Find_Member'Result = No_Node
                  or else Find_Member'Result in Obj_Idx + 1 .. Doc.Count;

   --  Returns the first member matching Key, or No_Node if absent.
   function Find_First_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : Octet_Array) return Node_Index
     with Pre  => Document_Valid (Doc)
                  and then Obj_Idx <= Doc.Count
                  and then Kind (Doc, Obj_Idx) = Kind_Object,
          Post => Find_First_Member'Result = No_Node
                  or else Find_First_Member'Result in
                    Obj_Idx + 1 .. Doc.Count;

   function Find_First_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : String) return Node_Index
     with Pre  => Document_Valid (Doc)
                  and then Obj_Idx <= Doc.Count
                  and then Kind (Doc, Obj_Idx) = Kind_Object
                  and then Key'Length <= Max_Input_Length,
          Post => Find_First_Member'Result = No_Node
                  or else Find_First_Member'Result in
                    Obj_Idx + 1 .. Doc.Count;

   function Has_Duplicate_Keys
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Obj_Idx <= Doc.Count
                 and then Kind (Doc, Obj_Idx) = Kind_Object;

   function Get_Bool
     (Doc : Document;
      Idx : Valid_Node_Index) return Boolean
   is (Doc.Nodes (Idx).Bool_Val)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_Bool;

   function String_Length
     (Doc : Document;
      Idx : Valid_Node_Index) return Byte_Count
   is (Doc.Nodes (Idx).Data_Span.Length)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_String;

   function String_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : Octet_Array) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_String;

   function String_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : String) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_String
                 and then Expected'Length <= Max_Input_Length;

   procedure Copy_String
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then Idx <= Doc.Count
                  and then Kind (Doc, Idx) = Kind_String
                  and then Output'Length <= Max_Input_Length,
          Post => (if Is_OK (Status) then
                     Written = String_Length (Doc, Idx)
                     and then Written <= Output'Length
                   else
                     Written = 0);

   function Raw_Number_Length
     (Doc : Document;
      Idx : Valid_Node_Index) return Byte_Count
   is (Doc.Nodes (Idx).Data_Span.Length)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_Number;

   procedure Copy_Raw_Number
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then Idx <= Doc.Count
                  and then Kind (Doc, Idx) = Kind_Number
                  and then Output'Length <= Max_Input_Length,
          Post => (if Is_OK (Status) then
                     Written = Raw_Number_Length (Doc, Idx)
                     and then Written <= Output'Length
                   else
                     Written = 0);

   procedure Get_Int64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.Integer_64;
      Status : out Parse_Status)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_Number;

   procedure Get_UInt64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.Unsigned_64;
      Status : out Parse_Status)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_Number;

   procedure Get_Float64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Parse_Status)
     with Pre => Document_Valid (Doc)
                 and then Idx <= Doc.Count
                 and then Kind (Doc, Idx) = Kind_Number;

end JSON_Parser.Document;
