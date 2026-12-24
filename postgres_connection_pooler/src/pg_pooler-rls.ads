--  Parameterized transaction-local Row-Level Security (RLS) context bindings
--  using PostgreSQL Extended Query framing for:
--    SELECT set_config($1, $2, true)
--  All bindings use unnamed statements/portals and is_local = true so
--  PostgreSQL resets context automatically when a transaction ends (Tx_Idle).

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Pooler.RLS
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   --  Bounded capacities (zero heap allocation).
   --  PostgreSQL custom GUC names have the form "<prefix>.<name>" where each
   --  identifier is at most 63 bytes (NAMEDATALEN - 1), total <= 127 bytes.
   Max_Setting_Segment_Length : constant := 63;
   Max_Setting_Name_Length    : constant := 127;
   Max_Setting_Value_Length   : constant := 256;
   Max_RLS_Bindings           : constant := 8;

   --  Fixed SQL text with hardcoded transaction-local flag (is_local = true).
   Set_Config_SQL : constant String := "SELECT set_config($1, $2, true)";

   --  Standard custom GUC names for multi-tenant RLS context.
   Default_Tenant_Setting : constant String := "app.tenant_id";
   Default_User_Setting   : constant String := "app.user_id";

   subtype Setting_Name_Count is Natural range 0 .. Max_Setting_Name_Length;
   subtype Setting_Name_Index is Positive range 1 .. Max_Setting_Name_Length;
   type Setting_Name_Buffer is array (Setting_Name_Index) of Octet;

   subtype Setting_Value_Count is Natural range 0 .. Max_Setting_Value_Length;
   subtype Setting_Value_Index is Positive range 1 .. Max_Setting_Value_Length;
   type Setting_Value_Buffer is array (Setting_Value_Index) of Octet;

   subtype RLS_Binding_Count is Natural range 0 .. Max_RLS_Bindings;
   subtype RLS_Binding_Index is Positive range 1 .. Max_RLS_Bindings;

   type RLS_Binding is record
      Name_Len  : Setting_Name_Count   := 0;
      Name_Buf  : Setting_Name_Buffer  := [others => 0];
      Value_Len : Setting_Value_Count  := 0;
      Value_Buf : Setting_Value_Buffer := [others => 0];
   end record;

   type RLS_Binding_Array is array (RLS_Binding_Index) of RLS_Binding;

   type RLS_Context is record
      Count    : RLS_Binding_Count := 0;
      Bindings : RLS_Binding_Array;
   end record;

   --  Zero-copy spans of the 4 Extended Query wire frames produced for a
   --  single transaction-local SELECT set_config($1, $2, true) invocation.
   type Set_Config_Frames is record
      Parse_Frame   : Byte_Span  := (First => 1, Length => 0);
      Bind_Frame    : Byte_Span  := (First => 1, Length => 0);
      Execute_Frame : Byte_Span  := (First => 1, Length => 0);
      Sync_Frame    : Byte_Span  := (First => 1, Length => 0);
      Total_Length  : Byte_Count := 0;
   end record;

   function Is_ASCII_Ident_Start (B : Octet) return Boolean is
     ((B >= Character'Pos ('a') and then B <= Character'Pos ('z'))
      or else (B >= Character'Pos ('A') and then B <= Character'Pos ('Z'))
      or else B = Character'Pos ('_'));

   function Is_ASCII_Ident_Char (B : Octet) return Boolean is
     (Is_ASCII_Ident_Start (B)
      or else (B >= Character'Pos ('0') and then B <= Character'Pos ('9')));

   --  Validate PostgreSQL custom GUC name syntax: "<prefix>.<name>" where
   --  prefix and name are non-empty ASCII SQL identifiers (1..63 bytes each).
   function Is_Valid_Setting_Name (Name : Octet_Array) return Boolean
     with Post =>
       (if Is_Valid_Setting_Name'Result then
          Name'Length >= 3
          and then Name'Length <= Max_Setting_Name_Length);

   --  Validate setting value: bounded length and no embedded NUL byte.
   function Is_Valid_Setting_Value (Value : Octet_Array) return Boolean
     with Post =>
       (if Is_Valid_Setting_Value'Result then
          Value'Length <= Max_Setting_Value_Length);

   function Binding_Name (B : RLS_Binding) return Octet_Array
     with Post =>
       Binding_Name'Result'First = 1
       and then Binding_Name'Result'Length = B.Name_Len;

   function Binding_Value (B : RLS_Binding) return Octet_Array
     with Post =>
       Binding_Value'Result'First = 1
       and then Binding_Value'Result'Length = B.Value_Len;

   function Is_Valid_Binding (B : RLS_Binding) return Boolean is
     (B.Name_Len > 0
      and then Is_Valid_Setting_Name (Binding_Name (B))
      and then Is_Valid_Setting_Value (Binding_Value (B)));

   function Binding_Names_Equal (A, B : RLS_Binding) return Boolean;

   function Has_Duplicate_Names (Ctx : RLS_Context) return Boolean is
     (for some I in 1 .. Ctx.Count =>
        (for some J in I + 1 .. Ctx.Count =>
           Binding_Names_Equal (Ctx.Bindings (I), Ctx.Bindings (J))));

   function Is_Valid_Context (Ctx : RLS_Context) return Boolean is
     ((for all I in 1 .. Ctx.Count => Is_Valid_Binding (Ctx.Bindings (I)))
      and then not Has_Duplicate_Names (Ctx));

   function Frames_In_Bounds
     (Frames : Set_Config_Frames;
      Data   : Octet_Array) return Boolean
   is
     (Frames.Total_Length > 0
      and then Frames.Total_Length <= Data'Length
      and then Frames.Parse_Frame.Length >= 9
      and then Frames.Bind_Frame.Length >= 13
      and then Frames.Execute_Frame.Length >= 10
      and then Frames.Sync_Frame.Length = 5
      and then Span_In_Bounds (Frames.Parse_Frame, Data)
      and then Span_In_Bounds (Frames.Bind_Frame, Data)
      and then Span_In_Bounds (Frames.Execute_Frame, Data)
      and then Span_In_Bounds (Frames.Sync_Frame, Data)
      and then Frames.Parse_Frame.First = Data'First
      and then Frames.Bind_Frame.First =
                 Frames.Parse_Frame.First + Frames.Parse_Frame.Length
      and then Frames.Execute_Frame.First =
                 Frames.Bind_Frame.First + Frames.Bind_Frame.Length
      and then Frames.Sync_Frame.First =
                 Frames.Execute_Frame.First + Frames.Execute_Frame.Length
      and then Frames.Total_Length =
                 Frames.Parse_Frame.Length
                 + Frames.Bind_Frame.Length
                 + Frames.Execute_Frame.Length
                 + Frames.Sync_Frame.Length);

   procedure Make_Binding
     (Name    : Octet_Array;
      Value   : Octet_Array;
      Binding : out RLS_Binding;
      Valid   : out Boolean)
     with Post =>
       (if Valid then
          Is_Valid_Binding (Binding)
          and then Binding.Name_Len = Name'Length
          and then Binding.Value_Len = Value'Length
        else
          Binding.Name_Len = 0
          and then Binding.Value_Len = 0);

   procedure Make_Binding_From_Strings
     (Name    : String;
      Value   : String;
      Binding : out RLS_Binding;
      Valid   : out Boolean)
     with Pre  => Name'Length <= Max_Buffer_Length
                  and then Value'Length <= Max_Buffer_Length,
          Post =>
            (if Valid then
               Is_Valid_Binding (Binding)
               and then Binding.Name_Len = Name'Length
               and then Binding.Value_Len = Value'Length
             else
               Binding.Name_Len = 0
               and then Binding.Value_Len = 0);

   function Empty_Context return RLS_Context
     with Post =>
       Empty_Context'Result.Count = 0
       and then Is_Valid_Context (Empty_Context'Result);

   procedure Add_Binding
     (Ctx     : in out RLS_Context;
      Binding : RLS_Binding;
      Added   : out Boolean)
     with Pre  => Is_Valid_Context (Ctx),
          Post => Is_Valid_Context (Ctx)
                  and then
                    (if Added then
                       Is_Valid_Binding (Binding)
                       and then Ctx.Count = Ctx.Count'Old + 1
                       and then Ctx.Bindings (Ctx.Count) = Binding
                     else
                       Ctx = Ctx'Old);

   procedure Make_Tenant_User_Context
     (Tenant_ID : String;
      User_ID   : String;
      Ctx       : out RLS_Context;
      Valid     : out Boolean)
     with Pre  => Tenant_ID'Length <= Max_Buffer_Length
                  and then User_ID'Length <= Max_Buffer_Length,
          Post =>
            Is_Valid_Context (Ctx)
            and then
              (if Valid then
                 Ctx.Count = 2
               else
                 Ctx.Count = 0);

   --  Encode a pooler-safe unnamed Extended Query batch:
   --    Parse("", "SELECT set_config($1, $2, true)", [OID_Text, OID_Text])
   --    Bind("", "", [Text, Text], [Binding.Name, Binding.Value], [Text])
   --    Execute("", 0)
   --    Sync
   procedure Encode_Set_Config
     (Binding : RLS_Binding;
      Output  : in out Octet_Array;
      Frames  : out Set_Config_Frames;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Is_Valid_Binding (Binding)
          and then Frames_In_Bounds (Frames, Output)
          and then Output (Frames.Parse_Frame.First) = Frontend_Tag_Parse
          and then Output (Frames.Bind_Frame.First) = Frontend_Tag_Bind
          and then Output (Frames.Execute_Frame.First) = Frontend_Tag_Execute
          and then Output (Frames.Sync_Frame.First) = Frontend_Tag_Sync
        else
          Frames.Total_Length = 0);

end PG_Pooler.RLS;
