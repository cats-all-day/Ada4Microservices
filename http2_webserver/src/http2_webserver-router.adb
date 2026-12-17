with HTTP2.Fields; use HTTP2.Fields;

package body HTTP2_Webserver.Router
  with SPARK_Mode => On
is
   Index_Body : constant Octet_Array (1 .. Index_Body_Len) :=
     [Octet (Character'Pos ('H')), Octet (Character'Pos ('e')),
      Octet (Character'Pos ('l')), Octet (Character'Pos ('l')),
      Octet (Character'Pos ('o')), Octet (Character'Pos (' ')),
      Octet (Character'Pos ('f')), Octet (Character'Pos ('r')),
      Octet (Character'Pos ('o')), Octet (Character'Pos ('m')),
      Octet (Character'Pos (' ')), Octet (Character'Pos ('S')),
      Octet (Character'Pos ('P')), Octet (Character'Pos ('A')),
      Octet (Character'Pos ('R')), Octet (Character'Pos ('K')),
      Octet (Character'Pos (' ')), Octet (Character'Pos ('H')),
      Octet (Character'Pos ('T')), Octet (Character'Pos ('T')),
      Octet (Character'Pos ('P')), Octet (Character'Pos ('/')),
      Octet (Character'Pos ('2')), Octet (Character'Pos (' ')),
      Octet (Character'Pos ('S')), Octet (Character'Pos ('e')),
      Octet (Character'Pos ('r')), Octet (Character'Pos ('v')),
      Octet (Character'Pos ('e')), Octet (Character'Pos ('r')),
      10];

   Health_Body : constant Octet_Array (1 .. Health_Body_Len) :=
     [Octet (Character'Pos ('O')), Octet (Character'Pos ('K')), 10];

   Not_Found_Body : constant Octet_Array (1 .. Not_Found_Body_Len) :=
     [Octet (Character'Pos ('N')), Octet (Character'Pos ('o')),
      Octet (Character'Pos ('t')), Octet (Character'Pos (' ')),
      Octet (Character'Pos ('F')), Octet (Character'Pos ('o')),
      Octet (Character'Pos ('u')), Octet (Character'Pos ('n')),
      Octet (Character'Pos ('d')), 10];

   Content_Length_Name : constant Octet_Array (1 .. 14) :=
     [Octet (Character'Pos ('c')), Octet (Character'Pos ('o')),
      Octet (Character'Pos ('n')), Octet (Character'Pos ('t')),
      Octet (Character'Pos ('e')), Octet (Character'Pos ('n')),
      Octet (Character'Pos ('t')), Octet (Character'Pos ('-')),
      Octet (Character'Pos ('l')), Octet (Character'Pos ('e')),
      Octet (Character'Pos ('n')), Octet (Character'Pos ('g')),
      Octet (Character'Pos ('t')), Octet (Character'Pos ('h'))];

   procedure Classify_Request
     (Fields  : Field_List;
      Summary : out Request_Summary)
   is
   begin
      Summary :=
        (Route      => Route_Not_Found,
         Is_Head    => False,
         Is_Connect => False);

      for I in 1 .. Fields.Count loop
         declare
            F    : Field_Line renames Fields.Items (I);
            Name : Octet_Array renames F.Name (1 .. F.Name_Len);
            Val  : Octet_Array renames F.Value (1 .. F.Value_Len);
         begin
            if Octets_Equal_String (Name, ":method") then
               Summary.Is_Head    := Octets_Equal_String (Val, "HEAD");
               Summary.Is_Connect := Octets_Equal_String (Val, "CONNECT");
            elsif Octets_Equal_String (Name, ":path") then
               if Octets_Equal_String (Val, "/")
                 or else Octets_Equal_String (Val, "/index.html")
               then
                  Summary.Route := Route_Index;
               elsif Octets_Equal_String (Val, "/health") then
                  Summary.Route := Route_Health;
               elsif Octets_Equal_String (Val, "/echo") then
                  Summary.Route := Route_Echo;
               elsif Octets_Equal_String (Val, "*") then
                  Summary.Route := Route_Options;
               else
                  Summary.Route := Route_Not_Found;
               end if;
            end if;
         end;
      end loop;
   end Classify_Request;

   procedure Format_Decimal
     (Value   : Natural;
      Output  : out Octet_Array;
      Out_Len : out Natural)
   is
      Tmp   : Octet_Array (1 .. 11) := [others => 0];
      V     : Natural := Value;
      Count : Natural := 0;
   begin
      Output := [others => 0];
      if V = 0 then
         Output (Output'First) := 16#30#;
         Out_Len := 1;
         return;
      end if;

      for I in 1 .. 11 loop
         exit when V = 0;
         pragma Loop_Invariant (Count = I - 1);
         Count := Count + 1;
         Tmp (Count) := Octet (16#30# + (V mod 10));
         V := V / 10;
      end loop;

      for I in 0 .. Count - 1 loop
         pragma Loop_Invariant (Count in 1 .. 11);
         Output (Output'First + I) := Tmp (Count - I);
      end loop;
      Out_Len := Count;
   end Format_Decimal;

   procedure Build_Response_Headers
     (Kind     : Route_Kind;
      Body_Len : Natural;
      Fields   : out Field_List)
   is
      Len_Buf : Octet_Array (1 .. 12);
      Len_Sz  : Natural;
   begin
      Fields := Empty_Field_List;
      if Kind = Route_Not_Found then
         Fields.Items (1) := Make_Field_From_String (":status", "404");
      else
         Fields.Items (1) := Make_Field_From_String (":status", "200");
      end if;
      Fields.Items (2) :=
        Make_Field_From_String ("content-type", "text/plain; charset=utf-8");

      Format_Decimal (Body_Len, Len_Buf, Len_Sz);
      Fields.Items (3) :=
        Make_Field_Line (Content_Length_Name, Len_Buf (1 .. Len_Sz));
      Fields.Items (4) := Make_Field_From_String ("server", "spark-http2");
      Fields.Count := 4;
   end Build_Response_Headers;

   procedure Copy_Static_Body_Chunk
     (Kind   : Route_Kind;
      Offset : Natural;
      Length : Natural;
      Output : out Octet_Array)
   is
   begin
      Output := [others => 0];
      case Kind is
         when Route_Index =>
            for I in 0 .. Length - 1 loop
               Output (Output'First + I) := Index_Body (1 + Offset + I);
            end loop;
         when Route_Health =>
            for I in 0 .. Length - 1 loop
               Output (Output'First + I) := Health_Body (1 + Offset + I);
            end loop;
         when Route_Not_Found =>
            for I in 0 .. Length - 1 loop
               Output (Output'First + I) := Not_Found_Body (1 + Offset + I);
            end loop;
         when Route_Echo | Route_Options =>
            null;
      end case;
   end Copy_Static_Body_Chunk;

end HTTP2_Webserver.Router;
