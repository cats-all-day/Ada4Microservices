--  Implementation of PG_Pooler.RLS parameterized transaction-local RLS
--  set_config($1, $2, true) builders and Extended Query wire encoder.

with PG_Wire.Frontend; use PG_Wire.Frontend;

package body PG_Pooler.RLS
  with SPARK_Mode => On
is

   Empty_Bytes : constant Octet_Array (1 .. 0) := [others => 0];

   Empty_Frames : constant Set_Config_Frames :=
     (Parse_Frame   => (First => 1, Length => 0),
      Bind_Frame    => (First => 1, Length => 0),
      Execute_Frame => (First => 1, Length => 0),
      Sync_Frame    => (First => 1, Length => 0),
      Total_Length  => 0);

   Default_Binding : constant RLS_Binding :=
     (Name_Len  => 0,
      Name_Buf  => [others => 0],
      Value_Len => 0,
      Value_Buf => [others => 0]);

   function Is_Valid_Setting_Name (Name : Octet_Array) return Boolean is
      Dot_Count  : Natural := 0;
      Seg_Length : Natural := 0;
      At_Start   : Boolean := True;
   begin
      if Name'Length < 3 or else Name'Length > Max_Setting_Name_Length then
         return False;
      end if;

      for I in Name'Range loop
         declare
            B : constant Octet := Name (I);
         begin
            if B = Character'Pos ('.') then
               if Dot_Count > 0 or else Seg_Length = 0 then
                  return False;
               end if;
               Dot_Count  := 1;
               Seg_Length := 0;
               At_Start   := True;
            else
               if At_Start then
                  if not Is_ASCII_Ident_Start (B) then
                     return False;
                  end if;
                  At_Start := False;
               else
                  if not Is_ASCII_Ident_Char (B) then
                     return False;
                  end if;
               end if;
               Seg_Length := Seg_Length + 1;
               if Seg_Length > Max_Setting_Segment_Length then
                  return False;
               end if;
            end if;
         end;
         pragma Loop_Invariant (Dot_Count <= 1);
         pragma Loop_Invariant (Seg_Length <= Max_Setting_Segment_Length);
      end loop;

      return Dot_Count = 1 and then Seg_Length > 0;
   end Is_Valid_Setting_Name;

   function Is_Valid_Setting_Value (Value : Octet_Array) return Boolean is
   begin
      if Value'Length > Max_Setting_Value_Length then
         return False;
      end if;

      for I in Value'Range loop
         if Value (I) = 0 then
            return False;
         end if;
      end loop;

      return True;
   end Is_Valid_Setting_Value;

   function Binding_Name (B : RLS_Binding) return Octet_Array is
      Result : Octet_Array (1 .. B.Name_Len) := [others => 0];
   begin
      for I in 1 .. B.Name_Len loop
         Result (I) := B.Name_Buf (I);
         pragma Loop_Invariant
           (for all K in 1 .. I => Result (K) = B.Name_Buf (K));
      end loop;
      return Result;
   end Binding_Name;

   function Binding_Value (B : RLS_Binding) return Octet_Array is
      Result : Octet_Array (1 .. B.Value_Len) := [others => 0];
   begin
      for I in 1 .. B.Value_Len loop
         Result (I) := B.Value_Buf (I);
         pragma Loop_Invariant
           (for all K in 1 .. I => Result (K) = B.Value_Buf (K));
      end loop;
      return Result;
   end Binding_Value;

   function Binding_Names_Equal (A, B : RLS_Binding) return Boolean is
   begin
      if A.Name_Len /= B.Name_Len then
         return False;
      end if;

      for I in 1 .. A.Name_Len loop
         if A.Name_Buf (I) /= B.Name_Buf (I) then
            return False;
         end if;
      end loop;

      return True;
   end Binding_Names_Equal;

   procedure Make_Binding
     (Name    : Octet_Array;
      Value   : Octet_Array;
      Binding : out RLS_Binding;
      Valid   : out Boolean)
   is
      Result : RLS_Binding := Default_Binding;
   begin
      Binding := Default_Binding;
      Valid   := False;

      if not Is_Valid_Setting_Name (Name)
        or else not Is_Valid_Setting_Value (Value)
      then
         return;
      end if;

      Result.Name_Len  := Name'Length;
      Result.Value_Len := Value'Length;

      for I in 1 .. Name'Length loop
         Result.Name_Buf (I) := Name (Name'First + (I - 1));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Result.Name_Buf (K) = Name (Name'First + (K - 1)));
      end loop;

      for I in 1 .. Value'Length loop
         Result.Value_Buf (I) := Value (Value'First + (I - 1));
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Result.Value_Buf (K) = Value (Value'First + (K - 1)));
      end loop;

      if not Is_Valid_Binding (Result) then
         return;
      end if;

      Binding := Result;
      Valid   := True;
   end Make_Binding;

   procedure Make_Binding_From_Strings
     (Name    : String;
      Value   : String;
      Binding : out RLS_Binding;
      Valid   : out Boolean)
   is
      Name_B  : constant Octet_Array := From_String (Name);
      Value_B : constant Octet_Array := From_String (Value);
   begin
      Make_Binding (Name_B, Value_B, Binding, Valid);
   end Make_Binding_From_Strings;

   function Empty_Context return RLS_Context is
   begin
      return (Count    => 0,
              Bindings => [others => Default_Binding]);
   end Empty_Context;

   procedure Add_Binding
     (Ctx     : in out RLS_Context;
      Binding : RLS_Binding;
      Added   : out Boolean)
   is
   begin
      Added := False;

      if not Is_Valid_Binding (Binding)
        or else Ctx.Count = Max_RLS_Bindings
      then
         return;
      end if;

      for I in 1 .. Ctx.Count loop
         if Binding_Names_Equal (Ctx.Bindings (I), Binding) then
            return;
         end if;
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              not Binding_Names_Equal (Ctx.Bindings (K), Binding));
      end loop;

      Ctx.Count                := Ctx.Count + 1;
      Ctx.Bindings (Ctx.Count) := Binding;
      Added                    := True;
   end Add_Binding;

   procedure Make_Tenant_User_Context
     (Tenant_ID : String;
      User_ID   : String;
      Ctx       : out RLS_Context;
      Valid     : out Boolean)
   is
      T_Bind : RLS_Binding;
      U_Bind : RLS_Binding;
      Ok     : Boolean;
   begin
      Ctx   := Empty_Context;
      Valid := False;

      Make_Binding_From_Strings
        (Default_Tenant_Setting, Tenant_ID, T_Bind, Ok);
      if not Ok then
         return;
      end if;

      Make_Binding_From_Strings
        (Default_User_Setting, User_ID, U_Bind, Ok);
      if not Ok then
         return;
      end if;

      Add_Binding (Ctx, T_Bind, Ok);
      if not Ok then
         Ctx := Empty_Context;
         return;
      end if;

      Add_Binding (Ctx, U_Bind, Ok);
      if not Ok then
         Ctx := Empty_Context;
         return;
      end if;

      Valid := True;
   end Make_Tenant_User_Context;

   procedure Encode_Set_Config
     (Binding : RLS_Binding;
      Output  : in out Octet_Array;
      Frames  : out Set_Config_Frames;
      Status  : out Wire_Status)
   is
      SQL_Bytes    : constant Octet_Array := From_String (Set_Config_SQL);
      Param_OIDs   : constant OID_Array (1 .. 2) := [OID_Text, OID_Text];
      Param_Fmts   : constant Format_Code_Array (1 .. 2) :=
        [Format_Text, Format_Text];
      Result_Fmts  : constant Format_Code_Array (1 .. 1) := [Format_Text];
      Param_Buf    : Octet_Array
        (1 .. Max_Setting_Name_Length + Max_Setting_Value_Length) :=
        [others => 0];
      Param_Values : Nullable_Span_Array (1 .. 2);
      Base         : Byte_Index;
      Parse_Len    : Byte_Count;
      Bind_Start   : Byte_Index;
      Bind_Len     : Byte_Count;
      Exec_Start   : Byte_Index;
      Exec_Len     : Byte_Count;
      Sync_Start   : Byte_Index;
      Sync_Len     : Byte_Count;
      Total        : Byte_Count;
   begin
      Frames := Empty_Frames;

      if not Is_Valid_Binding (Binding) then
         Status := Make_Error (Invalid_Parameter_Name);
         return;
      end if;

      if Output'Length < 37 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      for I in 1 .. Binding.Name_Len loop
         Param_Buf (I) := Binding.Name_Buf (I);
         pragma Loop_Invariant
           (for all K in 1 .. I => Param_Buf (K) = Binding.Name_Buf (K));
      end loop;

      for I in 1 .. Binding.Value_Len loop
         Param_Buf (Binding.Name_Len + I) := Binding.Value_Buf (I);
         pragma Loop_Invariant
           (for all K in 1 .. I =>
              Param_Buf (Binding.Name_Len + K) = Binding.Value_Buf (K));
      end loop;

      Param_Values :=
        [1 => (Is_Null => False,
               Span    => (First => 1, Length => Binding.Name_Len)),
         2 => (Is_Null => False,
               Span    => (First  => Binding.Name_Len + 1,
                           Length => Binding.Value_Len))];

      Base := Output'First;

      Encode_Parse
        (Statement       => Empty_Bytes,
         Query           => SQL_Bytes,
         Param_Type_OIDs => Param_OIDs,
         Output          => Output,
         Last            => Parse_Len,
         Status          => Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Output'Length - Parse_Len < 28 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;
      Bind_Start := Base + Parse_Len;

      Encode_Bind
        (Portal         => Empty_Bytes,
         Statement      => Empty_Bytes,
         Param_Formats  => Param_Fmts,
         Param_Values   => Param_Values,
         Param_Buf      => Param_Buf,
         Result_Formats => Result_Fmts,
         Output         => Output (Bind_Start .. Output'Last),
         Last           => Bind_Len,
         Status         => Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Output'Length - Parse_Len - Bind_Len < 15 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;
      Exec_Start := Bind_Start + Bind_Len;

      Encode_Execute
        (Portal   => Empty_Bytes,
         Max_Rows => 0,
         Output   => Output (Exec_Start .. Output'Last),
         Last     => Exec_Len,
         Status   => Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Output'Length - Parse_Len - Bind_Len - Exec_Len < 5 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;
      Sync_Start := Exec_Start + Exec_Len;

      Encode_Sync
        (Output => Output (Sync_Start .. Output'Last),
         Last   => Sync_Len,
         Status => Status);
      if not Is_OK (Status) then
         return;
      end if;

      Total := Parse_Len + Bind_Len + Exec_Len + Sync_Len;

      Frames :=
        (Parse_Frame   => (First => Base, Length => Parse_Len),
         Bind_Frame    => (First => Bind_Start, Length => Bind_Len),
         Execute_Frame => (First => Exec_Start, Length => Exec_Len),
         Sync_Frame    => (First => Sync_Start, Length => Sync_Len),
         Total_Length  => Total);
      Status := Status_OK;
   end Encode_Set_Config;

end PG_Pooler.RLS;
