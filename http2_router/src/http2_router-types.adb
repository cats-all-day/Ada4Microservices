--  Implementation of HTTP2_Router.Types helpers.

package body HTTP2_Router.Types
  with SPARK_Mode => On
is
   use HTTP2.Types;
   use HTTP2.HPACK;
   use HTTP2.Fields;

   function Parse_Method (Raw : HTTP2.Types.Octet_Array) return HTTP_Method is
   begin
      if Octets_Equal_String (Raw, "GET") then
         return Method_GET;
      elsif Octets_Equal_String (Raw, "HEAD") then
         return Method_HEAD;
      elsif Octets_Equal_String (Raw, "POST") then
         return Method_POST;
      elsif Octets_Equal_String (Raw, "PUT") then
         return Method_PUT;
      elsif Octets_Equal_String (Raw, "PATCH") then
         return Method_PATCH;
      elsif Octets_Equal_String (Raw, "DELETE") then
         return Method_DELETE;
      elsif Octets_Equal_String (Raw, "OPTIONS") then
         return Method_OPTIONS;
      else
         return Method_Unknown;
      end if;
   end Parse_Method;

   function Method_Name (M : Standard_Method) return String is
   begin
      case M is
         when Method_GET =>
            return "GET";
         when Method_HEAD =>
            return "HEAD";
         when Method_POST =>
            return "POST";
         when Method_PUT =>
            return "PUT";
         when Method_PATCH =>
            return "PATCH";
         when Method_DELETE =>
            return "DELETE";
         when Method_OPTIONS =>
            return "OPTIONS";
      end case;
   end Method_Name;

   procedure Format_Allow_Header
     (Allowed : Method_Set;
      Output  : out HTTP2.Types.Octet_Array;
      Out_Len : out Natural)
   is
      Pos   : Natural := 0;
      First : Boolean := True;
   begin
      Output := [others => 0];
      for M in Standard_Method loop
         pragma Loop_Invariant
           (Pos <= (Standard_Method'Pos (M) - Standard_Method'Pos (Method_GET))
                   * 9);
         pragma Loop_Invariant (Pos <= 63);
         pragma Loop_Invariant (if First then Pos = 0);

         if Allowed (M) then
            declare
               Name : constant String := Method_Name (M);
            begin
               if not First then
                  Output (Output'First + Pos)     := Character'Pos (',');
                  Output (Output'First + Pos + 1) := Character'Pos (' ');
                  Pos := Pos + 2;
               end if;

               for I in 0 .. Name'Length - 1 loop
                  Output (Output'First + Pos + I) :=
                    Octet (Character'Pos (Name (Name'First + I)));
               end loop;
               Pos := Pos + Name'Length;
               First := False;
            end;
         end if;
      end loop;
      Out_Len := Pos;
   end Format_Allow_Header;

   function Format_Status_Code (Code : HTTP_Status_Code) return String is
      D1 : constant Character := Character'Val (Character'Pos ('0') +
                                                  Code / 100);
      D2 : constant Character := Character'Val (Character'Pos ('0') +
                                                  (Code / 10) mod 10);
      D3 : constant Character := Character'Val (Character'Pos ('0') +
                                                  Code mod 10);
   begin
      return [1 => D1, 2 => D2, 3 => D3];
   end Format_Status_Code;

   procedure Format_UInt64_Decimal
     (Value   : Interfaces.Unsigned_64;
      Output  : out HTTP2.Types.Octet_Array;
      Out_Len : out Natural)
   is
      Tmp   : Octet_Array (1 .. 20) := [others => 0];
      V     : Interfaces.Unsigned_64 := Value;
      Count : Natural range 0 .. 20 := 0;
   begin
      Output := [others => 0];
      if V = 0 then
         Output (Output'First) := 16#30#;
         Out_Len := 1;
         return;
      end if;

      for Step in 1 .. 20 loop
         pragma Loop_Invariant (Count = Step - 1);
         pragma Loop_Invariant (if Step = 1 then V > 0 else Count >= 1);
         exit when V = 0;
         Count := Count + 1;
         Tmp (Count) := Octet (16#30# + (V mod 10));
         V := V / 10;
      end loop;

      pragma Assert (Count in 1 .. 20);
      for I in 0 .. Count - 1 loop
         Output (Output'First + I) := Tmp (Count - I);
      end loop;
      Out_Len := Count;
   end Format_UInt64_Decimal;

   function Make_Path (S : String) return Bounded_Path is
      Res : Bounded_Path := Empty_Path;
   begin
      for I in 1 .. S'Length loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 =>
              Res.Data (J) = Octet (Character'Pos (S (S'First + (J - 1)))));
         Res.Data (I) := Octet (Character'Pos (S (S'First + (I - 1))));
      end loop;
      Res.Length := S'Length;
      return Res;
   end Make_Path;

   function Make_Header_Text (S : String) return Bounded_Header_Text is
      Res : Bounded_Header_Text := Empty_Header_Text;
   begin
      for I in 1 .. S'Length loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 =>
              Res.Data (J) = Octet (Character'Pos (S (S'First + (J - 1)))));
         Res.Data (I) := Octet (Character'Pos (S (S'First + (I - 1))));
      end loop;
      Res.Length := S'Length;
      return Res;
   end Make_Header_Text;

   procedure Extract_Request_Head
     (Fields : HTTP2.HPACK.Field_List;
      Head   : out Request_Head)
   is
   begin
      Head := Empty_Request_Head;

      for I in 1 .. Fields.Count loop
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : Octet_Array renames F.Value (1 .. F.Value_Len);
         begin
            if Octets_Equal_String (Name, ":method") then
               Head.Method := Parse_Method (Val);

            elsif Octets_Equal_String (Name, ":path") then
               declare
                  Q_Pos : Natural := 0;
                  P_Len : Natural;
               begin
                  for K in Val'Range loop
                     if Val (K) = Character'Pos ('?') then
                        Q_Pos := K;
                        exit;
                     end if;
                  end loop;

                  if Q_Pos > 0 then
                     Head.Has_Query := True;
                     P_Len := Q_Pos - Val'First;
                     declare
                        Q_Len : constant Natural := Val'Last - Q_Pos;
                     begin
                        if Q_Len > Max_Path_Length then
                           Head.Query          := Empty_Path;
                           Head.Query_Too_Long := True;
                        else
                           Head.Query          := Empty_Path;
                           Head.Query_Too_Long := False;
                           for J in 1 .. Q_Len loop
                              Head.Query.Data (J) := Val (Q_Pos + J);
                           end loop;
                           Head.Query.Length := Q_Len;
                        end if;
                     end;
                  else
                     Head.Has_Query      := False;
                     Head.Query          := Empty_Path;
                     Head.Query_Too_Long := False;
                     P_Len := Val'Length;
                  end if;

                  if P_Len > Max_Path_Length then
                     Head.Path          := Empty_Path;
                     Head.Path_Too_Long := True;
                  else
                     Head.Path          := Empty_Path;
                     Head.Path_Too_Long := False;
                     for J in 1 .. P_Len loop
                        Head.Path.Data (J) := Val (Val'First + J - 1);
                     end loop;
                     Head.Path.Length := P_Len;
                  end if;
               end;

            elsif Octets_Equal_String (Name, "content-type") then
               Head.Has_Content_Type := True;
               if Val'Length > Max_Header_Text_Length then
                  Head.Content_Type          := Empty_Header_Text;
                  Head.Content_Type_Too_Long := True;
               else
                  Head.Content_Type          := Empty_Header_Text;
                  Head.Content_Type_Too_Long := False;
                  for J in 1 .. Val'Length loop
                     Head.Content_Type.Data (J) := Val (Val'First + J - 1);
                  end loop;
                  Head.Content_Type.Length := Val'Length;
               end if;

            elsif Octets_Equal_String (Name, "content-length") then
               declare
                  CL    : UInt32;
                  Valid : Boolean;
               begin
                  Parse_Content_Length (Val, CL, Valid);
                  if Valid then
                     if Head.Has_Content_Length
                       and then Head.Content_Length /= CL
                     then
                        Head.Content_Length_Bad := True;
                     else
                        Head.Has_Content_Length := True;
                        Head.Content_Length     := CL;
                     end if;
                  else
                     Head.Content_Length_Bad := True;
                  end if;
               end;
            end if;
         end;
      end loop;
   end Extract_Request_Head;

   procedure Copy_HTTP2_To_JSON
     (Src : HTTP2.Types.Octet_Array;
      Dst : out JSON_Parser.Types.Octet_Array;
      Len : Natural)
   is
   begin
      Dst := [others => 0];
      for I in 0 .. Len - 1 loop
         pragma Loop_Invariant
           (for all J in 0 .. I - 1 =>
              Dst (Dst'First + J) = Src (Src'First + J));
         Dst (Dst'First + I) := Src (Src'First + I);
      end loop;
   end Copy_HTTP2_To_JSON;

   procedure Copy_JSON_To_HTTP2
     (Src : JSON_Parser.Types.Octet_Array;
      Dst : out HTTP2.Types.Octet_Array;
      Len : Natural)
   is
   begin
      Dst := [others => 0];
      for I in 0 .. Len - 1 loop
         pragma Loop_Invariant
           (for all J in 0 .. I - 1 =>
              Dst (Dst'First + J) = Src (Src'First + J));
         Dst (Dst'First + I) := Src (Src'First + I);
      end loop;
   end Copy_JSON_To_HTTP2;

   procedure Copy_String_To_HTTP2
     (Src : String;
      Dst : out HTTP2.Types.Octet_Array)
   is
   begin
      Dst := [others => 0];
      for I in 0 .. Src'Length - 1 loop
         Dst (Dst'First + I) := Octet (Character'Pos (Src (Src'First + I)));
      end loop;
   end Copy_String_To_HTTP2;

   procedure Append_Header
     (Fields : in out HTTP2.HPACK.Field_List;
      Name   : String;
      Value  : String)
   is
   begin
      Fields.Count := Fields.Count + 1;
      Fields.Items (Fields.Count) := Make_Field_From_String (Name, Value);
   end Append_Header;

   procedure Append_Header_Octets
     (Fields : in out HTTP2.HPACK.Field_List;
      Name   : String;
      Value  : HTTP2.Types.Octet_Array)
   is
      Name_Octets : Octet_Array (1 .. Name'Length);
   begin
      Copy_String_To_HTTP2 (Name, Name_Octets);
      Fields.Count := Fields.Count + 1;
      Fields.Items (Fields.Count) := Make_Field_Line (Name_Octets, Value);
   end Append_Header_Octets;

   procedure Build_Basic_Response_Headers
     (Status       : HTTP_Status_Code;
      Content_Type : String;
      Body_Len     : Interfaces.Unsigned_64;
      Fields       : out HTTP2.HPACK.Field_List)
   is
      Len_Buf : Octet_Array (1 .. 20);
      Len_Sz  : Natural;
   begin
      Fields := Empty_Field_List;
      Append_Header (Fields, ":status", Format_Status_Code (Status));
      Append_Header (Fields, "content-type", Content_Type);
      Format_UInt64_Decimal (Body_Len, Len_Buf, Len_Sz);
      Append_Header_Octets (Fields, "content-length", Len_Buf (1 .. Len_Sz));
      Append_Header (Fields, "server", Default_Server_Name);
   end Build_Basic_Response_Headers;

   procedure Build_Method_Not_Allowed_Headers
     (Allowed      : Method_Set;
      Content_Type : String;
      Body_Len     : Interfaces.Unsigned_64;
      Fields       : out HTTP2.HPACK.Field_List)
   is
      Len_Buf   : Octet_Array (1 .. 20);
      Len_Sz    : Natural;
      Allow_Buf : Octet_Array (1 .. 64);
      Allow_Len : Natural;
   begin
      Fields := Empty_Field_List;
      Append_Header
        (Fields, ":status",
         Format_Status_Code (Status_405_Method_Not_Allowed));
      Format_Allow_Header (Allowed, Allow_Buf, Allow_Len);
      Append_Header_Octets (Fields, "allow", Allow_Buf (1 .. Allow_Len));
      Append_Header (Fields, "content-type", Content_Type);
      Format_UInt64_Decimal (Body_Len, Len_Buf, Len_Sz);
      Append_Header_Octets (Fields, "content-length", Len_Buf (1 .. Len_Sz));
      Append_Header (Fields, "server", Default_Server_Name);
   end Build_Method_Not_Allowed_Headers;

end HTTP2_Router.Types;
