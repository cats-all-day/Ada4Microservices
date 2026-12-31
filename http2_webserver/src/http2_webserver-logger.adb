--  Implementation of HTTP2_Webserver.Logger (SPARK_Mode => Off).

with HTTP2_Webserver.POSIX;

package body HTTP2_Webserver.Logger
  with SPARK_Mode => Off
is
   use Interfaces;

   Hex_Digits : constant String := "0123456789abcdef";

   function Severity_Name (S : Log_Severity) return String;
   procedure Append_Raw
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      S   : String);
   procedure Append_Char
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      Ch  : Character);
   procedure Append_UInt64
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      Val : Unsigned_64);
   procedure Append_Fixed_Digits
     (Buf    : in out String;
      Pos    : in out Natural;
      Val    : Natural;
      Digits_Count : Positive);
   function Valid_UTF8_Seq_Len
     (S   : String;
      Idx : Positive) return Natural;
   procedure Append_JSON_Escaped
     (Buf     : in out Log_Buffer;
      Len     : in out Natural;
      Raw     : String;
      Reserve : Natural);

   function Severity_Name (S : Log_Severity) return String is
   begin
      case S is
         when Severity_INFO    => return "INFO";
         when Severity_WARNING => return "WARNING";
         when Severity_ERROR   => return "ERROR";
      end case;
   end Severity_Name;

   function Severity_For_Status (Status : Natural) return Log_Severity is
   begin
      if Status >= 500 then
         return Severity_ERROR;
      elsif Status >= 400 then
         return Severity_WARNING;
      else
         return Severity_INFO;
      end if;
   end Severity_For_Status;

   procedure Append_Raw
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      S   : String)
   is
   begin
      if S'Length = 0 or else Len >= Max_Log_Line_Bytes then
         return;
      end if;
      if S'Length > Max_Log_Line_Bytes - Len then
         return;
      end if;
      for I in 0 .. S'Length - 1 loop
         Buf (Len + 1 + I) := S (S'First + I);
      end loop;
      Len := Len + S'Length;
   end Append_Raw;

   procedure Append_Char
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      Ch  : Character)
   is
   begin
      if Len < Max_Log_Line_Bytes then
         Len := Len + 1;
         Buf (Len) := Ch;
      end if;
   end Append_Char;

   procedure Append_UInt64
     (Buf : in out Log_Buffer;
      Len : in out Natural;
      Val : Unsigned_64)
   is
      Tmp : String (1 .. 20) := [others => '0'];
      V   : Unsigned_64 := Val;
      Cnt : Natural := 0;
   begin
      if V = 0 then
         Append_Char (Buf, Len, '0');
         return;
      end if;
      while V > 0 and then Cnt < 20 loop
         Cnt := Cnt + 1;
         Tmp (Cnt) := Character'Val (Character'Pos ('0') + Natural (V mod 10));
         V := V / 10;
      end loop;
      for I in 0 .. Cnt - 1 loop
         Append_Char (Buf, Len, Tmp (Cnt - I));
      end loop;
   end Append_UInt64;

   procedure Append_Fixed_Digits
     (Buf          : in out String;
      Pos          : in out Natural;
      Val          : Natural;
      Digits_Count : Positive)
   is
      V : Natural := Val;
   begin
      for I in reverse 1 .. Digits_Count loop
         Buf (Buf'First + Pos + I - 1) :=
           Character'Val (Character'Pos ('0') + (V mod 10));
         V := V / 10;
      end loop;
      Pos := Pos + Digits_Count;
   end Append_Fixed_Digits;

   procedure Format_UTC_Timestamp
     (Unix_Seconds : Integer_64;
      Millis       : Natural;
      Buf          : out String;
      Len          : out Natural)
   is
      Sec_Per_Day : constant Integer_64 := 86_400;
      Clamped_Sec : constant Integer_64 :=
        (if Unix_Seconds < 0 then 0 else Unix_Seconds);
      Days        : constant Integer_64 := Clamped_Sec / Sec_Per_Day;
      Sec_Of_Day  : constant Natural := Natural (Clamped_Sec mod Sec_Per_Day);
      Hour        : constant Natural := Sec_Of_Day / 3_600;
      Minute      : constant Natural := (Sec_Of_Day mod 3_600) / 60;
      Second      : constant Natural := Sec_Of_Day mod 60;
      Ms          : constant Natural := Millis mod 1_000;

      --  Howard Hinnant's civil_from_days algorithm (exact integer math).
      Z   : constant Integer_64 := Days + 719_468;
      Era : constant Integer_64 :=
        (if Z >= 0 then Z else Z - 146_096) / 146_097;
      Doe : constant Integer_64 := Z - Era * 146_097;
      Yoe : constant Integer_64 :=
        (Doe - Doe / 1_460 + Doe / 36_524 - Doe / 146_096) / 365;
      Y0  : constant Integer_64 := Yoe + Era * 400;
      Doy : constant Integer_64 :=
        Doe - (365 * Yoe + Yoe / 4 - Yoe / 100);
      Mp  : constant Integer_64 := (5 * Doy + 2) / 153;
      D   : constant Natural := Natural (Doy - (153 * Mp + 2) / 5 + 1);
      M   : constant Natural := Natural (if Mp < 10 then Mp + 3 else Mp - 9);
      Y   : constant Integer_64 := (if M <= 2 then Y0 + 1 else Y0);
      Pos : Natural := 0;
   begin
      Buf := [others => ' '];
      Len := 0;
      if Buf'Length < 24 then
         return;
      end if;

      if Y >= 0 and then Y <= 9_999 then
         Append_Fixed_Digits (Buf, Pos, Natural (Y), 4);
      else
         Append_Fixed_Digits (Buf, Pos, 1970, 4);
      end if;
      Buf (Buf'First + Pos) := '-';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, M, 2);
      Buf (Buf'First + Pos) := '-';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, D, 2);
      Buf (Buf'First + Pos) := 'T';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, Hour, 2);
      Buf (Buf'First + Pos) := ':';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, Minute, 2);
      Buf (Buf'First + Pos) := ':';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, Second, 2);
      Buf (Buf'First + Pos) := '.';
      Pos := Pos + 1;
      Append_Fixed_Digits (Buf, Pos, Ms, 3);
      Buf (Buf'First + Pos) := 'Z';
      Pos := Pos + 1;
      Len := Pos;
   end Format_UTC_Timestamp;

   function Valid_UTF8_Seq_Len
     (S   : String;
      Idx : Positive) return Natural
   is
      B1 : constant Unsigned_8 := Unsigned_8 (Character'Pos (S (Idx)));
      B2, B3, B4 : Unsigned_8;
   begin
      if B1 >= 16#C2# and then B1 <= 16#DF# then
         if Idx + 1 <= S'Last then
            B2 := Unsigned_8 (Character'Pos (S (Idx + 1)));
            if B2 in 16#80# .. 16#BF# then
               return 2;
            end if;
         end if;
      elsif B1 >= 16#E0# and then B1 <= 16#EF# then
         if Idx + 2 <= S'Last then
            B2 := Unsigned_8 (Character'Pos (S (Idx + 1)));
            B3 := Unsigned_8 (Character'Pos (S (Idx + 2)));
            if B3 in 16#80# .. 16#BF#
              and then
                ((B1 = 16#E0# and then B2 in 16#A0# .. 16#BF#)
                 or else (B1 = 16#ED# and then B2 in 16#80# .. 16#9F#)
                 or else (B1 /= 16#E0# and then B1 /= 16#ED#
                          and then B2 in 16#80# .. 16#BF#))
            then
               return 3;
            end if;
         end if;
      elsif B1 >= 16#F0# and then B1 <= 16#F4# then
         if Idx + 3 <= S'Last then
            B2 := Unsigned_8 (Character'Pos (S (Idx + 1)));
            B3 := Unsigned_8 (Character'Pos (S (Idx + 2)));
            B4 := Unsigned_8 (Character'Pos (S (Idx + 3)));
            if B3 in 16#80# .. 16#BF#
              and then B4 in 16#80# .. 16#BF#
              and then
                ((B1 = 16#F0# and then B2 in 16#90# .. 16#BF#)
                 or else (B1 = 16#F4# and then B2 in 16#80# .. 16#8F#)
                 or else (B1 in 16#F1# .. 16#F3#
                          and then B2 in 16#80# .. 16#BF#))
            then
               return 4;
            end if;
         end if;
      end if;
      return 0;
   end Valid_UTF8_Seq_Len;

   procedure Append_JSON_Escaped
     (Buf     : in out Log_Buffer;
      Len     : in out Natural;
      Raw     : String;
      Reserve : Natural)
   is
      Idx     : Natural := Raw'First;
      Seq_Len : Natural;
      Code    : Natural;
      Limit   : constant Natural :=
        (if Reserve < Max_Log_Line_Bytes
         then Max_Log_Line_Bytes - Reserve
         else 0);
   begin
      if Len >= Limit then
         return;
      end if;
      Append_Char (Buf, Len, '"');

      while Idx <= Raw'Last loop
         Code := Character'Pos (Raw (Idx));
         if Code = Character'Pos ('"') then
            exit when Len + 2 >= Limit;
            Append_Char (Buf, Len, '\');
            Append_Char (Buf, Len, '"');
            Idx := Idx + 1;
         elsif Code = Character'Pos ('\') then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\\");
            Idx := Idx + 1;
         elsif Code = 8 then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\b");
            Idx := Idx + 1;
         elsif Code = 12 then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\f");
            Idx := Idx + 1;
         elsif Code = 10 then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\n");
            Idx := Idx + 1;
         elsif Code = 13 then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\r");
            Idx := Idx + 1;
         elsif Code = 9 then
            exit when Len + 2 >= Limit;
            Append_Raw (Buf, Len, "\t");
            Idx := Idx + 1;
         elsif Code < 16#20# or else Code = 16#7F# then
            exit when Len + 6 >= Limit;
            Append_Raw (Buf, Len, "\u00");
            Append_Char (Buf, Len, Hex_Digits (1 + (Code / 16)));
            Append_Char (Buf, Len, Hex_Digits (1 + (Code mod 16)));
            Idx := Idx + 1;
         elsif Code < 16#80# then
            exit when Len + 1 >= Limit;
            Append_Char (Buf, Len, Raw (Idx));
            Idx := Idx + 1;
         else
            Seq_Len := Valid_UTF8_Seq_Len (Raw, Idx);
            if Seq_Len > 0 then
               exit when Len + Seq_Len >= Limit;
               for K in 0 .. Seq_Len - 1 loop
                  Append_Char (Buf, Len, Raw (Idx + K));
               end loop;
               Idx := Idx + Seq_Len;
            else
               exit when Len + 6 >= Limit;
               Append_Raw (Buf, Len, "\u00");
               Append_Char (Buf, Len, Hex_Digits (1 + (Code / 16)));
               Append_Char (Buf, Len, Hex_Digits (1 + (Code mod 16)));
               Idx := Idx + 1;
            end if;
         end if;
      end loop;

      Append_Char (Buf, Len, '"');
   end Append_JSON_Escaped;

   procedure Format_Access_Log
     (Entry_Item : Access_Log_Entry;
      Buf        : out Log_Buffer;
      Len        : out Natural)
   is
      TS     : String (1 .. 24);
      TS_Len : Natural;
      M_Len  : constant Natural :=
        Natural'Min (Entry_Item.Method_Len, Entry_Item.Method'Length);
      P_Len  : constant Natural :=
        Natural'Min (Entry_Item.Path_Len, Entry_Item.Path'Length);
      R_Len  : constant Natural :=
        Natural'Min (Entry_Item.Request_ID_Len, Entry_Item.Request_ID'Length);
      T_Len  : constant Natural :=
        Natural'Min (Entry_Item.Trace_Len, Entry_Item.Trace'Length);
   begin
      Buf := [others => ' '];
      Len := 0;
      Format_UTC_Timestamp
        (Entry_Item.Unix_Seconds, Entry_Item.Millis, TS, TS_Len);

      Append_Raw (Buf, Len, "{""severity"":""");
      Append_Raw (Buf, Len, Severity_Name (Entry_Item.Severity));
      Append_Raw (Buf, Len, """,""timestamp"":""");
      Append_Raw (Buf, Len, TS (1 .. TS_Len));
      Append_Raw (Buf, Len, """,""method"":");
      Append_JSON_Escaped
        (Buf, Len, Entry_Item.Method (1 .. M_Len), Reserve => 256);
      Append_Raw (Buf, Len, ",""path"":");
      Append_JSON_Escaped
        (Buf, Len, Entry_Item.Path (1 .. P_Len), Reserve => 200);
      Append_Raw (Buf, Len, ",""status"":");
      Append_UInt64 (Buf, Len, Unsigned_64 (Entry_Item.Status));
      Append_Raw (Buf, Len, ",""latency_ms"":");
      Append_UInt64 (Buf, Len, Entry_Item.Latency_Ms);
      Append_Raw (Buf, Len, ",""bytes_sent"":");
      Append_UInt64 (Buf, Len, Entry_Item.Bytes_Sent);

      if Entry_Item.Has_Request_ID and then R_Len > 0 then
         Append_Raw (Buf, Len, ",""request_id"":");
         Append_JSON_Escaped
           (Buf, Len, Entry_Item.Request_ID (1 .. R_Len), Reserve => 128);
      end if;

      if Entry_Item.Has_Trace and then T_Len > 0 then
         Append_Raw (Buf, Len, ",""trace"":");
         Append_JSON_Escaped
           (Buf, Len, Entry_Item.Trace (1 .. T_Len), Reserve => 128);
      end if;

      if Entry_Item.Has_Trace_ID then
         Append_Raw (Buf, Len, ",""trace_id"":""");
         Append_Raw (Buf, Len, Entry_Item.Trace_ID);
         Append_Char (Buf, Len, '"');
      end if;

      if Entry_Item.Has_Span_ID then
         Append_Raw (Buf, Len, ",""span_id"":""");
         Append_Raw (Buf, Len, Entry_Item.Span_ID);
         Append_Char (Buf, Len, '"');
      end if;

      if Entry_Item.Rate_Limited then
         Append_Raw (Buf, Len, ",""event"":""rate_limited"",""retry_after"":");
         Append_UInt64 (Buf, Len, Unsigned_64 (Entry_Item.Retry_After));
      end if;

      Append_Char (Buf, Len, '}');
   end Format_Access_Log;

   procedure Format_Event_Log
     (Severity     : Log_Severity;
      Unix_Seconds : Integer_64;
      Millis       : Natural;
      Event        : String;
      Message      : String;
      Buf          : out Log_Buffer;
      Len          : out Natural)
   is
      TS     : String (1 .. 24);
      TS_Len : Natural;
   begin
      Buf := [others => ' '];
      Len := 0;
      Format_UTC_Timestamp (Unix_Seconds, Millis, TS, TS_Len);

      Append_Raw (Buf, Len, "{""severity"":""");
      Append_Raw (Buf, Len, Severity_Name (Severity));
      Append_Raw (Buf, Len, """,""timestamp"":""");
      Append_Raw (Buf, Len, TS (1 .. TS_Len));
      Append_Raw (Buf, Len, """,""event"":");
      Append_JSON_Escaped (Buf, Len, Event, Reserve => 128);
      Append_Raw (Buf, Len, ",""message"":");
      Append_JSON_Escaped (Buf, Len, Message, Reserve => 4);
      Append_Char (Buf, Len, '}');
   end Format_Event_Log;

   procedure Log_Access (Entry_Item : Access_Log_Entry) is
      Buf : Log_Buffer;
      Len : Natural;
   begin
      Format_Access_Log (Entry_Item, Buf, Len);
      if Len < Max_Log_Line_Bytes then
         Len := Len + 1;
         Buf (Len) := ASCII.LF;
      else
         Buf (Max_Log_Line_Bytes) := ASCII.LF;
      end if;
      POSIX.Write_Stdout (Buf, Len);
   end Log_Access;

   procedure Log_Event
     (Severity : Log_Severity;
      Event    : String;
      Message  : String)
   is
      Sec : Integer_64;
      Ms  : Natural;
      Buf : Log_Buffer;
      Len : Natural;
   begin
      POSIX.Current_Wall_Time (Sec, Ms);
      Format_Event_Log (Severity, Sec, Ms, Event, Message, Buf, Len);
      if Len < Max_Log_Line_Bytes then
         Len := Len + 1;
         Buf (Len) := ASCII.LF;
      else
         Buf (Max_Log_Line_Bytes) := ASCII.LF;
      end if;
      POSIX.Write_Stdout (Buf, Len);
   end Log_Event;

end HTTP2_Webserver.Logger;
