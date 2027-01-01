--  Pure SPARK Gold zero-allocation RFC 3339 UTC timestamp and RFC 8259
--  single-line JSON log formatter for Cloud Run / Cloud Logging ingestion.

with Interfaces;

package HTTP2_Webserver.Log_Format
  with Pure, SPARK_Mode => On
is
   type Log_Severity is (Severity_INFO, Severity_WARNING, Severity_ERROR);

   Max_Log_Line_Bytes : constant := 4_096;
   subtype Log_Buffer is String (1 .. Max_Log_Line_Bytes);
   subtype Log_Length is Natural range 0 .. Max_Log_Line_Bytes;

   type Access_Log_Entry is record
      Severity       : Log_Severity           := Severity_INFO;
      Unix_Seconds   : Interfaces.Integer_64  := 0;
      Millis         : Natural                := 0;
      Method         : String (1 .. 32)       := [others => ' '];
      Method_Len     : Natural                := 0;
      Path           : String (1 .. 256)      := [others => ' '];
      Path_Len       : Natural                := 0;
      Status         : Natural                := 0;
      Latency_Ms     : Interfaces.Unsigned_64 := 0;
      Bytes_Sent     : Interfaces.Unsigned_64 := 0;
      Has_Request_ID : Boolean                := False;
      Request_ID     : String (1 .. 256)      := [others => ' '];
      Request_ID_Len : Natural                := 0;
      Has_Trace      : Boolean                := False;
      Trace          : String (1 .. 256)      := [others => ' '];
      Trace_Len      : Natural                := 0;
      Has_Trace_ID   : Boolean                := False;
      Trace_ID       : String (1 .. 32)       := [others => '0'];
      Has_Span_ID    : Boolean                := False;
      Span_ID        : String (1 .. 16)       := [others => '0'];
      Rate_Limited   : Boolean                := False;
      Retry_After    : Natural                := 0;
   end record;

   function Severity_For_Status (Status : Natural) return Log_Severity
   is (if Status >= 500 then Severity_ERROR
       elsif Status >= 400 then Severity_WARNING
       else Severity_INFO);

   procedure Format_UTC_Timestamp
     (Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Buf          : out String;
      Len          : out Natural)
     with Post =>
       (if Buf'Length >= 24 then Len = 24 else Len = 0)
       and then Len <= Buf'Length;

   procedure Format_Access_Log
     (Entry_Item : Access_Log_Entry;
      Buf        : out Log_Buffer;
      Len        : out Natural)
     with Post => Len <= Max_Log_Line_Bytes;

   procedure Format_Event_Log
     (Severity     : Log_Severity;
      Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Event        : String;
      Message      : String;
      Buf          : out Log_Buffer;
      Len          : out Natural)
     with Post => Len <= Max_Log_Line_Bytes;

end HTTP2_Webserver.Log_Format;
