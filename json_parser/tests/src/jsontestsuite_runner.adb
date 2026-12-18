with Ada.Containers.Generic_Array_Sort;
with Ada.Directories;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Unchecked_Deallocation;
with Interfaces;
with JSON_Parser.Document;
with JSON_Parser.Numbers;
with JSON_Parser.Reader;
with JSON_Parser.Strings;
with JSON_Parser.Types;
with JSON_Parser.UTF8;

package body JSONTestSuite_Runner is
   use type Ada.Strings.Unbounded.Unbounded_String;
   use type Interfaces.IEEE_Float_64;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Unsigned_8;
   use JSON_Parser.Document;
   use JSON_Parser.Numbers;
   use JSON_Parser.Reader;
   use JSON_Parser.Strings;
   use JSON_Parser.Types;
   use JSON_Parser.UTF8;

   type Document_Access is access Document;
   procedure Free_Doc is new Ada.Unchecked_Deallocation
     (Document, Document_Access);

   type Name_Array is array (Positive range <>)
     of Ada.Strings.Unbounded.Unbounded_String;

   procedure Sort_Names is new Ada.Containers.Generic_Array_Sort
     (Index_Type   => Positive,
      Element_Type => Ada.Strings.Unbounded.Unbounded_String,
      Array_Type   => Name_Array);

   function US (S : String) return Ada.Strings.Unbounded.Unbounded_String
     renames Ada.Strings.Unbounded.To_Unbounded_String;

   function TS (U : Ada.Strings.Unbounded.Unbounded_String) return String
     renames Ada.Strings.Unbounded.To_String;

   procedure Check (Cond : Boolean; Msg : String);
   function Starts_With (S : String; Prefix : String) return Boolean;
   function Read_Binary_File (Path : String) return Octet_Array;
   function Error_Name (Err : Error_Kind) return String;
   function Expected_Impl_Accept (Name : String) return Boolean;
   function Expected_Transform_Accept (Name : String) return Boolean;
   procedure Exercise_UTF8_And_Types (Data : Octet_Array; Name : String);
   procedure Exercise_Raw_Entry_Points (Data : Octet_Array; Name : String);
   procedure Exercise_String_Token
     (Data  : Octet_Array;
      Event : Token_Event;
      Name  : String);
   procedure Exercise_Number_Token
     (Data  : Octet_Array;
      Event : Token_Event;
      Name  : String);
   procedure Verify_DOM_Node
     (Doc  : Document;
      Idx  : Valid_Node_Index;
      Name : String);
   procedure Exercise_DOM_Tree (Doc : Document; Name : String);
   procedure Run_One_File
     (Dir_Path : String;
      Name     : String;
      Doc      : Document_Access;
      Accepted : out Boolean;
      Err      : out Error_Kind);
   procedure Verify_Special_Cases (Doc : Document_Access);
   procedure Run_Directory
     (Dir_Path      : String;
      Is_Transform  : Boolean;
      Doc           : Document_Access;
      Total_Count   : out Natural;
      Y_Count       : out Natural;
      N_Count       : out Natural;
      I_Count       : out Natural;
      Accept_Count  : out Natural;
      Reject_Count  : out Natural);

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL [JSONTestSuite]: " & Msg);
         raise Program_Error with "JSONTestSuite check failed: " & Msg;
      end if;
   end Check;

   function Starts_With (S : String; Prefix : String) return Boolean is
   begin
      if S'Length < Prefix'Length then
         return False;
      end if;
      return S (S'First .. S'First + Prefix'Length - 1) = Prefix;
   end Starts_With;

   function Read_Binary_File (Path : String) return Octet_Array is
      File_Sz : constant Ada.Directories.File_Size :=
        Ada.Directories.Size (Path);
      Count   : constant Natural := Natural (File_Sz);
      Result  : Octet_Array (1 .. Count) := [others => 0];
      F       : Ada.Streams.Stream_IO.File_Type;
   begin
      Check (Count <= Max_Input_Length, "File size within Max_Input_Length");
      if Count = 0 then
         return Result;
      end if;

      Ada.Streams.Stream_IO.Open
        (File => F,
         Mode => Ada.Streams.Stream_IO.In_File,
         Name => Path);
      declare
         Raw  : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Count));
         Last : Ada.Streams.Stream_Element_Offset := 0;
      begin
         Ada.Streams.Stream_IO.Read (F, Raw, Last);
         Ada.Streams.Stream_IO.Close (F);
         Check (Natural (Last) = Count, "Read full binary file: " & Path);
         for I in 1 .. Count loop
            Result (I) :=
              Octet (Raw (Ada.Streams.Stream_Element_Offset (I)));
         end loop;
      exception
         when others =>
            if Ada.Streams.Stream_IO.Is_Open (F) then
               Ada.Streams.Stream_IO.Close (F);
            end if;
            raise;
      end;
      return Result;
   end Read_Binary_File;

   function Error_Name (Err : Error_Kind) return String is
   begin
      return Error_Kind'Image (Err);
   end Error_Name;

   function Expected_Impl_Accept (Name : String) return Boolean is
   begin
      return Starts_With (Name, "i_number_");
   end Expected_Impl_Accept;

   function Expected_Transform_Accept (Name : String) return Boolean is
   begin
      if Name = "string_1_escaped_invalid_codepoint.json"
        or else Name = "string_1_invalid_codepoint.json"
        or else Name = "string_2_escaped_invalid_codepoints.json"
        or else Name = "string_2_invalid_codepoints.json"
        or else Name = "string_3_escaped_invalid_codepoints.json"
        or else Name = "string_3_invalid_codepoints.json"
      then
         return False;
      end if;
      return True;
   end Expected_Transform_Accept;

   procedure Exercise_UTF8_And_Types (Data : Octet_Array; Name : String) is
      S_RT    : constant String := To_String (Data);
      Data_RT : constant Octet_Array := From_String (S_RT);
      Pos     : Cursor_Index;
      CP      : Code_Point;
      Seq_Len : UTF8_Byte_Len;
      Valid   : Boolean;
      Enc_Buf : Octet_Array (1 .. 4) := [others => 0];
      Written : UTF8_Byte_Len;
      Line    : Positive;
      Col     : Positive;
   begin
      Check (Data_RT = Data, Name & ": From_String/To_String round-trip");
      Compute_Line_Column (Data, 0, Line, Col);
      Check (Line = 1 and then Col = 1, Name & ": Line/Col at 0");
      Compute_Line_Column (Data, Data'Length, Line, Col);
      Check (Line <= Data'Length + 1 and then Col <= Data'Length + 1,
             Name & ": Line/Col at end");

      if Data'Length = 0 then
         Check (Is_Valid_UTF8 (Data), Name & ": empty UTF8 valid");
         return;
      end if;

      Pos := Data'First;
      while Pos <= Data'Last loop
         Decode_Code_Point (Data, Pos, CP, Seq_Len, Valid);
         if Valid then
            Check (Is_Scalar_Value (CP), Name & ": scalar value");
            Encode_Code_Point (CP, Enc_Buf, 1, Written);
            Check (Written = Seq_Len, Name & ": UTF8 len match");
            Check (Enc_Buf (1 .. Written) = Data (Pos .. Pos + Seq_Len - 1),
                   Name & ": UTF8 round-trip bytes");
            Pos := Pos + Seq_Len;
         else
            Pos := Pos + 1;
         end if;
      end loop;
   end Exercise_UTF8_And_Types;

   procedure Exercise_Raw_Entry_Points (Data : Octet_Array; Name : String) is
      Str_Info : String_Token_Info;
      Num_Info : Number_Token_Info;
      Next_Pos : Cursor_Index;
      Stat     : Parse_Status;
      Full_Sp  : Byte_Span;
      I_Val    : Interfaces.Integer_64;
      U_Val    : Interfaces.Unsigned_64;
      F_Val    : Interfaces.IEEE_Float_64;
   begin
      if Data'Length = 0 then
         return;
      end if;

      Scan_String (Data, Data'First, Str_Info, Next_Pos, Stat);
      if Is_OK (Stat) then
         Check (Span_In_Bounds (Str_Info.Inner_Span, Data),
                Name & ": raw Scan_String bounds");
      end if;

      Scan_Number (Data, Data'First, Num_Info, Next_Pos, Stat);
      if Is_OK (Stat) then
         Check (Span_In_Bounds (Num_Info.Span, Data),
                Name & ": raw Scan_Number bounds");
      end if;

      Full_Sp := (First => Data'First, Length => Data'Length);
      Parse_Int64 (Data, Full_Sp, I_Val, Stat);
      if Is_OK (Stat) then
         Check ((if Data (Data'First) = 16#2D# then I_Val <= 0
                 else I_Val >= 0),
                Name & ": raw Parse_Int64 sign");
      end if;
      Parse_UInt64 (Data, Full_Sp, U_Val, Stat);
      if Is_OK (Stat) and then U_Val > 0 then
         Check (Data (Data'First) /= 16#30#,
                Name & ": raw Parse_UInt64 no leading zero");
      end if;
      Parse_Float64 (Data, Full_Sp, F_Val, Stat);
      if Is_OK (Stat) then
         Check (F_Val'Valid, Name & ": raw Parse_Float64 finite");
      end if;
   end Exercise_Raw_Entry_Points;

   procedure Exercise_String_Token
     (Data  : Octet_Array;
      Event : Token_Event;
      Name  : String)
   is
      Info     : String_Token_Info;
      Next_Pos : Cursor_Index;
      Stat     : Parse_Status;
      Buf      : Octet_Array (1 .. Event.Decoded_Length) := [others => 0];
      Written  : Byte_Count;
   begin
      Check (Event.Span.First >= Data'First + 1,
             Name & ": string token opening quote offset");
      Scan_String (Data, Event.Span.First - 1, Info, Next_Pos, Stat);
      Check (Is_OK (Stat), Name & ": direct Scan_String OK");
      Check (Info.Inner_Span = Event.Span, Name & ": Scan_String span");
      Check (Info.Has_Escapes = Event.Has_Escapes,
             Name & ": Scan_String Has_Escapes");
      Check (Info.Decoded_Length = Event.Decoded_Length,
             Name & ": Scan_String Decoded_Length");

      Unescape_String (Data, Event.Span, Buf, Written, Stat);
      Check (Is_OK (Stat) and then Written = Event.Decoded_Length,
             Name & ": Unescape_String exact length");
      Check (Is_Valid_UTF8 (Buf (1 .. Written)),
             Name & ": unescaped UTF-8 valid");
      Check (String_Equals_UTF8 (Data, Event.Span, Buf (1 .. Written)),
             Name & ": String_Equals_UTF8");
      Check (String_Equals (Data, Event.Span, To_String (Buf (1 .. Written))),
             Name & ": String_Equals");
      Check (Strings_Equal (Data, Event.Span, Data, Event.Span),
             Name & ": Strings_Equal reflexive");
   end Exercise_String_Token;

   procedure Exercise_Number_Token
     (Data  : Octet_Array;
      Event : Token_Event;
      Name  : String)
   is
      Info     : Number_Token_Info;
      Next_Pos : Cursor_Index;
      Stat     : Parse_Status;
      I_Val    : Interfaces.Integer_64;
      U_Val    : Interfaces.Unsigned_64;
      F_Val    : Interfaces.IEEE_Float_64;
   begin
      Scan_Number (Data, Event.Span.First, Info, Next_Pos, Stat);
      Check (Is_OK (Stat), Name & ": direct Scan_Number OK");
      Check (Info.Span = Event.Span, Name & ": Scan_Number span");
      Check (Info.Flags = Event.Num_Flags, Name & ": Scan_Number flags");

      Parse_Int64 (Data, Event.Span, I_Val, Stat);
      Check (Stat.Error in No_Error
             | Error_Type_Mismatch
             | Error_Number_Out_Of_Range,
             Name & ": Parse_Int64 status");
      if Is_OK (Stat) then
         Check (Is_Pure_Integer (Event.Num_Flags),
                Name & ": Int64 pure integer");
         Check ((if Event.Num_Flags.Has_Minus then I_Val <= 0
                 else I_Val >= 0),
                Name & ": Int64 sign");
      end if;

      Parse_UInt64 (Data, Event.Span, U_Val, Stat);
      Check (Stat.Error in No_Error
             | Error_Type_Mismatch
             | Error_Number_Out_Of_Range,
             Name & ": Parse_UInt64 status");
      if Is_OK (Stat) then
         Check (Is_Pure_Integer (Event.Num_Flags)
                and then not Event.Num_Flags.Has_Minus,
                Name & ": UInt64 non-negative pure integer");
         Check ((if U_Val > 0 then Data (Event.Span.First) /= 16#30#
                 else True),
                Name & ": UInt64 no leading zero");
      end if;

      Parse_Float64 (Data, Event.Span, F_Val, Stat);
      Check (Stat.Error in No_Error | Error_Number_Out_Of_Range,
             Name & ": Parse_Float64 status");
      if Is_OK (Stat) then
         Check (F_Val'Valid, Name & ": Float64 finite");
      end if;
   end Exercise_Number_Token;

   procedure Verify_DOM_Node
     (Doc  : Document;
      Idx  : Valid_Node_Index;
      Name : String)
   is
      K       : constant Value_Kind := Kind (Doc, Idx);
      Counted : Node_Count := 0;
      Child   : Node_Index := First_Child (Doc, Idx);
      Pos     : Natural := 0;
   begin
      case K is
         when Kind_Null =>
            Check (Child_Count (Doc, Idx) = 0, Name & ": null no children");

         when Kind_Bool =>
            declare
               B : constant Boolean := Get_Bool (Doc, Idx);
            begin
               Check (B or else not B, Name & ": Get_Bool");
            end;

         when Kind_String =>
            declare
               Len     : constant Byte_Count := String_Length (Doc, Idx);
               Buf     : Octet_Array (1 .. Len) := [others => 0];
               Written : Byte_Count;
               Stat    : Parse_Status;
            begin
               Copy_String (Doc, Idx, Buf, Written, Stat);
               Check (Is_OK (Stat) and then Written = Len,
                      Name & ": Copy_String");
               Check (Is_Valid_UTF8 (Buf), Name & ": DOM string UTF-8");
               Check (String_Equals (Doc, Idx, Buf),
                      Name & ": DOM String_Equals Octet_Array");
               Check (String_Equals (Doc, Idx, To_String (Buf)),
                      Name & ": DOM String_Equals String");
            end;

         when Kind_Number =>
            declare
               Len     : constant Byte_Count := Raw_Number_Length (Doc, Idx);
               Buf     : Octet_Array (1 .. Len) := [others => 0];
               Written : Byte_Count;
               Stat    : Parse_Status;
               I1, I2  : Interfaces.Integer_64;
               U1, U2  : Interfaces.Unsigned_64;
               F1, F2  : Interfaces.IEEE_Float_64;
               S1, S2  : Parse_Status;
               Sp      : Byte_Span;
            begin
               Check (Len >= 1, Name & ": DOM number non-empty");
               Copy_Raw_Number (Doc, Idx, Buf, Written, Stat);
               Check (Is_OK (Stat) and then Written = Len,
                      Name & ": Copy_Raw_Number");
               Sp := (First => 1, Length => Len);

               Get_Int64 (Doc, Idx, I1, S1);
               Parse_Int64 (Buf, Sp, I2, S2);
               Check (S1.Error = S2.Error
                      and then (not Is_OK (S1) or else I1 = I2),
                      Name & ": DOM Get_Int64 matches Parse_Int64");

               Get_UInt64 (Doc, Idx, U1, S1);
               Parse_UInt64 (Buf, Sp, U2, S2);
               Check (S1.Error = S2.Error
                      and then (not Is_OK (S1) or else U1 = U2),
                      Name & ": DOM Get_UInt64 matches Parse_UInt64");

               Get_Float64 (Doc, Idx, F1, S1);
               Parse_Float64 (Buf, Sp, F2, S2);
               Check (S1.Error = S2.Error
                      and then (not Is_OK (S1) or else F1 = F2),
                      Name & ": DOM Get_Float64 matches Parse_Float64");
            end;

         when Kind_Array | Kind_Object =>
            declare
               Dup_Check : Boolean := False;
            begin
               if K = Kind_Object then
                  Dup_Check := Has_Duplicate_Keys (Doc, Idx);
                  Check (Dup_Check or else not Dup_Check,
                         Name & ": Has_Duplicate_Keys");
               end if;

               while Child /= No_Node loop
                  Check (Parent (Doc, Child) = Idx,
                         Name & ": child Parent link");
                  if K = Kind_Array then
                     Check (not Has_Key (Doc, Child),
                            Name & ": array element has no key");
                     Check (Array_Element (Doc, Idx, Pos) = Child,
                            Name & ": Array_Element match");
                     Pos := Pos + 1;
                  else
                     Check (Has_Key (Doc, Child),
                            Name & ": object member has key");
                     declare
                        KL      : constant Byte_Count :=
                          Key_Length (Doc, Child);
                        KBuf    : Octet_Array (1 .. KL) := [others => 0];
                        Written : Byte_Count;
                        Stat    : Parse_Status;
                        F1, F2  : Node_Index;
                     begin
                        Copy_Key (Doc, Child, KBuf, Written, Stat);
                        Check (Is_OK (Stat) and then Written = KL,
                               Name & ": Copy_Key");
                        Check (Is_Valid_UTF8 (KBuf), Name & ": DOM key UTF-8");
                        Check (Key_Equals (Doc, Child, KBuf),
                               Name & ": Key_Equals Octet_Array");
                        Check (Key_Equals (Doc, Child, To_String (KBuf)),
                               Name & ": Key_Equals String");
                        F1 := Find_Member (Doc, Idx, KBuf);
                        F2 := Find_Member (Doc, Idx, To_String (KBuf));
                        Check (F1 /= No_Node and then F1 = F2,
                               Name & ": Find_Member overloads");
                        Check (Key_Equals (Doc, F1, KBuf),
                               Name & ": Find_Member key match");
                        F1 := Find_First_Member (Doc, Idx, KBuf);
                        F2 := Find_First_Member (Doc, Idx, To_String (KBuf));
                        Check (F1 /= No_Node and then F1 = F2,
                               Name & ": Find_First_Member overloads");
                        Check (Key_Equals (Doc, F1, KBuf),
                               Name & ": Find_First_Member key match");
                     end;
                  end if;

                  Verify_DOM_Node (Doc, Child, Name);
                  Counted := Counted + 1;
                  Child   := Next_Sibling (Doc, Child);
               end loop;

               Check (Counted = Child_Count (Doc, Idx),
                      Name & ": Child_Count matches linked list");
               if K = Kind_Array then
                  Check (Array_Element (Doc, Idx, Counted) = No_Node,
                         Name & ": Array_Element past end");
               end if;
            end;
      end case;
   end Verify_DOM_Node;

   procedure Exercise_DOM_Tree (Doc : Document; Name : String) is
      R : constant Valid_Node_Index := Root (Doc);
   begin
      Check (R = 1, Name & ": Root = 1");
      Check (Parent (Doc, R) = No_Node, Name & ": Root parent = No_Node");
      Check (not Has_Key (Doc, R), Name & ": Root has no key");
      Verify_DOM_Node (Doc, R, Name);
   end Exercise_DOM_Tree;

   procedure Run_One_File
     (Dir_Path : String;
      Name     : String;
      Doc      : Document_Access;
      Accepted : out Boolean;
      Err      : out Error_Kind)
   is
      Full_Path  : constant String :=
        Ada.Directories.Compose (Dir_Path, Name);
      Data       : constant Octet_Array := Read_Binary_File (Full_Path);
      Val_Stat   : Parse_Status;
      State      : Reader_State;
      Ev         : Token_Event;
      Pull_Stat  : Parse_Status;
      Skip_State : Reader_State;
      Skip_Stat  : Parse_Status;
      Doc_Stat   : Parse_Status;
      Line       : Positive;
      Col        : Positive;
      UTF8_OK    : constant Boolean := Is_Valid_UTF8 (Data);
   begin
      Exercise_UTF8_And_Types (Data, Name);
      Exercise_Raw_Entry_Points (Data, Name);

      --  Path 1: Reader.Validate_JSON
      Validate_JSON (Data, Val_Stat, Default_Options);
      Check (Val_Stat.Offset <= Data'Length, Name & ": Val_Stat offset");
      Compute_Line_Column (Data, Val_Stat.Offset, Line, Col);

      --  Path 2: Reader.Initialize + Next_Event streaming loop
      Initialize (State, Data, Default_Options);
      loop
         Check (Reader_Valid (State, Data), Name & ": Reader_Valid");
         Next_Event (Data, State, Ev, Pull_Stat);
         exit when not Is_OK (Pull_Stat);
         exit when Ev.Kind = Event_End_Of_Document;

         if Ev.Kind in Event_String | Event_Object_Key then
            Exercise_String_Token (Data, Ev, Name);
         elsif Ev.Kind = Event_Number then
            Exercise_Number_Token (Data, Ev, Name);
         end if;
      end loop;

      Check (Is_OK (Pull_Stat) = Is_OK (Val_Stat),
             Name & ": Next_Event vs Validate_JSON accept parity");
      Check (Pull_Stat.Error = Val_Stat.Error
             and then Pull_Stat.Offset = Val_Stat.Offset,
             Name & ": Next_Event vs Validate_JSON exact status");
      if Is_OK (Pull_Stat) then
         Check (State.Phase = State_Finished and then State.Depth = 0,
                Name & ": Next_Event finished cleanly");
         Check (UTF8_OK, Name & ": accepted JSON must be valid UTF-8");
      else
         Check (State.Phase = State_Failed, Name & ": failed phase");
      end if;

      --  Path 3: Reader.Initialize + Skip_Value + Next_Event (EOF)
      Initialize (Skip_State, Data, Default_Options);
      Skip_Value (Data, Skip_State, Skip_Stat);
      if Is_OK (Skip_Stat) then
         Next_Event (Data, Skip_State, Ev, Skip_Stat);
         if Is_OK (Skip_Stat) then
            Check (Ev.Kind = Event_End_Of_Document,
                   Name & ": Skip_Value reached document end");
         end if;
      end if;
      Check (Is_OK (Skip_Stat) = Is_OK (Val_Stat),
             Name & ": Skip_Value vs Validate_JSON accept parity");
      Check (Skip_Stat.Error = Val_Stat.Error
             and then Skip_Stat.Offset = Val_Stat.Offset,
             Name & ": Skip_Value vs Validate_JSON exact status");

      --  Path 4: Document.Parse on mutable copy (zeroed immediately after)
      declare
         Copy : Octet_Array (1 .. Data'Length) := Data;
      begin
         Parse (Copy, Doc.all, Doc_Stat, Default_Options);
         Copy := [others => 0];
         Check ((for all B of Copy => B = 0), Name & ": Copy zeroed");
      end;

      Check (Document_Valid (Doc.all), Name & ": Document_Valid");
      Check (Doc_Stat.Error /= Error_Node_Capacity_Exceeded
             and then Doc_Stat.Error /= Error_String_Capacity_Exceeded,
             Name & ": test arena capacity sufficient");
      Check (Is_OK (Doc_Stat) = Is_OK (Val_Stat),
             Name & ": Document.Parse vs Validate_JSON accept parity");
      Check (Doc_Stat.Error = Val_Stat.Error
             and then Doc_Stat.Offset = Val_Stat.Offset,
             Name & ": Document.Parse vs Validate_JSON exact status");

      if Is_OK (Doc_Stat) then
         Check (Doc.all.Parsed, Name & ": Doc.Parsed True");
         Exercise_DOM_Tree (Doc.all, Name);
      else
         Check (not Doc.all.Parsed, Name & ": Doc.Parsed False on error");
      end if;

      Accepted := Is_OK (Val_Stat);
      Err      := Val_Stat.Error;
   end Run_One_File;

   procedure Verify_Special_Cases (Doc : Document_Access) is
      BOM_Opt : constant Parse_Options :=
        (Max_Depth => 64, Allow_Leading_BOM => True);
      Dir_P   : constant String := "tests/JSONTestSuite/test_parsing";
      Dir_T   : constant String := "tests/JSONTestSuite/test_transform";
      Stat    : Parse_Status;
      State   : Reader_State;
      Ev      : Token_Event;
      I_Val   : Interfaces.Integer_64;
      U_Val   : Interfaces.Unsigned_64;
      F_Val   : Interfaces.IEEE_Float_64;

      procedure Check_Num
        (File_Name : String;
         Exp_I_Err : Error_Kind;
         Exp_U_Err : Error_Kind;
         Exp_F_Err : Error_Kind);

      procedure Check_Num
        (File_Name : String;
         Exp_I_Err : Error_Kind;
         Exp_U_Err : Error_Kind;
         Exp_F_Err : Error_Kind)
      is
         Path : constant String :=
           Ada.Directories.Compose
             ((if Starts_With (File_Name, "i_") then Dir_P else Dir_T),
              File_Name);
         Data : constant Octet_Array := Read_Binary_File (Path);
         Elem : Node_Index;
         SI   : Parse_Status;
         SU   : Parse_Status;
         SF   : Parse_Status;
      begin
         Parse (Data, Doc.all, Stat, Default_Options);
         Check (Is_OK (Stat), File_Name & ": DOM parse");
         Elem := Array_Element (Doc.all, Root (Doc.all), 0);
         Check (Elem /= No_Node and then Kind (Doc.all, Elem) = Kind_Number,
                File_Name & ": root[0] is number");

         Get_Int64 (Doc.all, Elem, I_Val, SI);
         Get_UInt64 (Doc.all, Elem, U_Val, SU);
         Get_Float64 (Doc.all, Elem, F_Val, SF);
         Check (SI.Error = Exp_I_Err, File_Name & ": Get_Int64 error");
         Check (SU.Error = Exp_U_Err, File_Name & ": Get_UInt64 error");
         Check (SF.Error = Exp_F_Err, File_Name & ": Get_Float64 error");

         Ada.Text_IO.Put_Line
           ("  NUM " & File_Name
            & " -> Int64=" & Error_Name (SI.Error)
            & ", UInt64=" & Error_Name (SU.Error)
            & ", Float64=" & Error_Name (SF.Error));
      end Check_Num;
   begin
      --  Explicit opt-in BOM tests across all whole-document entry points
      declare
         D_BOM : constant Octet_Array :=
           Read_Binary_File
             (Ada.Directories.Compose
                (Dir_P, "i_structure_UTF-8_BOM_empty_object.json"));
         D_No  : constant Octet_Array :=
           Read_Binary_File
             (Ada.Directories.Compose
                (Dir_P, "n_structure_UTF8_BOM_no_data.json"));
      begin
         Validate_JSON (D_BOM, Stat, BOM_Opt);
         Check (Is_OK (Stat), "BOM opt-in Validate_JSON");
         Initialize (State, D_BOM, BOM_Opt);
         Skip_Value (D_BOM, State, Stat);
         Check (Is_OK (Stat), "BOM opt-in Skip_Value");
         Next_Event (D_BOM, State, Ev, Stat);
         Check (Is_OK (Stat) and then Ev.Kind = Event_End_Of_Document,
                "BOM opt-in EOF");
         Parse (D_BOM, Doc.all, Stat, BOM_Opt);
         Check (Is_OK (Stat) and then Kind (Doc.all, Root (Doc.all))
                = Kind_Object, "BOM opt-in DOM");

         Validate_JSON (D_No, Stat, BOM_Opt);
         Check (Stat.Error = Error_Empty_Input,
                "BOM-only with opt-in still Error_Empty_Input");
      end;

      --  Explicit typed numeric checks on all 10 i_number_* files
      Check_Num ("i_number_double_huge_neg_exp.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("i_number_huge_exp.json",
                 Error_Type_Mismatch, Error_Type_Mismatch,
                 Error_Number_Out_Of_Range);
      Check_Num ("i_number_neg_int_huge_exp.json",
                 Error_Type_Mismatch, Error_Type_Mismatch,
                 Error_Number_Out_Of_Range);
      Check_Num ("i_number_pos_double_huge_exp.json",
                 Error_Type_Mismatch, Error_Type_Mismatch,
                 Error_Number_Out_Of_Range);
      Check_Num ("i_number_real_neg_overflow.json",
                 Error_Type_Mismatch, Error_Type_Mismatch,
                 Error_Number_Out_Of_Range);
      Check_Num ("i_number_real_pos_overflow.json",
                 Error_Type_Mismatch, Error_Type_Mismatch,
                 Error_Number_Out_Of_Range);
      Check_Num ("i_number_real_underflow.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("i_number_too_big_neg_int.json",
                 Error_Number_Out_Of_Range, Error_Number_Out_Of_Range,
                 No_Error);
      Check_Num ("i_number_too_big_pos_int.json",
                 Error_Number_Out_Of_Range, Error_Number_Out_Of_Range,
                 No_Error);
      Check_Num ("i_number_very_big_negative_int.json",
                 Error_Number_Out_Of_Range, Error_Number_Out_Of_Range,
                 No_Error);

      --  Explicit typed numeric checks on all 10 test_transform/number_* files
      Check_Num ("number_1.0.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("number_1.000000000000000005.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("number_1000000000000000.json",
                 No_Error, No_Error, No_Error);
      Check_Num ("number_10000000000000000999.json",
                 Error_Number_Out_Of_Range, No_Error, No_Error);
      Check_Num ("number_1e6.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("number_1e-999.json",
                 Error_Type_Mismatch, Error_Type_Mismatch, No_Error);
      Check_Num ("number_9223372036854775807.json",
                 No_Error, No_Error, No_Error);
      Check_Num ("number_9223372036854775808.json",
                 Error_Number_Out_Of_Range, No_Error, No_Error);
      Check_Num ("number_-9223372036854775808.json",
                 No_Error, Error_Number_Out_Of_Range, No_Error);
      Check_Num ("number_-9223372036854775809.json",
                 Error_Number_Out_Of_Range, Error_Number_Out_Of_Range,
                 No_Error);

      --  Explicit DOM checks on test_transform/object_* and NUL string
      declare
         D1 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose (Dir_T, "object_key_nfc_nfd.json"));
         D2 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose (Dir_T, "object_key_nfd_nfc.json"));
         D3 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose
              (Dir_T, "object_same_key_different_values.json"));
         D4 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose
              (Dir_T, "object_same_key_same_value.json"));
         D5 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose
              (Dir_T, "object_same_key_unclear_values.json"));
         D6 : constant Octet_Array := Read_Binary_File
           (Ada.Directories.Compose
              (Dir_T, "string_with_escaped_NULL.json"));
         N  : Node_Index;
         Buf : Octet_Array (1 .. 3) := [others => 0];
         W   : Byte_Count;
      begin
         Parse (D1, Doc.all, Stat);
         Check (Is_OK (Stat) and then Child_Count (Doc.all, 1) = 2
                and then not Has_Duplicate_Keys (Doc.all, 1),
                "object_key_nfc_nfd distinct keys");
         Parse (D2, Doc.all, Stat);
         Check (Is_OK (Stat) and then Child_Count (Doc.all, 1) = 2
                and then not Has_Duplicate_Keys (Doc.all, 1),
                "object_key_nfd_nfc distinct keys");
         Parse (D3, Doc.all, Stat);
         Check (Is_OK (Stat) and then Child_Count (Doc.all, 1) = 2
                and then Has_Duplicate_Keys (Doc.all, 1),
                "object_same_key_different_values duplicate");
         Get_Int64 (Doc.all, Find_First_Member (Doc.all, 1, "a"), I_Val,
                    Stat);
         Check (Is_OK (Stat) and then I_Val = 1, "dup first=1");
         Get_Int64 (Doc.all, Find_Member (Doc.all, 1, "a"), I_Val, Stat);
         Check (Is_OK (Stat) and then I_Val = 2, "dup last=2");

         Parse (D4, Doc.all, Stat);
         Check (Is_OK (Stat) and then Has_Duplicate_Keys (Doc.all, 1),
                "object_same_key_same_value duplicate");
         Parse (D5, Doc.all, Stat);
         Check (Is_OK (Stat) and then Has_Duplicate_Keys (Doc.all, 1),
                "object_same_key_unclear_values duplicate");

         Parse (D6, Doc.all, Stat);
         Check (Is_OK (Stat), "string_with_escaped_NULL parse");
         N := Array_Element (Doc.all, 1, 0);
         Check (String_Length (Doc.all, N) = 3, "escaped NUL len=3");
         Copy_String (Doc.all, N, Buf, W, Stat);
         Check (Is_OK (Stat) and then W = 3
                and then Buf = [16#41#, 16#00#, 16#42#],
                "escaped NUL exact bytes A NUL B");
      end;
   end Verify_Special_Cases;

   procedure Run_Directory
     (Dir_Path     : String;
      Is_Transform : Boolean;
      Doc          : Document_Access;
      Total_Count  : out Natural;
      Y_Count      : out Natural;
      N_Count      : out Natural;
      I_Count      : out Natural;
      Accept_Count : out Natural;
      Reject_Count : out Natural)
   is
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
      Names  : Name_Array (1 .. 512);
      Count  : Natural := 0;
      Acc    : Boolean;
      Err    : Error_Kind;
   begin
      Total_Count  := 0;
      Y_Count      := 0;
      N_Count      := 0;
      I_Count      := 0;
      Accept_Count := 0;
      Reject_Count := 0;

      Ada.Directories.Start_Search
        (Search    => Search,
         Directory => Dir_Path,
         Pattern   => "*.json",
         Filter    => [Ada.Directories.Ordinary_File => True,
                       others                        => False]);
      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);
         Count := Count + 1;
         Check (Count <= Names'Last, "Directory entry count within bound");
         Names (Count) := US (Ada.Directories.Simple_Name (Item));
      end loop;
      Ada.Directories.End_Search (Search);

      if Count > 1 then
         Sort_Names (Names (1 .. Count));
      end if;

      for K in 1 .. Count loop
         declare
            Name : constant String := TS (Names (K));
         begin
            Run_One_File (Dir_Path, Name, Doc, Acc, Err);
            Total_Count := Total_Count + 1;
            if Acc then
               Accept_Count := Accept_Count + 1;
            else
               Reject_Count := Reject_Count + 1;
            end if;

            if Is_Transform then
               Check (Acc = Expected_Transform_Accept (Name),
                      "transform decision mismatch for " & Name);
               Ada.Text_IO.Put_Line
                 ("  [TRANSFORM] " & Name & " -> "
                  & (if Acc then "ACCEPT" else "REJECT")
                  & " (" & Error_Name (Err) & ")");
            elsif Starts_With (Name, "y_") then
               Y_Count := Y_Count + 1;
               Check (Acc, "y_* must ACCEPT: " & Name
                      & " (got " & Error_Name (Err) & ")");
            elsif Starts_With (Name, "n_") then
               N_Count := N_Count + 1;
               Check (not Acc, "n_* must REJECT: " & Name);
            elsif Starts_With (Name, "i_") then
               I_Count := I_Count + 1;
               Check (Acc = Expected_Impl_Accept (Name),
                      "i_* decision mismatch for " & Name
                      & " (got " & Error_Name (Err) & ")");
               Ada.Text_IO.Put_Line
                 ("  [IMPL] " & Name & " -> "
                  & (if Acc then "ACCEPT" else "REJECT")
                  & " (" & Error_Name (Err) & ")");
            else
               Check (False, "Unexpected prefix in test_parsing: " & Name);
            end if;
         end;
      end loop;
   end Run_Directory;

   procedure Run_All is
      Dir_Parsing   : constant String := "tests/JSONTestSuite/test_parsing";
      Dir_Transform : constant String := "tests/JSONTestSuite/test_transform";
      Doc           : Document_Access;
      Tot_P, Y_C, N_C, I_C, Acc_P, Rej_P : Natural;
      Tot_T, D1, D2, D3, Acc_T, Rej_T    : Natural;
   begin
      Check (Ada.Directories.Exists (Dir_Parsing),
             "JSONTestSuite/test_parsing directory exists");
      Check (Ada.Directories.Exists (Dir_Transform),
             "JSONTestSuite/test_transform directory exists");

      Doc := new Document (Max_Nodes => 16_384, Max_Pool_Bytes => 524_288);
      begin
         Ada.Text_IO.Put_Line ("Running JSONTestSuite test_parsing/...");
         Run_Directory
           (Dir_Parsing, False, Doc,
            Tot_P, Y_C, N_C, I_C, Acc_P, Rej_P);
         Check (Y_C = 95 and then N_C = 188 and then I_C = 35
                and then Tot_P = 318,
                "Exact test_parsing file counts (95 y_, 188 n_, 35 i_)");

         Ada.Text_IO.Put_Line ("Running JSONTestSuite test_transform/...");
         Run_Directory
           (Dir_Transform, True, Doc,
            Tot_T, D1, D2, D3, Acc_T, Rej_T);
         Check (Tot_T = 22 and then D1 = 0 and then D2 = 0 and then D3 = 0,
                "Exact test_transform file count (22)");

         Ada.Text_IO.Put_Line ("Running JSONTestSuite special checks...");
         Verify_Special_Cases (Doc);

         Ada.Text_IO.Put_Line
           ("JSONTestSuite PASS: test_parsing="
            & Natural'Image (Tot_P)
            & " (y=" & Natural'Image (Y_C)
            & ", n=" & Natural'Image (N_C)
            & ", i=" & Natural'Image (I_C)
            & ", accept=" & Natural'Image (Acc_P)
            & ", reject=" & Natural'Image (Rej_P)
            & "), test_transform=" & Natural'Image (Tot_T)
            & " (accept=" & Natural'Image (Acc_T)
            & ", reject=" & Natural'Image (Rej_T) & ")");
      exception
         when others =>
            Free_Doc (Doc);
            raise;
      end;
      Free_Doc (Doc);
   end Run_All;

end JSONTestSuite_Runner;
