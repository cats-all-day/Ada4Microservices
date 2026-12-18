--  Test suite for JSON_Binder (Milestone 1: Types and Decoder).

with Ada.Text_IO;         use Ada.Text_IO;
with Interfaces;
with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with Spark_Binder_Verify; use Spark_Binder_Verify;

procedure Test_JSON_Binder is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;

   Failures : Natural := 0;

   procedure Check (Cond : Boolean; Msg : String);

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         Failures := Failures + 1;
      end if;
   end Check;

   procedure Test_Decoder_Basic;
   procedure Test_Writer_And_Bounded_Strings;

   procedure Test_Decoder_Basic is
      Input  : constant Octet_Array :=
        From_String
          ("{""port"":8080,""prio"":7,""opt"":null,""arr"":[1,-2,3]}");
      St     : Decoder_State;
      Status : Bind_Status;
      Has_F  : Boolean;
      K      : Byte_Span;
      Trk    : Object_Tracker;
      Req    : Field_Flags := [others => False];
      Port   : Port_Number := 1;
      Prio   : Priority_Byte := 0;
      Is_P   : Boolean;
      Opt_V  : Interfaces.Integer_64;
      Arr    : Int_List_8;
      Count  : Natural;
   begin
      Req (1) := True;
      Req (2) := True;
      Init_Tracker (Trk, 4, Req);
      Initialize (St, Input);
      Begin_Object (Input, St, Status);
      Check (Is_OK (Status), "begin object");

      loop
         Next_Object_Field (Input, St, Has_F, K, Status);
         Check (Is_OK (Status), "next field");
         exit when not Is_OK (Status) or else not Has_F;

         if Key_Equals (Input, K, "port") then
            Mark_Field_Seen (Trk, 1, Input, St, K, Status);
            Check (Is_OK (Status), "mark port");
            Decode_Port (Input, St, Port, Status);
            Check (Is_OK (Status) and then Port = 8080, "decode port");
         elsif Key_Equals (Input, K, "prio") then
            Mark_Field_Seen (Trk, 2, Input, St, K, Status);
            Check (Is_OK (Status), "mark prio");
            Decode_Priority (Input, St, Prio, Status);
            Check (Is_OK (Status) and then Prio = 7, "decode prio");
         elsif Key_Equals (Input, K, "opt") then
            Mark_Field_Seen (Trk, 3, Input, St, K, Status);
            Check (Is_OK (Status), "mark opt");
            Decode_Nullable_Int (Input, St, Is_P, Opt_V, Status);
            Check (Is_OK (Status) and then not Is_P, "decode null opt");
         elsif Key_Equals (Input, K, "arr") then
            Mark_Field_Seen (Trk, 4, Input, St, K, Status);
            Check (Is_OK (Status), "mark arr");
            Decode_Int_Array (Input, St, Arr, Count, Status);
            Check (Is_OK (Status) and then Count = 3
                   and then Arr (1) = 1 and then Arr (2) = -2
                   and then Arr (3) = 3, "decode arr");
         else
            Handle_Unknown_Field (Input, St, K, Status);
            Check (False, "unexpected field");
         end if;
      end loop;

      Validate_Required_Fields (Trk, Input, St, Status);
      Check (Is_OK (Status), "required fields");
      Finish_Document (Input, St, Status);
      Check (Is_OK (Status), "finish document");
   end Test_Decoder_Basic;

   procedure Test_Writer_And_Bounded_Strings is
      Buf    : Octet_Array (1 .. 256) := [others => 16#AA#];
      Empty  : Octet_Array (1 .. 0) := [others => 0];
      WS     : Writer_State;
      Status : Bind_Status;
      Len    : Byte_Count;
      Name   : Name_Strings.Bounded_String;
      Arr    : constant Int_List (1 .. 3) := [10, -20, 30];
      Small  : Octet_Array (1 .. 4) := [others => 16#AA#];
   begin
      Name_Strings.From_String
        ("hi""\" & ASCII.LF & ASCII.CR & ASCII.HT,
         Name, Status);
      Check (Is_OK (Status), "bounded string from_string");

      --  Dry run measure
      Initialize_Dry_Run (WS);
      Begin_Object (WS, Empty, Status);
      Check (Is_OK (Status), "dry begin obj");
      Name_Strings.Encode_Field (WS, Empty, "name", Name, Status);
      Check (Is_OK (Status), "dry name field");
      Write_Float64_Field (WS, Empty, "pi", 3.14159, Status);
      Check (Is_OK (Status), "dry pi field");
      Write_Key (WS, Empty, "arr", Status);
      Check (Is_OK (Status), "dry arr key");
      Encode_Int_Array (WS, Empty, Arr, 3, Status);
      Check (Is_OK (Status), "dry arr");
      End_Object (WS, Empty, Status);
      Check (Is_OK (Status), "dry end obj");
      Finalize (WS, Empty, Len, Status);
      Check (Is_OK (Status) and then Len > 0, "dry finalize");

      --  Real write into exact-sized buffer
      Initialize (WS, Buf (1 .. Len));
      Begin_Object (WS, Buf (1 .. Len), Status);
      Check (Is_OK (Status), "wr begin obj");
      Name_Strings.Encode_Field (WS, Buf (1 .. Len), "name", Name, Status);
      Check (Is_OK (Status), "wr name field");
      Write_Float64_Field (WS, Buf (1 .. Len), "pi", 3.14159, Status);
      Check (Is_OK (Status), "wr pi field");
      Write_Key (WS, Buf (1 .. Len), "arr", Status);
      Check (Is_OK (Status), "wr arr key");
      Encode_Int_Array (WS, Buf (1 .. Len), Arr, 3, Status);
      Check (Is_OK (Status), "wr arr");
      End_Object (WS, Buf (1 .. Len), Status);
      Check (Is_OK (Status), "wr end obj");
      Finalize (WS, Buf (1 .. Len), Len, Status);
      Check (Is_OK (Status), "wr finalize");
      Check (Buf (Len + 1) = 16#AA#, "sentinel untouched past Len");

      --  Atomic failure on tiny buffer leaves buffer completely untouched
      Initialize (WS, Small);
      Write_String (WS, Small, "hello", Status);
      Check (Status.Error = Error_Buffer_Exhausted, "tiny buffer error");
      Check ((for all B of Small => B = 16#AA#), "tiny buffer untouched");
   end Test_Writer_And_Bounded_Strings;

begin
   Test_Decoder_Basic;
   Test_Writer_And_Bounded_Strings;
   if Failures = 0 then
      Put_Line ("ALL TESTS PASSED");
   else
      Put_Line ("FAILURES:" & Natural'Image (Failures));
      raise Program_Error with "test failures";
   end if;
end Test_JSON_Binder;
