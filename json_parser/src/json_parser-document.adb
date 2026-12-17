--  Implementation of self-contained bounded-arena JSON DOM.

with JSON_Parser.Strings; use JSON_Parser.Strings;
with JSON_Parser.Numbers; use JSON_Parser.Numbers;
with JSON_Parser.Reader;  use JSON_Parser.Reader;

package body JSON_Parser.Document
  with SPARK_Mode => On
is

   function Pool_Equals
     (Doc      : Document;
      Span     : Byte_Span;
      Expected : Octet_Array) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Pool_Span_Valid (Span, Doc.Pool_Used);

   function Pool_Equals
     (Doc      : Document;
      Span     : Byte_Span;
      Expected : Octet_Array) return Boolean
   is
   begin
      if Span.Length /= Expected'Length then
         return False;
      end if;

      if Span.Length = 0 then
         return True;
      end if;

      for I in 0 .. Span.Length - 1 loop
         if Doc.Pool (Span.First + I) /= Expected (Expected'First + I) then
            return False;
         end if;
      end loop;

      return True;
   end Pool_Equals;

   function Spans_Equal_In_Pool
     (Doc    : Document;
      Span_A : Byte_Span;
      Span_B : Byte_Span) return Boolean
     with Pre => Document_Valid (Doc)
                 and then Pool_Span_Valid (Span_A, Doc.Pool_Used)
                 and then Pool_Span_Valid (Span_B, Doc.Pool_Used);

   function Spans_Equal_In_Pool
     (Doc    : Document;
      Span_A : Byte_Span;
      Span_B : Byte_Span) return Boolean
   is
   begin
      if Span_A.Length /= Span_B.Length then
         return False;
      end if;

      if Span_A.Length = 0 then
         return True;
      end if;

      for I in 0 .. Span_A.Length - 1 loop
         if Doc.Pool (Span_A.First + I) /= Doc.Pool (Span_B.First + I) then
            return False;
         end if;
      end loop;

      return True;
   end Spans_Equal_In_Pool;

   procedure Copy_Pool_Span
     (Doc     : Document;
      Span    : Byte_Span;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then Pool_Span_Valid (Span, Doc.Pool_Used)
                  and then Output'Length <= Max_Input_Length,
          Post => (if Is_OK (Status) then
                     Written = Span.Length and then Written <= Output'Length
                   else
                     Written = 0);

   procedure Copy_Pool_Span
     (Doc     : Document;
      Span    : Byte_Span;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
   is
   begin
      Output  := [others => 0];
      Written := 0;

      if Span.Length = 0 then
         Status := Status_OK;
         return;
      end if;

      if Output'Length < Span.Length then
         Status := Make_Error (Error_Buffer_Too_Small, 0);
         return;
      end if;

      Output (Output'First .. Output'First + (Span.Length - 1)) :=
        Doc.Pool (Span.First .. Span.First + (Span.Length - 1));
      Written := Span.Length;
      Status  := Status_OK;
   end Copy_Pool_Span;

   procedure Append_Pool_Raw
     (Doc        : in out Document;
      Source     : Octet_Array;
      Src_Span   : Byte_Span;
      Err_Offset : Byte_Count;
      Out_Span   : out Byte_Span;
      Status     : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Span_In_Bounds (Src_Span, Source),
          Post => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Doc.Count = Doc.Count'Old
                  and then Doc.Pool_Used >= Doc.Pool_Used'Old
                  and then
                    (if Is_OK (Status) then
                       Pool_Span_Valid (Out_Span, Doc.Pool_Used)
                       and then Out_Span.Length = Src_Span.Length
                     else
                       Out_Span = (First => 1, Length => 0));

   procedure Append_Pool_Raw
     (Doc        : in out Document;
      Source     : Octet_Array;
      Src_Span   : Byte_Span;
      Err_Offset : Byte_Count;
      Out_Span   : out Byte_Span;
      Status     : out Parse_Status)
   is
      Start_Pos : Byte_Index;
   begin
      Out_Span := (First => 1, Length => 0);

      if Src_Span.Length = 0 then
         Status := Status_OK;
         return;
      end if;

      if Doc.Max_Pool_Bytes - Doc.Pool_Used < Src_Span.Length then
         Status := Make_Error (Error_String_Capacity_Exceeded, Err_Offset);
         return;
      end if;

      Start_Pos := Doc.Pool_Used + 1;
      Doc.Pool (Start_Pos .. Start_Pos + (Src_Span.Length - 1)) :=
        Source (Src_Span.First .. Src_Span.First + (Src_Span.Length - 1));
      Doc.Pool_Used := Doc.Pool_Used + Src_Span.Length;
      Out_Span      := (First => Start_Pos, Length => Src_Span.Length);
      Status        := Status_OK;
   end Append_Pool_Raw;

   procedure Append_Pool_String
     (Doc         : in out Document;
      Input       : Octet_Array;
      Raw_Span    : Byte_Span;
      Decoded_Len : Byte_Count;
      Has_Escapes : Boolean;
      Err_Offset  : Byte_Count;
      Out_Span    : out Byte_Span;
      Status      : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Span_In_Bounds (Raw_Span, Input)
                  and then Decoded_Len <= Raw_Span.Length,
          Post => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Doc.Count = Doc.Count'Old
                  and then Doc.Pool_Used >= Doc.Pool_Used'Old
                  and then
                    (if Is_OK (Status) then
                       Pool_Span_Valid (Out_Span, Doc.Pool_Used)
                     else
                       Out_Span = (First => 1, Length => 0));

   procedure Append_Pool_String
     (Doc         : in out Document;
      Input       : Octet_Array;
      Raw_Span    : Byte_Span;
      Decoded_Len : Byte_Count;
      Has_Escapes : Boolean;
      Err_Offset  : Byte_Count;
      Out_Span    : out Byte_Span;
      Status      : out Parse_Status)
   is
      Start_Pos : Byte_Index;
      Written   : Byte_Count;
      Sub_Stat  : Parse_Status;
   begin
      Out_Span := (First => 1, Length => 0);

      if Decoded_Len = 0 then
         Status := Status_OK;
         return;
      end if;

      if Doc.Max_Pool_Bytes - Doc.Pool_Used < Decoded_Len then
         Status := Make_Error (Error_String_Capacity_Exceeded, Err_Offset);
         return;
      end if;

      Start_Pos := Doc.Pool_Used + 1;

      if not Has_Escapes and then Decoded_Len = Raw_Span.Length then
         Doc.Pool (Start_Pos .. Start_Pos + (Raw_Span.Length - 1)) :=
           Input (Raw_Span.First .. Raw_Span.First + (Raw_Span.Length - 1));
         Doc.Pool_Used := Doc.Pool_Used + Decoded_Len;
         Out_Span      := (First => Start_Pos, Length => Decoded_Len);
         Status        := Status_OK;
         return;
      end if;

      Unescape_String
        (Data       => Input,
         Inner_Span => Raw_Span,
         Output     => Doc.Pool (Start_Pos .. Start_Pos + (Decoded_Len - 1)),
         Written    => Written,
         Status     => Sub_Stat);
      if not Is_OK (Sub_Stat) then
         Status := Sub_Stat;
         return;
      end if;

      Doc.Pool_Used := Doc.Pool_Used + Written;
      Out_Span      := (First => Start_Pos, Length => Written);
      Status        := Status_OK;
   end Append_Pool_String;

   procedure Append_Node
     (Doc        : in out Document;
      New_Node   : Node_Record;
      Parent_Idx : Node_Index;
      Last_Child : Node_Index;
      Err_Offset : Byte_Count;
      New_Idx    : out Node_Index;
      Status     : out Parse_Status)
     with Pre  => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Pool_Span_Valid (New_Node.Data_Span, Doc.Pool_Used)
                  and then Pool_Span_Valid (New_Node.Key_Span, Doc.Pool_Used)
                  and then New_Node.First_Child = No_Node
                  and then New_Node.Next_Sibling = No_Node
                  and then New_Node.Child_Count = 0
                  and then Parent_Idx <= Doc.Count
                  and then Last_Child <= Doc.Count
                  and then
                    (if Parent_Idx = No_Node then Last_Child = No_Node)
                  and then New_Node.Parent = Parent_Idx,
          Post => Document_Valid (Doc)
                  and then not Doc.Parsed
                  and then Doc.Pool_Used = Doc.Pool_Used'Old
                  and then
                    (if Is_OK (Status) then
                       Doc.Count = Doc.Count'Old + 1
                       and then New_Idx = Doc.Count
                     else
                       Doc.Count = Doc.Count'Old
                       and then New_Idx = No_Node);

   procedure Append_Node
     (Doc        : in out Document;
      New_Node   : Node_Record;
      Parent_Idx : Node_Index;
      Last_Child : Node_Index;
      Err_Offset : Byte_Count;
      New_Idx    : out Node_Index;
      Status     : out Parse_Status)
   is
      Idx : Valid_Node_Index;
   begin
      if Doc.Count = Doc.Max_Nodes then
         New_Idx := No_Node;
         Status  := Make_Error (Error_Node_Capacity_Exceeded, Err_Offset);
         return;
      end if;

      Idx := Doc.Count + 1;
      Doc.Count       := Idx;
      Doc.Nodes (Idx) := New_Node;

      if Parent_Idx /= No_Node then
         Doc.Nodes (Parent_Idx).Child_Count :=
           Doc.Nodes (Parent_Idx).Child_Count + 1;
         if Last_Child = No_Node then
            if Doc.Nodes (Parent_Idx).First_Child = No_Node then
               Doc.Nodes (Parent_Idx).First_Child := Idx;
            end if;
         else
            Doc.Nodes (Last_Child).Next_Sibling := Idx;
         end if;
      end if;

      New_Idx := Idx;
      Status  := Status_OK;
   end Append_Node;

   type Frame_Record is record
      Parent_Idx : Node_Index := No_Node;
      Last_Child : Node_Index := No_Node;
   end record;

   type Frame_Array is array (1 .. Max_Allowed_Depth) of Frame_Record;

   procedure Parse
     (Input   : Octet_Array;
      Doc     : out Document;
      Status  : out Parse_Status;
      Options : Parse_Options := Default_Options)
   is
      State            : Reader_State;
      Ev               : Token_Event;
      Ev_Stat          : Parse_Status;
      Sub_Stat         : Parse_Status;
      Stack            : Frame_Array :=
        [others => (Parent_Idx => No_Node, Last_Child => No_Node)];
      Stack_Depth      : Nesting_Depth := 0;
      Pending_Has_Key  : Boolean := False;
      Pending_Key_Span : Byte_Span := (First => 1, Length => 0);
      Val_Span         : Byte_Span;
      Cur_Parent       : Node_Index;
      Cur_Last         : Node_Index;
      New_Idx          : Node_Index;
      New_Node         : Node_Record;
      Node_Kind        : Value_Kind;
      Node_Key_Span    : Byte_Span;
      Err_Off          : Byte_Count;
   begin
      Doc.Parsed    := False;
      Doc.Count     := 0;
      Doc.Pool_Used := 0;
      Doc.Nodes     := [others => Default_Node];
      Doc.Pool      := [others => 0];

      Initialize (State, Input, Options);

      loop
         pragma Loop_Invariant (Reader_Valid (State, Input));
         pragma Loop_Invariant
           (State.Phase not in State_Finished | State_Failed);
         pragma Loop_Invariant (Document_Valid (Doc));
         pragma Loop_Invariant (not Doc.Parsed);
         pragma Loop_Invariant (Stack_Depth = State.Depth);
         pragma Loop_Invariant
           (Pool_Span_Valid (Pending_Key_Span, Doc.Pool_Used));
         pragma Loop_Invariant
           (for all K in 1 .. Stack_Depth =>
              Stack (K).Parent_Idx in 1 .. Doc.Count
              and then Stack (K).Last_Child <= Doc.Count);
         pragma Loop_Variant (Increases => State.Pos);

         Next_Event (Input, State, Ev, Ev_Stat);
         if not Is_OK (Ev_Stat) then
            Status := Ev_Stat;
            return;
         end if;

         Err_Off :=
           (if Input'Length = 0 then 0 else State.Pos - Input'First);

         case Ev.Kind is
            when Event_End_Of_Document =>
               if Doc.Count = 0 then
                  Status := Make_Error (Error_Empty_Input, 0);
                  return;
               end if;
               Doc.Parsed := True;
               Status     := Status_OK;
               return;

            when Event_Object_Key =>
               Append_Pool_String
                 (Doc         => Doc,
                  Input       => Input,
                  Raw_Span    => Ev.Span,
                  Decoded_Len => Ev.Decoded_Length,
                  Has_Escapes => Ev.Has_Escapes,
                  Err_Offset  => Err_Off,
                  Out_Span    => Pending_Key_Span,
                  Status      => Sub_Stat);
               if not Is_OK (Sub_Stat) then
                  Status := Sub_Stat;
                  return;
               end if;
               Pending_Has_Key := True;

            when Event_End_Object | Event_End_Array =>
               Stack_Depth := Stack_Depth - 1;

            when Event_Null
               | Event_Bool
               | Event_Number
               | Event_String
               | Event_Start_Object
               | Event_Start_Array =>
               Val_Span := (First => 1, Length => 0);

               if Ev.Kind = Event_String then
                  Append_Pool_String
                    (Doc         => Doc,
                     Input       => Input,
                     Raw_Span    => Ev.Span,
                     Decoded_Len => Ev.Decoded_Length,
                     Has_Escapes => Ev.Has_Escapes,
                     Err_Offset  => Err_Off,
                     Out_Span    => Val_Span,
                     Status      => Sub_Stat);
                  if not Is_OK (Sub_Stat) then
                     Status := Sub_Stat;
                     return;
                  end if;
               elsif Ev.Kind = Event_Number then
                  Append_Pool_Raw
                    (Doc        => Doc,
                     Source     => Input,
                     Src_Span   => Ev.Span,
                     Err_Offset => Err_Off,
                     Out_Span   => Val_Span,
                     Status     => Sub_Stat);
                  if not Is_OK (Sub_Stat) then
                     Status := Sub_Stat;
                     return;
                  end if;
               end if;

               if Stack_Depth = 0 then
                  Cur_Parent := No_Node;
                  Cur_Last   := No_Node;
               else
                  Cur_Parent := Stack (Stack_Depth).Parent_Idx;
                  Cur_Last   := Stack (Stack_Depth).Last_Child;
               end if;

               case Ev.Kind is
                  when Event_Null =>
                     Node_Kind := Kind_Null;
                  when Event_Bool =>
                     Node_Kind := Kind_Bool;
                  when Event_Number =>
                     Node_Kind := Kind_Number;
                  when Event_String =>
                     Node_Kind := Kind_String;
                  when Event_Start_Array =>
                     Node_Kind := Kind_Array;
                  when Event_Start_Object =>
                     Node_Kind := Kind_Object;
                  when others =>
                     Node_Kind := Kind_Null;
               end case;

               if Pending_Has_Key then
                  Node_Key_Span := Pending_Key_Span;
               else
                  Node_Key_Span := (First => 1, Length => 0);
               end if;

               New_Node :=
                 (Kind         => Node_Kind,
                  Bool_Val     => Ev.Bool_Value,
                  Num_Flags    => Ev.Num_Flags,
                  Data_Span    => Val_Span,
                  Has_Key      => Pending_Has_Key,
                  Key_Span     => Node_Key_Span,
                  Parent       => Cur_Parent,
                  First_Child  => No_Node,
                  Next_Sibling => No_Node,
                  Child_Count  => 0);

               Append_Node
                 (Doc        => Doc,
                  New_Node   => New_Node,
                  Parent_Idx => Cur_Parent,
                  Last_Child => Cur_Last,
                  Err_Offset => Err_Off,
                  New_Idx    => New_Idx,
                  Status     => Sub_Stat);
               if not Is_OK (Sub_Stat) then
                  Status := Sub_Stat;
                  return;
               end if;

               Pending_Has_Key  := False;
               Pending_Key_Span := (First => 1, Length => 0);

               if Stack_Depth >= 1 then
                  Stack (Stack_Depth).Last_Child := New_Idx;
               end if;

               if Ev.Kind in Event_Start_Object | Event_Start_Array then
                  Stack_Depth         := Stack_Depth + 1;
                  Stack (Stack_Depth) :=
                    (Parent_Idx => New_Idx, Last_Child => No_Node);
               end if;

            when Event_None =>
               Status := Make_Error (Error_Unexpected_Token, Err_Off);
               return;
         end case;
      end loop;
   end Parse;

   function Array_Element
     (Doc      : Document;
      Arr_Idx  : Valid_Node_Index;
      Position : Natural) return Node_Index
   is
      Cur : Node_Index := Doc.Nodes (Arr_Idx).First_Child;
      Pos : Natural    := 0;
   begin
      while Cur /= No_Node loop
         pragma Loop_Invariant (Cur in Arr_Idx + 1 .. Doc.Count);
         pragma Loop_Invariant (Pos <= Position);
         pragma Loop_Variant (Increases => Cur);

         if Pos = Position then
            return Cur;
         end if;

         Pos := Pos + 1;
         Cur := Doc.Nodes (Cur).Next_Sibling;
      end loop;

      return No_Node;
   end Array_Element;

   function Key_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : Octet_Array) return Boolean
   is
   begin
      return Pool_Equals (Doc, Doc.Nodes (Idx).Key_Span, Expected);
   end Key_Equals;

   function Key_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : String) return Boolean
   is
      Exp_Octets : constant Octet_Array := From_String (Expected);
   begin
      return Pool_Equals (Doc, Doc.Nodes (Idx).Key_Span, Exp_Octets);
   end Key_Equals;

   procedure Copy_Key
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
   is
   begin
      Copy_Pool_Span
        (Doc, Doc.Nodes (Idx).Key_Span, Output, Written, Status);
   end Copy_Key;

   function Find_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : Octet_Array) return Node_Index
   is
      Cur   : Node_Index := Doc.Nodes (Obj_Idx).First_Child;
      Match : Node_Index := No_Node;
   begin
      while Cur /= No_Node loop
         pragma Loop_Invariant (Cur in Obj_Idx + 1 .. Doc.Count);
         pragma Loop_Invariant
           (Match = No_Node or else Match in Obj_Idx + 1 .. Doc.Count);
         pragma Loop_Variant (Increases => Cur);

         if Doc.Nodes (Cur).Has_Key
           and then Pool_Equals (Doc, Doc.Nodes (Cur).Key_Span, Key)
         then
            Match := Cur;
         end if;

         Cur := Doc.Nodes (Cur).Next_Sibling;
      end loop;

      return Match;
   end Find_Member;

   function Find_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : String) return Node_Index
   is
      Key_Octets : constant Octet_Array := From_String (Key);
   begin
      return Find_Member (Doc, Obj_Idx, Key_Octets);
   end Find_Member;

   function Find_First_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : Octet_Array) return Node_Index
   is
      Cur : Node_Index := Doc.Nodes (Obj_Idx).First_Child;
   begin
      while Cur /= No_Node loop
         pragma Loop_Invariant (Cur in Obj_Idx + 1 .. Doc.Count);
         pragma Loop_Variant (Increases => Cur);

         if Doc.Nodes (Cur).Has_Key
           and then Pool_Equals (Doc, Doc.Nodes (Cur).Key_Span, Key)
         then
            return Cur;
         end if;

         Cur := Doc.Nodes (Cur).Next_Sibling;
      end loop;

      return No_Node;
   end Find_First_Member;

   function Find_First_Member
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index;
      Key     : String) return Node_Index
   is
      Key_Octets : constant Octet_Array := From_String (Key);
   begin
      return Find_First_Member (Doc, Obj_Idx, Key_Octets);
   end Find_First_Member;

   function Has_Duplicate_Keys
     (Doc     : Document;
      Obj_Idx : Valid_Node_Index) return Boolean
   is
      A : Node_Index := Doc.Nodes (Obj_Idx).First_Child;
      B : Node_Index;
   begin
      while A /= No_Node loop
         pragma Loop_Invariant (A in Obj_Idx + 1 .. Doc.Count);
         pragma Loop_Variant (Increases => A);

         if Doc.Nodes (A).Has_Key then
            B := Doc.Nodes (A).Next_Sibling;
            while B /= No_Node loop
               pragma Loop_Invariant (B in A + 1 .. Doc.Count);
               pragma Loop_Variant (Increases => B);

               if Doc.Nodes (B).Has_Key
                 and then Spans_Equal_In_Pool
                   (Doc, Doc.Nodes (A).Key_Span, Doc.Nodes (B).Key_Span)
               then
                  return True;
               end if;
               B := Doc.Nodes (B).Next_Sibling;
            end loop;
         end if;

         A := Doc.Nodes (A).Next_Sibling;
      end loop;

      return False;
   end Has_Duplicate_Keys;

   function String_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : Octet_Array) return Boolean
   is
   begin
      return Pool_Equals (Doc, Doc.Nodes (Idx).Data_Span, Expected);
   end String_Equals;

   function String_Equals
     (Doc      : Document;
      Idx      : Valid_Node_Index;
      Expected : String) return Boolean
   is
      Exp_Octets : constant Octet_Array := From_String (Expected);
   begin
      return Pool_Equals (Doc, Doc.Nodes (Idx).Data_Span, Exp_Octets);
   end String_Equals;

   procedure Copy_String
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
   is
   begin
      Copy_Pool_Span
        (Doc, Doc.Nodes (Idx).Data_Span, Output, Written, Status);
   end Copy_String;

   procedure Copy_Raw_Number
     (Doc     : Document;
      Idx     : Valid_Node_Index;
      Output  : out Octet_Array;
      Written : out Byte_Count;
      Status  : out Parse_Status)
   is
   begin
      Copy_Pool_Span
        (Doc, Doc.Nodes (Idx).Data_Span, Output, Written, Status);
   end Copy_Raw_Number;

   procedure Get_Int64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.Integer_64;
      Status : out Parse_Status)
   is
   begin
      if Doc.Pool_Used = 0 then
         Value  := 0;
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Parse_Int64
        (Doc.Pool (1 .. Doc.Pool_Used),
         Doc.Nodes (Idx).Data_Span, Value, Status);
   end Get_Int64;

   procedure Get_UInt64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.Unsigned_64;
      Status : out Parse_Status)
   is
   begin
      if Doc.Pool_Used = 0 then
         Value  := 0;
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Parse_UInt64
        (Doc.Pool (1 .. Doc.Pool_Used),
         Doc.Nodes (Idx).Data_Span, Value, Status);
   end Get_UInt64;

   procedure Get_Float64
     (Doc    : Document;
      Idx    : Valid_Node_Index;
      Value  : out Interfaces.IEEE_Float_64;
      Status : out Parse_Status)
   is
   begin
      if Doc.Pool_Used = 0 then
         Value  := 0.0;
         Status := Make_Error (Error_Invalid_Number, 0);
         return;
      end if;

      Parse_Float64
        (Doc.Pool (1 .. Doc.Pool_Used),
         Doc.Nodes (Idx).Data_Span, Value, Status);
   end Get_Float64;

end JSON_Parser.Document;
