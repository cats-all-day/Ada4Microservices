--  Pure SPARK Gold implementation of HTTP2_Webserver.Traceparent.

package body HTTP2_Webserver.Traceparent
  with SPARK_Mode => On
is
   subtype Nibble is Interfaces.Unsigned_8 range 0 .. 15;

   Hex_Chars : constant array (Nibble) of Character :=
     [0  => '0', 1  => '1', 2  => '2', 3  => '3',
      4  => '4', 5  => '5', 6  => '6', 7  => '7',
      8  => '8', 9  => '9', 10 => 'a', 11 => 'b',
      12 => 'c', 13 => 'd', 14 => 'e', 15 => 'f'];

   function Decode_Hex_Nibble (B : HTTP2.Types.Octet) return Nibble
     with Pre => Is_Lower_Hex_Byte (B);

   function Decode_Hex_Nibble (B : HTTP2.Types.Octet) return Nibble is
   begin
      if B >= Character'Pos ('0') and then B <= Character'Pos ('9') then
         return Nibble (B - Character'Pos ('0'));
      else
         return Nibble (10 + (B - Character'Pos ('a')));
      end if;
   end Decode_Hex_Nibble;

   procedure Decode_Hex_Byte
     (Hi   : HTTP2.Types.Octet;
      Lo   : HTTP2.Types.Octet;
      Val  : out HTTP2.Types.Octet;
      OK   : out Boolean);

   procedure Decode_Hex_Byte
     (Hi   : HTTP2.Types.Octet;
      Lo   : HTTP2.Types.Octet;
      Val  : out HTTP2.Types.Octet;
      OK   : out Boolean)
   is
   begin
      if Is_Lower_Hex_Byte (Hi) and then Is_Lower_Hex_Byte (Lo) then
         Val := Interfaces.Shift_Left (Decode_Hex_Nibble (Hi), 4)
                or Decode_Hex_Nibble (Lo);
         OK  := True;
      else
         Val := 0;
         OK  := False;
      end if;
   end Decode_Hex_Byte;

   procedure Parse
     (Raw : HTTP2.Types.Octet_Array;
      Ctx : out Trace_Context;
      OK  : out Boolean)
   is
      First    : Natural;
      Ver      : HTTP2.Types.Octet;
      Flags    : HTTP2.Types.Octet;
      Byte_Val : HTTP2.Types.Octet;
      Byte_OK  : Boolean;
      T_ID     : Trace_ID_Bytes := [others => 0];
      S_ID     : Span_ID_Bytes  := [others => 0];
   begin
      Ctx := Empty_Trace_Context;
      OK  := False;

      if Raw'Length /= Traceparent_Length then
         return;
      end if;

      First := Raw'First;

      --  Check hyphen positions: 0-based offsets 2, 35, 52.
      if Raw (First + 2) /= Character'Pos ('-')
        or else Raw (First + 35) /= Character'Pos ('-')
        or else Raw (First + 52) /= Character'Pos ('-')
      then
         return;
      end if;

      --  Version: strictly 00 (rejects ff and all other versions).
      Decode_Hex_Byte (Raw (First), Raw (First + 1), Ver, Byte_OK);
      if not Byte_OK or else Ver /= Version_00 then
         return;
      end if;

      --  Trace-ID: 16 bytes (32 lowercase hex chars at offsets 3 .. 34).
      for I in 1 .. Trace_ID_Bytes_Len loop
         Decode_Hex_Byte
           (Raw (First + 3 + (2 * (I - 1))),
            Raw (First + 3 + (2 * (I - 1) + 1)),
            Byte_Val,
            Byte_OK);
         if not Byte_OK then
            return;
         end if;
         T_ID (I) := Byte_Val;
      end loop;

      if Is_All_Zero (T_ID) then
         return;
      end if;

      --  Parent-ID: 8 bytes (16 lowercase hex chars at offsets 36 .. 51).
      for I in 1 .. Span_ID_Bytes_Len loop
         Decode_Hex_Byte
           (Raw (First + 36 + (2 * (I - 1))),
            Raw (First + 36 + (2 * (I - 1) + 1)),
            Byte_Val,
            Byte_OK);
         if not Byte_OK then
            return;
         end if;
         S_ID (I) := Byte_Val;
      end loop;

      if Is_All_Zero (S_ID) then
         return;
      end if;

      --  Trace-Flags: 1 byte (2 lowercase hex chars at offsets 53 .. 54).
      Decode_Hex_Byte (Raw (First + 53), Raw (First + 54), Flags, Byte_OK);
      if not Byte_OK then
         return;
      end if;

      Ctx :=
        (Valid     => True,
         Version   => Ver,
         Trace_ID  => T_ID,
         Parent_ID => S_ID,
         Flags     => Flags);
      OK := True;
   end Parse;

   procedure Parse_String
     (Raw : String;
      Ctx : out Trace_Context;
      OK  : out Boolean)
   is
   begin
      Ctx := Empty_Trace_Context;
      OK  := False;
      if Raw'Length /= Traceparent_Length then
         return;
      end if;

      declare
         Buf : HTTP2.Types.Octet_Array (1 .. Traceparent_Length);
      begin
         for I in 1 .. Traceparent_Length loop
            Buf (I) :=
              HTTP2.Types.Octet
                (Character'Pos (Raw (Raw'First + (I - 1))));
         end loop;

         Parse (Buf, Ctx, OK);
      end;
   end Parse_String;

   procedure Make_Root
     (Trace_Entropy : Trace_ID_Bytes;
      Span_Entropy  : Span_ID_Bytes;
      Flags         : HTTP2.Types.Octet := Flag_Sampled;
      Ctx           : out Trace_Context)
   is
      T_ID : Trace_ID_Bytes := Trace_Entropy;
      S_ID : Span_ID_Bytes  := Span_Entropy;
   begin
      if Is_All_Zero (T_ID) then
         T_ID (Trace_ID_Bytes_Len) := 1;
      end if;
      if Is_All_Zero (S_ID) then
         S_ID (Span_ID_Bytes_Len) := 1;
      end if;

      Ctx :=
        (Valid     => True,
         Version   => Version_00,
         Trace_ID  => T_ID,
         Parent_ID => S_ID,
         Flags     => Flags);
   end Make_Root;

   procedure Make_Child
     (Parent       : Trace_Context;
      Span_Entropy : Span_ID_Bytes;
      Child        : out Trace_Context)
   is
      S_ID : Span_ID_Bytes := Span_Entropy;
   begin
      if Is_All_Zero (S_ID) then
         S_ID (Span_ID_Bytes_Len) := 1;
      end if;

      Child :=
        (Valid     => True,
         Version   => Version_00,
         Trace_ID  => Parent.Trace_ID,
         Parent_ID => S_ID,
         Flags     => Parent.Flags);
   end Make_Child;

   procedure Format_Trace_ID
     (Ctx    : Trace_Context;
      Output : out Trace_ID_Hex)
   is
      B : HTTP2.Types.Octet;
   begin
      Output := [others => '0'];
      for I in 1 .. Trace_ID_Bytes_Len loop
         B := Ctx.Trace_ID (I);
         Output (2 * I - 1) :=
           Hex_Chars (Nibble (Interfaces.Shift_Right (B, 4)));
         Output (2 * I)     := Hex_Chars (Nibble (B and 16#0F#));
         pragma Loop_Invariant
           (for all K in 1 .. 2 * I => Is_Lower_Hex_Char (Output (K)));
      end loop;
   end Format_Trace_ID;

   procedure Format_Span_ID
     (Ctx    : Trace_Context;
      Output : out Span_ID_Hex)
   is
      B : HTTP2.Types.Octet;
   begin
      Output := [others => '0'];
      for I in 1 .. Span_ID_Bytes_Len loop
         B := Ctx.Parent_ID (I);
         Output (2 * I - 1) :=
           Hex_Chars (Nibble (Interfaces.Shift_Right (B, 4)));
         Output (2 * I)     := Hex_Chars (Nibble (B and 16#0F#));
         pragma Loop_Invariant
           (for all K in 1 .. 2 * I => Is_Lower_Hex_Char (Output (K)));
      end loop;
   end Format_Span_ID;

   procedure Format
     (Ctx    : Trace_Context;
      Output : out Traceparent_String)
   is
      T_Hex : Trace_ID_Hex;
      S_Hex : Span_ID_Hex;
   begin
      Format_Trace_ID (Ctx, T_Hex);
      Format_Span_ID (Ctx, S_Hex);

      Output := [others => '0'];
      Output (1)  := '0';
      Output (2)  := '0';
      Output (3)  := '-';
      Output (4 .. 35) := T_Hex;
      Output (36) := '-';
      Output (37 .. 52) := S_Hex;
      Output (53) := '-';
      Output (54) :=
        Hex_Chars (Nibble (Interfaces.Shift_Right (Ctx.Flags, 4)));
      Output (55) := Hex_Chars (Nibble (Ctx.Flags and 16#0F#));
   end Format;

   procedure Inject_Header
     (Req : in out HTTP_Client.Types.Request_Spec;
      Ctx : Trace_Context;
      OK  : out Boolean)
   is
      use type HTTP_Client.Types.Client_Status;
      Val  : Traceparent_String;
      Stat : HTTP_Client.Types.Client_Status;
   begin
      if HTTP_Client.Types.Has_Header (Req.Headers, "traceparent") then
         OK := True;
         return;
      end if;

      Format (Ctx, Val);
      HTTP_Client.Types.Add_Header (Req, "traceparent", Val, Stat);
      OK := (Stat = HTTP_Client.Types.Status_OK);
   end Inject_Header;

   procedure Parse_Tracestate
     (Raw : HTTP2.Types.Octet_Array;
      TS  : out Bounded_Tracestate;
      OK  : out Boolean)
   is
      First_Idx : Natural;
      Last_Idx  : Natural;
      Trim_Len  : Natural;
   begin
      TS := Empty_Tracestate;
      OK := False;

      if Raw'Length = 0 then
         return;
      end if;

      First_Idx := Raw'First;
      Last_Idx  := Raw'Last;

      while First_Idx <= Last_Idx
        and then (Raw (First_Idx) = 16#20# or else Raw (First_Idx) = 16#09#)
      loop
         pragma Loop_Invariant (First_Idx >= Raw'First);
         pragma Loop_Invariant (Last_Idx = Raw'Last);
         pragma Loop_Variant (Increases => First_Idx);
         First_Idx := First_Idx + 1;
      end loop;

      if First_Idx > Last_Idx then
         return;
      end if;

      while Last_Idx > First_Idx
        and then (Raw (Last_Idx) = 16#20# or else Raw (Last_Idx) = 16#09#)
      loop
         pragma Loop_Invariant (First_Idx in Raw'Range);
         pragma Loop_Invariant (Last_Idx in First_Idx .. Raw'Last);
         pragma Loop_Variant (Decreases => Last_Idx);
         Last_Idx := Last_Idx - 1;
      end loop;

      Trim_Len := Last_Idx - First_Idx + 1;
      if Trim_Len > Max_Tracestate_Length then
         return;
      end if;

      for I in 0 .. Trim_Len - 1 loop
         declare
            B : constant HTTP2.Types.Octet := Raw (First_Idx + I);
         begin
            if not Is_Valid_Tracestate_Byte (B) then
               TS := Empty_Tracestate;
               return;
            end if;
            TS.Data (1 + I) := Character'Val (B);
         end;
         pragma Loop_Invariant
           (for all K in 1 .. 1 + I =>
              Is_Valid_Tracestate_Byte
                (HTTP2.Types.Octet (Character'Pos (TS.Data (K)))));
      end loop;

      TS.Length := Trim_Len;
      OK        := True;
   end Parse_Tracestate;

   procedure Parse_Tracestate_String
     (Raw : String;
      TS  : out Bounded_Tracestate;
      OK  : out Boolean)
   is
      First_Idx : Positive;
      Last_Idx  : Natural;
      Trim_Len  : Natural;
   begin
      TS := Empty_Tracestate;
      OK := False;

      if Raw'Length = 0 then
         return;
      end if;

      First_Idx := Raw'First;
      Last_Idx  := Raw'Last;

      while First_Idx <= Last_Idx
        and then (Raw (First_Idx) = ' '
                  or else Character'Pos (Raw (First_Idx)) = 9)
      loop
         pragma Loop_Invariant (First_Idx >= Raw'First);
         pragma Loop_Invariant (Last_Idx = Raw'Last);
         pragma Loop_Variant (Increases => First_Idx);
         if First_Idx = Last_Idx then
            return;
         end if;
         First_Idx := First_Idx + 1;
      end loop;

      while Last_Idx > First_Idx
        and then (Raw (Last_Idx) = ' '
                  or else Character'Pos (Raw (Last_Idx)) = 9)
      loop
         pragma Loop_Invariant (First_Idx in Raw'Range);
         pragma Loop_Invariant (Last_Idx in First_Idx .. Raw'Last);
         pragma Loop_Variant (Decreases => Last_Idx);
         Last_Idx := Last_Idx - 1;
      end loop;

      Trim_Len := Last_Idx - First_Idx + 1;
      if Trim_Len > Max_Tracestate_Length then
         return;
      end if;

      for I in 0 .. Trim_Len - 1 loop
         declare
            Ch : constant Character := Raw (First_Idx + I);
            B  : constant HTTP2.Types.Octet :=
              HTTP2.Types.Octet (Character'Pos (Ch));
         begin
            if not Is_Valid_Tracestate_Byte (B) then
               TS := Empty_Tracestate;
               return;
            end if;
            TS.Data (1 + I) := Ch;
         end;
         pragma Loop_Invariant
           (for all K in 1 .. 1 + I =>
              Is_Valid_Tracestate_Byte
                (HTTP2.Types.Octet (Character'Pos (TS.Data (K)))));
      end loop;

      TS.Length := Trim_Len;
      OK        := True;
   end Parse_Tracestate_String;

   procedure Inject_Tracestate_Header
     (Req : in out HTTP_Client.Types.Request_Spec;
      TS  : Bounded_Tracestate;
      OK  : out Boolean)
   is
      use type HTTP_Client.Types.Client_Status;
      Stat : HTTP_Client.Types.Client_Status;
   begin
      if HTTP_Client.Types.Has_Header (Req.Headers, "tracestate") then
         OK := True;
         return;
      end if;

      HTTP_Client.Types.Add_Header
        (Req, "tracestate", TS.Data (1 .. TS.Length), Stat);
      OK := (Stat = HTTP_Client.Types.Status_OK);
   end Inject_Tracestate_Header;

end HTTP2_Webserver.Traceparent;
