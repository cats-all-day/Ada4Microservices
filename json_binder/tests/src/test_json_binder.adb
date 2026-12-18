--  Exhaustive test suite for JSON_Binder (round-trips, escapes, UTF-8,
--  boundaries, subtypes, strict schema, truncation, deep nesting, buffer
--  exhaustion, routing, and end-to-end typed Endpoint dispatch).

with Ada.Text_IO;         use Ada.Text_IO;
with Interfaces;
with JSON_Parser.Types;   use JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Routing; use JSON_Binder.Routing;
with Spark_Binder_Verify; use Spark_Binder_Verify;

procedure Test_JSON_Binder is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;
   use type Interfaces.IEEE_Float_64;

   Failures : Natural := 0;

   procedure Check (Cond : Boolean; Msg : String);
   function Orders_Equal (A, B : Order_DTO) return Boolean;
   function Approx_Equal
     (A, B : Interfaces.IEEE_Float_64;
      Tol  : Interfaces.IEEE_Float_64 := 1.0E-12) return Boolean;
   procedure Decode_Error_JSON
     (Body_Bytes  : Octet_Array;
      Code_Out    : out String;
      Code_Len    : out Byte_Count;
      Offset_Out  : out Interfaces.Unsigned_64;
      Field_Out   : out Interfaces.Unsigned_64;
      OK          : out Boolean);
   procedure Test_Nested_Round_Trip;
   procedure Test_Boundary_Primitives_And_Subtypes;
   procedure Test_Strict_Schema;
   procedure Test_Truncation_Sweep;
   procedure Test_Deep_Nesting_Sweep;
   procedure Test_Buffer_Exhaustion_Sweep;
   procedure Test_Routing_And_Endpoint;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         Failures := Failures + 1;
      end if;
   end Check;

   function Approx_Equal
     (A, B : Interfaces.IEEE_Float_64;
      Tol  : Interfaces.IEEE_Float_64 := 1.0E-12) return Boolean
   is
      Diff  : constant Interfaces.IEEE_Float_64 := abs (A - B);
      Scale : constant Interfaces.IEEE_Float_64 :=
        Interfaces.IEEE_Float_64'Max (abs A, abs B);
   begin
      if Scale = 0.0 then
         return Diff = 0.0;
      end if;
      return Diff <= Tol * Interfaces.IEEE_Float_64'Max (1.0, Scale);
   end Approx_Equal;

   function Orders_Equal (A, B : Order_DTO) return Boolean is
   begin
      if A.Id /= B.Id
        or else not Name_Strings.Equals (A.Customer, B.Customer)
        or else A.Port /= B.Port
        or else A.Priority /= B.Priority
        or else not Approx_Equal (A.Amount, B.Amount)
        or else A.Expedited /= B.Expedited
        or else A.Has_Shipping /= B.Has_Shipping
        or else A.Tag_Count /= B.Tag_Count
      then
         return False;
      end if;

      if A.Has_Shipping then
         if not Name_Strings.Equals (A.Shipping.City, B.Shipping.City)
           or else A.Shipping.Zip /= B.Shipping.Zip
         then
            return False;
         end if;
      end if;

      for I in 1 .. A.Tag_Count loop
         if A.Tags (I) /= B.Tags (I) then
            return False;
         end if;
      end loop;

      return True;
   end Orders_Equal;

   procedure Decode_Error_JSON
     (Body_Bytes  : Octet_Array;
      Code_Out    : out String;
      Code_Len    : out Byte_Count;
      Offset_Out  : out Interfaces.Unsigned_64;
      Field_Out   : out Interfaces.Unsigned_64;
      OK          : out Boolean)
   is
      St    : Decoder_State;
      Stat  : Bind_Status;
      Has_F : Boolean;
      K     : Byte_Span;
   begin
      Code_Out   := [others => ' '];
      Code_Len   := 0;
      Offset_Out := 0;
      Field_Out  := 0;
      OK         := False;

      Initialize (St, Body_Bytes);
      Begin_Object (Body_Bytes, St, Stat);
      if not Is_OK (Stat) then
         return;
      end if;

      loop
         Next_Object_Field (Body_Bytes, St, Has_F, K, Stat);
         if not Is_OK (Stat) then
            return;
         end if;
         exit when not Has_F;

         if Key_Equals (Body_Bytes, K, "error") then
            Decode_String (Body_Bytes, St, Code_Out, Code_Len, Stat);
         elsif Key_Equals (Body_Bytes, K, "offset") then
            Decode_UInt64 (Body_Bytes, St, Offset_Out, Stat);
         elsif Key_Equals (Body_Bytes, K, "field_index") then
            Decode_UInt64 (Body_Bytes, St, Field_Out, Stat);
         else
            return;
         end if;

         if not Is_OK (Stat) then
            return;
         end if;
      end loop;

      Finish_Document (Body_Bytes, St, Stat);
      OK := Is_OK (Stat);
   end Decode_Error_JSON;

   procedure Test_Nested_Round_Trip is
      Ord, Dec : Order_DTO;
      Buf      : Octet_Array (1 .. 512) := [others => 16#AA#];
      Len      : Byte_Count;
      Stat     : Bind_Status;
      --  UTF-8 for e-acute (C3 A9), euro (E2 82 AC), rocket (F0 9F 9A 80).
      UTF8_Val : constant Octet_Array (1 .. 9) :=
        [16#C3#, 16#A9#, 16#E2#, 16#82#, 16#AC#,
         16#F0#, 16#9F#, 16#9A#, 16#80#];
      Esc_Str  : constant String :=
        "a""b\c" & ASCII.BS & ASCII.FF & ASCII.LF & ASCII.CR & ASCII.HT
        & ASCII.NUL & ASCII.SOH & ASCII.US;
      Sur_JSON : constant Octet_Array :=
        From_String ("""\uD83D\uDE80""");
      Sur_Out  : Octet_Array (1 .. 16);
      Sur_Len  : Byte_Count;
      St       : Decoder_State;
   begin
      --  Case 1: Shipping present, 8 tags, all RFC 8259 control escapes.
      Ord := Default_Order;
      Ord.Id := 42_000_000_001;
      Name_Strings.From_String (Esc_Str, Ord.Customer, Stat);
      Check (Is_OK (Stat), "rt1 customer");
      Ord.Port      := 8443;
      Ord.Priority  := 200;
      Ord.Amount    := 1234.5678;
      Ord.Expedited := True;
      Ord.Has_Shipping := True;
      Name_Strings.From_Bytes (UTF8_Val, Ord.Shipping.City, Stat);
      Check (Is_OK (Stat), "rt1 city utf8");
      Ord.Shipping.Zip := 10_001;
      Ord.Tag_Count := 8;
      Ord.Tags := [1, -2, 3, -4, 5, -6, 7, Interfaces.Integer_64'Last];

      Order_Codec.Encode (Ord, Buf, Len, Stat);
      Check (Is_OK (Stat) and then Len > 0, "rt1 encode");
      Check (Buf (Len + 1) = 16#AA#, "rt1 sentinel untouched");

      Order_Codec.Decode (Buf (1 .. Len), Dec, Stat);
      Check (Is_OK (Stat), "rt1 decode");
      Check (Orders_Equal (Ord, Dec), "rt1 structural equality");

      --  Case 2: Shipping null, empty tags array.
      Ord := Default_Order;
      Ord.Id := -999;
      Name_Strings.From_String ("Alice", Ord.Customer, Stat);
      Check (Is_OK (Stat), "rt2 customer");
      Ord.Port         := 1;
      Ord.Priority     := 0;
      Ord.Amount       := 0.0;
      Ord.Expedited    := False;
      Ord.Has_Shipping := False;
      Ord.Tag_Count    := 0;

      Order_Codec.Encode (Ord, Buf, Len, Stat);
      Check (Is_OK (Stat), "rt2 encode");
      Order_Codec.Decode (Buf (1 .. Len), Dec, Stat);
      Check (Is_OK (Stat), "rt2 decode");
      Check (Orders_Equal (Ord, Dec), "rt2 structural equality");

      --  Case 3: Surrogate-pair JSON decodes to exact 4-byte UTF-8 rocket.
      Initialize (St, Sur_JSON);
      Decode_String_Bytes (Sur_JSON, St, Sur_Out, Sur_Len, Stat);
      Check (Is_OK (Stat) and then Sur_Len = 4
             and then Sur_Out (1) = 16#F0#
             and then Sur_Out (2) = 16#9F#
             and then Sur_Out (3) = 16#9A#
             and then Sur_Out (4) = 16#80#,
             "surrogate pair decode to UTF-8 rocket");
   end Test_Nested_Round_Trip;

   procedure Test_Boundary_Primitives_And_Subtypes is
      St     : Decoder_State;
      WS     : Writer_State;
      Stat   : Bind_Status;
      I64    : Interfaces.Integer_64;
      U64    : Interfaces.Unsigned_64;
      F64    : Interfaces.IEEE_Float_64;
      F64_RT : Interfaces.IEEE_Float_64;
      Port   : Port_Number;
      Prio   : Priority_Byte;
      OB     : Optional_Bool;
      OI     : Optional_Int64;
      OU     : Optional_UInt64;
      OF64   : Optional_Float64;
      Buf    : Octet_Array (1 .. 64);
      Len    : Byte_Count;
      S_Buf  : String (10 .. 14);
      B_Buf  : Octet_Array (5 .. 9);
      Bad_U8 : constant Octet_Array (1 .. 2) := [16#C3#, 16#28#];
      Guard  : Octet_Array (1 .. 16) := [others => 16#AA#];

      procedure Check_Float_RT
        (Val : Interfaces.IEEE_Float_64; Label : String);
      procedure Check_Float_RT
        (Val : Interfaces.IEEE_Float_64; Label : String)
      is
      begin
         Initialize (WS, Buf);
         Write_Float64 (WS, Buf, Val, Stat);
         Check (Is_OK (Stat), Label & " write");
         Finalize (WS, Buf, Len, Stat);
         Check (Is_OK (Stat), Label & " finalize");
         Initialize (St, Buf (1 .. Len));
         Decode_Float64 (Buf (1 .. Len), St, F64_RT, Stat);
         Check (Is_OK (Stat), Label & " decode");
         Check (Approx_Equal (Val, F64_RT, 1.0E-14), Label & " rt equal");
      end Check_Float_RT;

   begin
      --  Int64 boundaries
      declare
         J_Min : constant Octet_Array := From_String ("-9223372036854775808");
         J_Max : constant Octet_Array := From_String ("9223372036854775807");
         J_UM  : constant Octet_Array := From_String ("18446744073709551615");
      begin
         Initialize (St, J_Min);
         Decode_Int64 (J_Min, St, I64, Stat);
         Check (Is_OK (Stat) and then I64 = Interfaces.Integer_64'First,
                "i64 min");
         Initialize (St, J_Max);
         Decode_Int64 (J_Max, St, I64, Stat);
         Check (Is_OK (Stat) and then I64 = Interfaces.Integer_64'Last,
                "i64 max");
         Initialize (St, J_UM);
         Decode_UInt64 (J_UM, St, U64, Stat);
         Check (Is_OK (Stat) and then U64 = Interfaces.Unsigned_64'Last,
                "u64 max");
      end;

      --  Tight signed & modular subtype rejection without Constraint_Error
      declare
         P0     : constant Octet_Array := From_String ("0");
         P1     : constant Octet_Array := From_String ("1");
         P65535 : constant Octet_Array := From_String ("65535");
         P65536 : constant Octet_Array := From_String ("65536");
         M_Neg  : constant Octet_Array := From_String ("-1");
         M_255  : constant Octet_Array := From_String ("255");
         M_256  : constant Octet_Array := From_String ("256");
         Frac   : constant Octet_Array := From_String ("1.5");
         Exp_N  : constant Octet_Array := From_String ("1e2");
         Str_V  : constant Octet_Array := From_String ("""abc""");
      begin
         Initialize (St, P0);
         Decode_Port (P0, St, Port, Stat);
         Check (Stat.Error = Error_Number_Overflow, "port 0 rejected");
         Initialize (St, P1);
         Decode_Port (P1, St, Port, Stat);
         Check (Is_OK (Stat) and then Port = 1, "port 1 ok");
         Initialize (St, P65535);
         Decode_Port (P65535, St, Port, Stat);
         Check (Is_OK (Stat) and then Port = 65_535, "port 65535 ok");
         Initialize (St, P65536);
         Decode_Port (P65536, St, Port, Stat);
         Check (Stat.Error = Error_Number_Overflow, "port 65536 rejected");

         Initialize (St, M_Neg);
         Decode_Priority (M_Neg, St, Prio, Stat);
         Check (Stat.Error = Error_Number_Overflow, "prio -1 rejected");
         Initialize (St, M_255);
         Decode_Priority (M_255, St, Prio, Stat);
         Check (Is_OK (Stat) and then Prio = 255, "prio 255 ok");
         Initialize (St, M_256);
         Decode_Priority (M_256, St, Prio, Stat);
         Check (Stat.Error = Error_Number_Overflow, "prio 256 rejected");

         Initialize (St, Frac);
         Decode_Int64 (Frac, St, I64, Stat);
         Check (Stat.Error = Error_Type_Mismatch, "frac on int64 mismatch");
         Initialize (St, Exp_N);
         Decode_Int64 (Exp_N, St, I64, Stat);
         Check (Stat.Error = Error_Type_Mismatch, "exp on int64 mismatch");
         Initialize (St, Str_V);
         Decode_Float64 (Str_V, St, F64, Stat);
         Check (Stat.Error = Error_Type_Mismatch, "str on float mismatch");
      end;

      --  Float64 round-trips & bounds
      Check_Float_RT (0.0, "f64 zero");
      Check_Float_RT (-0.0, "f64 neg zero");
      Check_Float_RT (-42.75, "f64 neg");
      Check_Float_RT (3.141592653589793, "f64 pi");
      Check_Float_RT (1.0E-300, "f64 tiny");
      Check_Float_RT (1.0E+300, "f64 huge");
      Check_Float_RT (Interfaces.IEEE_Float_64'Last, "f64 max");

      declare
         J_F : constant Octet_Array := From_String ("15.0");
      begin
         Initialize (St, J_F);
         Decode_Float64 (J_F, St, F64, Stat, Min => 0.0, Max => 10.0);
         Check (Stat.Error = Error_Number_Overflow, "f64 out of range");
      end;

      --  Optional scalars (null & present)
      declare
         J_Null : constant Octet_Array := From_String ("null");
         J_True : constant Octet_Array := From_String ("true");
         J_Neg  : constant Octet_Array := From_String ("-7");
         J_Pos  : constant Octet_Array := From_String ("99");
         J_Flt  : constant Octet_Array := From_String ("2.5");
      begin
         Initialize (St, J_Null);
         Decode_Optional_Bool (J_Null, St, OB, Stat);
         Check (Is_OK (Stat) and then not OB.Is_Present, "opt bool null");
         Initialize (St, J_True);
         Decode_Optional_Bool (J_True, St, OB, Stat);
         Check (Is_OK (Stat) and then OB.Is_Present and then OB.Value,
                "opt bool true");

         Initialize (St, J_Null);
         Decode_Optional_Int64 (J_Null, St, OI, Stat);
         Check (Is_OK (Stat) and then not OI.Is_Present, "opt i64 null");
         Initialize (St, J_Neg);
         Decode_Optional_Int64 (J_Neg, St, OI, Stat);
         Check (Is_OK (Stat) and then OI.Is_Present and then OI.Value = -7,
                "opt i64 -7");

         Initialize (St, J_Null);
         Decode_Optional_UInt64 (J_Null, St, OU, Stat);
         Check (Is_OK (Stat) and then not OU.Is_Present, "opt u64 null");
         Initialize (St, J_Pos);
         Decode_Optional_UInt64 (J_Pos, St, OU, Stat);
         Check (Is_OK (Stat) and then OU.Is_Present and then OU.Value = 99,
                "opt u64 99");

         Initialize (St, J_Null);
         Decode_Optional_Float64 (J_Null, St, OF64, Stat);
         Check (Is_OK (Stat) and then not OF64.Is_Present, "opt f64 null");
         Initialize (St, J_Flt);
         Decode_Optional_Float64 (J_Flt, St, OF64, Stat);
         Check (Is_OK (Stat) and then OF64.Is_Present
                and then Approx_Equal (OF64.Value, 2.5), "opt f64 2.5");
      end;

      --  Non-1 'First slices & 1-byte string overflow
      declare
         J5 : constant Octet_Array (20 .. 26) := From_String ("""hello""");
         J6 : constant Octet_Array := From_String ("""hello!""");
      begin
         Initialize (St, J5);
         Decode_String (J5, St, S_Buf, Len, Stat);
         Check (Is_OK (Stat) and then Len = 5 and then S_Buf = "hello",
                "non-1 slice Decode_String");
         Initialize (St, J5);
         Decode_String_Bytes (J5, St, B_Buf, Len, Stat);
         Check (Is_OK (Stat) and then Len = 5
                and then To_String (B_Buf) = "hello",
                "non-1 slice Decode_String_Bytes");
         Initialize (St, J6);
         Decode_String (J6, St, S_Buf, Len, Stat);
         Check (Stat.Error = Error_String_Overflow, "string 1-byte overflow");
      end;

      --  Invalid UTF-8 rejected on encode, leaving buffer untouched
      Initialize (WS, Guard);
      Write_String_Bytes (WS, Guard, Bad_U8, Stat);
      Check (Stat.Error = Error_Invalid_UTF8, "invalid UTF-8 rejected");
      Check ((for all B of Guard => B = 16#AA#), "invalid UTF-8 untouched");
   end Test_Boundary_Primitives_And_Subtypes;

   procedure Test_Strict_Schema is
      Ord  : Order_DTO;
      Stat : Bind_Status;
      Opts : Bind_Options;

      Miss_Id : constant Octet_Array := From_String
        ("{""customer"":""a"",""port"":80,""priority"":1,""amount"":1.0}");
      Miss_Cust : constant Octet_Array := From_String
        ("{""id"":1,""port"":80,""priority"":1,""amount"":1.0}");
      Miss_Port : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""priority"":1,""amount"":1.0}");
      Miss_Prio : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""port"":80,""amount"":1.0}");
      Miss_Amt : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""port"":80,""priority"":1}");
      Unknown : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""port"":80,""priority"":1,"
         & """amount"":1.0,""extra"":{""nested"":[1,true,null,""x""]}}");
      Dup_Id : constant Octet_Array := From_String
        ("{""id"":1,""id"":2,""customer"":""a"",""port"":80,"
         & """priority"":1,""amount"":1.0}");
      Esc_Key : constant Octet_Array := From_String
        ("{""\u0069d"":77,""customer"":""a"",""port"":80,"
         & """priority"":1,""amount"":1.0}");
      Arr_Ov : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""port"":80,""priority"":1,"
         & """amount"":1.0,""tags"":[1,2,3,4,5,6,7,8,9]}");
      Trail : constant Octet_Array := From_String
        ("{""id"":1,""customer"":""a"",""port"":80,"
         & """priority"":1,""amount"":1.0} 123");
      Empty_In : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      Order_Codec.Decode (Miss_Id, Ord, Stat);
      Check (Stat.Error = Error_Missing_Required_Field
             and then Stat.Field_Index = 1, "missing id idx=1");
      Order_Codec.Decode (Miss_Cust, Ord, Stat);
      Check (Stat.Error = Error_Missing_Required_Field
             and then Stat.Field_Index = 2, "missing customer idx=2");
      Order_Codec.Decode (Miss_Port, Ord, Stat);
      Check (Stat.Error = Error_Missing_Required_Field
             and then Stat.Field_Index = 3, "missing port idx=3");
      Order_Codec.Decode (Miss_Prio, Ord, Stat);
      Check (Stat.Error = Error_Missing_Required_Field
             and then Stat.Field_Index = 4, "missing priority idx=4");
      Order_Codec.Decode (Miss_Amt, Ord, Stat);
      Check (Stat.Error = Error_Missing_Required_Field
             and then Stat.Field_Index = 5, "missing amount idx=5");

      --  Unknown field strict vs permissive
      Order_Codec.Decode (Unknown, Ord, Stat);
      Check (Stat.Error = Error_Unknown_Field, "unknown strict rejected");
      Opts := Default_Bind_Options;
      Opts.Allow_Unknown_Fields := True;
      Order_Codec.Decode (Unknown, Ord, Stat, Opts);
      Check (Is_OK (Stat) and then Ord.Id = 1, "unknown allowed skipped");

      --  Duplicate field strict vs permissive (last-wins)
      Order_Codec.Decode (Dup_Id, Ord, Stat);
      Check (Stat.Error = Error_Duplicate_Field
             and then Stat.Field_Index = 1, "dup strict rejected");
      Opts := Default_Bind_Options;
      Opts.Allow_Duplicate_Fields := True;
      Order_Codec.Decode (Dup_Id, Ord, Stat, Opts);
      Check (Is_OK (Stat) and then Ord.Id = 2, "dup allowed last-wins");

      --  Escaped object key
      Order_Codec.Decode (Esc_Key, Ord, Stat);
      Check (Is_OK (Stat) and then Ord.Id = 77, "escaped key \u0069d");

      --  Array overflow
      Order_Codec.Decode (Arr_Ov, Ord, Stat);
      Check (Stat.Error = Error_Array_Overflow, "array overflow 9 > 8");

      --  Trailing data & empty input
      Order_Codec.Decode (Trail, Ord, Stat);
      Check (Stat.Error = Error_Trailing_Data, "trailing data rejected");
      Order_Codec.Decode (Empty_In, Ord, Stat);
      Check (not Is_OK (Stat), "empty input rejected");
   end Test_Strict_Schema;

   procedure Test_Truncation_Sweep is
      Ord, Dec : Order_DTO;
      Buf      : Octet_Array (1 .. 512);
      Len      : Byte_Count;
      Stat     : Bind_Status;
   begin
      Ord := Default_Order;
      Ord.Id := 123;
      Name_Strings.From_String ("TruncateTest", Ord.Customer, Stat);
      Check (Is_OK (Stat), "trunc setup customer");
      Ord.Port         := 443;
      Ord.Priority     := 5;
      Ord.Amount       := 99.95;
      Ord.Has_Shipping := True;
      Name_Strings.From_String ("Boston", Ord.Shipping.City, Stat);
      Check (Is_OK (Stat), "trunc setup city");
      Ord.Shipping.Zip := 2110;
      Ord.Tag_Count    := 3;
      Ord.Tags (1 .. 3) := [7, 8, 9];

      Order_Codec.Encode (Ord, Buf, Len, Stat);
      Check (Is_OK (Stat) and then Len > 0, "trunc encode");

      for K in 0 .. Len - 1 loop
         Order_Codec.Decode (Buf (1 .. K), Dec, Stat);
         Check (not Is_OK (Stat),
                "trunc prefix failed k=" & Byte_Count'Image (K));
         Check (Orders_Equal (Dec, Default_Order),
                "trunc default restored k=" & Byte_Count'Image (K));
      end loop;
   end Test_Truncation_Sweep;

   procedure Test_Deep_Nesting_Sweep is
      Depth_Lim : constant Depth_Limit := 16;
      Obj_Buf   : Octet_Array (1 .. 128) := [others => Character'Pos (' ')];
      Arr_Buf   : Octet_Array (1 .. 128) := [others => Character'Pos (' ')];
      Pos       : Positive := 1;
      St        : Decoder_State;
      WS        : Writer_State;
      W_Buf     : Octet_Array (1 .. 64) := [others => 16#AA#];
      Stat      : Bind_Status;
      Opts      : Bind_Options := Default_Bind_Options;
   begin
      Opts.Max_Depth := Depth_Lim;

      --  Build Depth_Lim + 1 nested objects and nested arrays.
      for I in 1 .. Depth_Lim + 1 loop
         Obj_Buf (Pos) := Character'Pos ('{');
         Arr_Buf (Pos) := Character'Pos ('[');
         Pos := Pos + 1;
      end loop;
      for I in 1 .. Depth_Lim + 1 loop
         Obj_Buf (Pos) := Character'Pos ('}');
         Arr_Buf (Pos) := Character'Pos (']');
         Pos := Pos + 1;
      end loop;

      --  Decoder object nesting exceeds Max_Depth
      Initialize (St, Obj_Buf (1 .. Pos - 1), Opts);
      for I in 1 .. Depth_Lim + 1 loop
         Begin_Object (Obj_Buf (1 .. Pos - 1), St, Stat);
         if I <= Depth_Lim then
            Check (Is_OK (Stat), "deep obj ok at" & Natural'Image (I));
            if I < Depth_Lim + 1 then
               declare
                  Has_F : Boolean;
                  K     : Byte_Span;
               begin
                  --  Skip opening key: test arrays cleanly below; for object
                  --  JSON without keys, expect malformed or max depth.
                  Next_Object_Field
                    (Obj_Buf (1 .. Pos - 1), St, Has_F, K, Stat);
                  exit when not Is_OK (Stat);
               end;
            end if;
         end if;
      end loop;

      --  Decoder array nesting exceeds Max_Depth cleanly
      Initialize (St, Arr_Buf (1 .. Pos - 1), Opts);
      for I in 1 .. Depth_Lim + 1 loop
         Begin_Array (Arr_Buf (1 .. Pos - 1), St, Stat);
         if I <= Depth_Lim then
            Check (Is_OK (Stat), "deep arr ok at" & Natural'Image (I));
         else
            Check (Stat.Error = Error_Max_Depth_Exceeded,
                   "deep arr rejected at Max_Depth+1");
         end if;
      end loop;

      --  Writer object & array max depth check
      Initialize (WS, W_Buf, Max_Depth => Depth_Lim);
      for I in 1 .. Depth_Lim loop
         Begin_Array (WS, W_Buf, Stat);
         Check (Is_OK (Stat), "wr deep arr ok" & Natural'Image (I));
      end loop;
      declare
         Saved : constant Octet_Array := W_Buf;
      begin
         Begin_Array (WS, W_Buf, Stat);
         Check (Stat.Error = Error_Max_Depth_Exceeded,
                "wr arr max depth rejected");
         Check (W_Buf = Saved, "wr arr max depth untouched");
      end;
   end Test_Deep_Nesting_Sweep;

   procedure Test_Buffer_Exhaustion_Sweep is
      Ord, Dec  : Order_DTO;
      Exact_Len : Byte_Count;
      Stat      : Bind_Status;
      Bad_Ord   : Order_DTO;
      Bad_UTF8  : constant Octet_Array (1 .. 2) := [16#C3#, 16#28#];
      Out_Buf   : Octet_Array (1 .. 256) := [others => 16#CC#];
      Written   : Byte_Count;
   begin
      Ord := Default_Order;
      Ord.Id := 99;
      Name_Strings.From_String ("BoundsCheck", Ord.Customer, Stat);
      Check (Is_OK (Stat), "buf setup customer");
      Ord.Port         := 8080;
      Ord.Priority     := 3;
      Ord.Amount       := 42.5;
      Ord.Has_Shipping := True;
      Name_Strings.From_String ("NYC", Ord.Shipping.City, Stat);
      Check (Is_OK (Stat), "buf setup city");
      Ord.Shipping.Zip := 10_001;
      Ord.Tag_Count    := 2;
      Ord.Tags (1 .. 2) := [11, 22];

      Order_Codec.Measure (Ord, Exact_Len, Stat);
      Check (Is_OK (Stat) and then Exact_Len > 0, "buf measure");

      for N in 0 .. Exact_Len - 1 loop
         declare
            Small : Octet_Array (1 .. N) := [others => 16#AA#];
         begin
            Order_Codec.Encode (Ord, Small, Written, Stat);
            Check (Stat.Error = Error_Buffer_Exhausted,
                   "buf exhausted n=" & Byte_Count'Image (N));
            Check (Written = 0, "buf written=0 n=" & Byte_Count'Image (N));
            Check ((for all B of Small => B = 16#AA#),
                   "buf untouched n=" & Byte_Count'Image (N));
         end;
      end loop;

      --  Exact fit with non-1 'First slice
      declare
         Exact : Octet_Array (50 .. 50 + Exact_Len - 1) := [others => 16#AA#];
      begin
         Order_Codec.Encode (Ord, Exact, Written, Stat);
         Check (Is_OK (Stat) and then Written = Exact_Len,
                "buf exact non-1 encode");
         Order_Codec.Decode (Exact, Dec, Stat);
         Check (Is_OK (Stat) and then Orders_Equal (Ord, Dec),
                "buf exact non-1 round-trip");
      end;

      --  Invalid UTF-8 inside nested field leaves Output untouched
      Bad_Ord := Ord;
      Name_Strings.From_Bytes (Bad_UTF8, Bad_Ord.Shipping.City, Stat);
      Check (Is_OK (Stat), "bad utf8 stored in bounded string");
      Order_Codec.Encode (Bad_Ord, Out_Buf, Written, Stat);
      Check (Stat.Error = Error_Invalid_UTF8, "bad utf8 encode rejected");
      Check (Written = 0, "bad utf8 written=0");
      Check ((for all B of Out_Buf => B = 16#CC#),
             "bad utf8 output untouched");
   end Test_Buffer_Exhaustion_Sweep;

   procedure Test_Routing_And_Endpoint is
      CT_JSON  : constant Octet_Array := From_String ("application/json");
      CT_Param : constant Octet_Array :=
        From_String ("  APPLICATION/JSON ; charset=utf-8");
      CT_Tab   : constant Octet_Array := From_String ("application/json"
                                                      & ASCII.HT);
      CT_Plain : constant Octet_Array := From_String ("text/plain");
      CT_Bad   : constant Octet_Array := From_String ("application/jsonp");
      CT_Empty : constant Octet_Array (1 .. 0) := [others => 0];

      Good_Req : constant Octet_Array := From_String
        ("{""id"":7,""customer"":""Ada"",""port"":443,"
         & """priority"":1,""amount"":12.5}");
      Bad_JSON : constant Octet_Array := From_String ("{broken");
      Miss_Req : constant Octet_Array := From_String
        ("{""id"":7,""port"":443,""priority"":1,""amount"":12.5}");
      OOR_Req  : constant Octet_Array := From_String
        ("{""id"":7,""customer"":""Ada"",""port"":99999,"
         & """priority"":1,""amount"":12.5}");
      Neg_Req  : constant Octet_Array := From_String
        ("{""id"":7,""customer"":""Ada"",""port"":443,"
         & """priority"":1,""amount"":-5.0}");

      Resp_Buf  : Octet_Array (1 .. 256);
      Resp_Len  : Byte_Count;
      Res       : Route_Dispatch_Result;
      Resp_DTO  : Order_Response_DTO;
      Stat      : Bind_Status;
      St        : Decoder_State;
      Code_Buf  : String (1 .. 32);
      Code_Len  : Byte_Count;
      Off_Val   : Interfaces.Unsigned_64;
      Fld_Val   : Interfaces.Unsigned_64;
      Err_OK    : Boolean;
      Tiny_Buf  : Octet_Array (1 .. 10) := [others => 16#BB#];
   begin
      --  Content-Type checks
      Check (Is_JSON_Content_Type (CT_JSON), "ct json");
      Check (Is_JSON_Content_Type (CT_Param), "ct json upper+param");
      Check (Is_JSON_Content_Type (CT_Tab), "ct json tab");
      Check (not Is_JSON_Content_Type (CT_Plain), "ct plain rejected");
      Check (not Is_JSON_Content_Type (CT_Bad), "ct jsonp rejected");
      Check (not Is_JSON_Content_Type (CT_Empty), "ct empty rejected");

      --  201 Created
      Order_Endpoint.Dispatch (Good_Req, CT_Param, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_OK
             and then Res.HTTP_Status = HTTP_201_Created
             and then Resp_Len > 0, "ep 201");
      Initialize (St, Resp_Buf (1 .. Resp_Len));
      Decode_Order_Response (Resp_Buf (1 .. Resp_Len), St, Resp_DTO, Stat);
      Check (Is_OK (Stat) and then Resp_DTO.Accepted
             and then Resp_DTO.Order_Id = 7
             and then Approx_Equal (Resp_DTO.Total, 12.5)
             and then Name_Strings.Equals_String (Resp_DTO.Note, "created"),
             "ep 201 body");

      --  415 Unsupported Media Type
      Order_Endpoint.Dispatch (Good_Req, CT_Plain, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Unsupported_Media_Type
             and then Res.HTTP_Status = HTTP_415_Unsupported_Media_Type,
             "ep 415");
      Decode_Error_JSON
        (Resp_Buf (1 .. Resp_Len), Code_Buf, Code_Len, Off_Val, Fld_Val,
         Err_OK);
      Check (Err_OK and then Code_Buf (1 .. Code_Len) = "type_mismatch",
             "ep 415 body");

      --  400 Malformed JSON
      Order_Endpoint.Dispatch (Bad_JSON, CT_JSON, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Decode_Error
             and then Res.HTTP_Status = HTTP_400_Bad_Request,
             "ep 400");
      Decode_Error_JSON
        (Resp_Buf (1 .. Resp_Len), Code_Buf, Code_Len, Off_Val, Fld_Val,
         Err_OK);
      Check (Err_OK and then Code_Buf (1 .. Code_Len) = "malformed_json",
             "ep 400 body");

      --  422 Missing Required Field (field_index = 2)
      Order_Endpoint.Dispatch (Miss_Req, CT_JSON, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Decode_Error
             and then Res.HTTP_Status = HTTP_422_Unprocessable_Entity,
             "ep 422 missing");
      Decode_Error_JSON
        (Resp_Buf (1 .. Resp_Len), Code_Buf, Code_Len, Off_Val, Fld_Val,
         Err_OK);
      Check (Err_OK
             and then Code_Buf (1 .. Code_Len) = "missing_required_field"
             and then Fld_Val = 2,
             "ep 422 missing body");

      --  422 Out-of-range Port
      Order_Endpoint.Dispatch (OOR_Req, CT_JSON, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Decode_Error
             and then Res.HTTP_Status = HTTP_422_Unprocessable_Entity,
             "ep 422 oor port");
      Decode_Error_JSON
        (Resp_Buf (1 .. Resp_Len), Code_Buf, Code_Len, Off_Val, Fld_Val,
         Err_OK);
      Check (Err_OK and then Code_Buf (1 .. Code_Len) = "number_overflow",
             "ep 422 oor body");

      --  422 Handler Error (negative amount)
      Order_Endpoint.Dispatch (Neg_Req, CT_JSON, Resp_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Handler_Error
             and then Res.HTTP_Status = HTTP_422_Unprocessable_Entity,
             "ep 422 handler");
      Initialize (St, Resp_Buf (1 .. Resp_Len));
      Decode_Order_Response (Resp_Buf (1 .. Resp_Len), St, Resp_DTO, Stat);
      Check (Is_OK (Stat) and then not Resp_DTO.Accepted
             and then Name_Strings.Equals_String
                        (Resp_DTO.Note, "negative_amount"),
             "ep 422 handler body");

      --  500 Tiny Response Buffer (untouched)
      Order_Endpoint.Dispatch (Good_Req, CT_JSON, Tiny_Buf, Resp_Len, Res);
      Check (Res.Outcome = Dispatch_Encode_Error
             and then Res.HTTP_Status = HTTP_500_Internal_Server_Error
             and then Resp_Len = 0
             and then (for all B of Tiny_Buf => B = 16#BB#),
             "ep 500 tiny buffer untouched");
   end Test_Routing_And_Endpoint;

begin
   Test_Nested_Round_Trip;
   Test_Boundary_Primitives_And_Subtypes;
   Test_Strict_Schema;
   Test_Truncation_Sweep;
   Test_Deep_Nesting_Sweep;
   Test_Buffer_Exhaustion_Sweep;
   Test_Routing_And_Endpoint;

   if Failures = 0 then
      Put_Line ("ALL TESTS PASSED");
   else
      Put_Line ("FAILURES:" & Natural'Image (Failures));
      raise Program_Error with "test failures";
   end if;
end Test_JSON_Binder;
