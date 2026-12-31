--  Zero-allocation structured single-line JSON logger for Cloud Run / Cloud
--  Logging ingestion via stdout (SPARK_Mode => Off I/O shell).

with Interfaces;

package HTTP2_Webserver.Logger
  with SPARK_Mode => Off
is
   type Log_Severity is (Severity_INFO, Severity_WARNING, Severity_ERROR);

   Max_Log_Line_Bytes : constant := 4_096;
   subtype Log_Buffer is String (1 .. Max_Log_Line_Bytes);

   type Access_Log_Entry is record
      Severity       : Log_Severity          := Severity_INFO;
      Unix_Seconds   : Interfaces.Integer_64 := 0;
      Millis         : Natural               := 0;
      Method         : String (1 .. 32)      := [others => ' '];
      Method_Len     : Natural               := 0;
      Path           : String (1 .. 256)     := [others => ' '];
      Path_Len       : Natural               := 0;
      Status         : Natural               := 0;
      Latency_Ms     : Interfaces.Unsigned_64 := 0;
      Bytes_Sent     : Interfaces.Unsigned_64 := 0;
      Has_Request_ID : Boolean               := False;
      Request_ID     : String (1 .. 256)     := [others => ' '];
      Request_ID_Len : Natural               := 0;
      Has_Trace      : Boolean               := False;
      Trace          : String (1 .. 256)     := [others => ' '];
      Trace_Len      : Natural               := 0;
      Has_Trace_ID   : Boolean               := False;
      Trace_ID       : String (1 .. 32)      := [others => '0'];
      Has_Span_ID    : Boolean               := False;
      Span_ID        : String (1 .. 16)      := [others => '0'];
      Rate_Limited   : Boolean               := False;
      Retry_After    : Natural               := 0;
   end record;

   function Severity_For_Status (Status : Natural) return Log_Severity;

   procedure Format_UTC_Timestamp
     (Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Buf          : out String;
      Len          : out Natural);

   procedure Format_Access_Log
     (Entry_Item : Access_Log_Entry;
      Buf        : out Log_Buffer;
      Len        : out Natural);

   procedure Format_Event_Log
     (Severity     : Log_Severity;
      Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Event        : String;
      Message      : String;
      Buf          : out Log_Buffer;
      Len          : out Natural);

   procedure Log_Access (Entry_Item : Access_Log_Entry);

   procedure Log_Event
     (Severity : Log_Severity;
      Event    : String;
      Message  : String);

end HTTP2_Webserver.Logger;
