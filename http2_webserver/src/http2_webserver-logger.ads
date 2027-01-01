--  Thin stdout I/O shell wrapping pure SPARK Gold HTTP2_Webserver.Log_Format
--  (SPARK_Mode => Off).

with Interfaces;
with HTTP2_Webserver.Log_Format;

package HTTP2_Webserver.Logger
  with SPARK_Mode => Off
is
   subtype Log_Severity is HTTP2_Webserver.Log_Format.Log_Severity;

   function Severity_INFO return Log_Severity
     renames HTTP2_Webserver.Log_Format.Severity_INFO;
   function Severity_WARNING return Log_Severity
     renames HTTP2_Webserver.Log_Format.Severity_WARNING;
   function Severity_ERROR return Log_Severity
     renames HTTP2_Webserver.Log_Format.Severity_ERROR;
   function "=" (Left, Right : Log_Severity) return Boolean
     renames HTTP2_Webserver.Log_Format."=";

   Max_Log_Line_Bytes : constant :=
     HTTP2_Webserver.Log_Format.Max_Log_Line_Bytes;

   subtype Log_Buffer is HTTP2_Webserver.Log_Format.Log_Buffer;
   subtype Access_Log_Entry is HTTP2_Webserver.Log_Format.Access_Log_Entry;

   function Severity_For_Status (Status : Natural) return Log_Severity
     renames HTTP2_Webserver.Log_Format.Severity_For_Status;

   procedure Format_UTC_Timestamp
     (Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Buf          : out String;
      Len          : out Natural)
     renames HTTP2_Webserver.Log_Format.Format_UTC_Timestamp;

   procedure Format_Access_Log
     (Entry_Item : Access_Log_Entry;
      Buf        : out Log_Buffer;
      Len        : out Natural)
     renames HTTP2_Webserver.Log_Format.Format_Access_Log;

   procedure Format_Event_Log
     (Severity     : Log_Severity;
      Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Event        : String;
      Message      : String;
      Buf          : out Log_Buffer;
      Len          : out Natural)
     renames HTTP2_Webserver.Log_Format.Format_Event_Log;

   procedure Log_Access (Entry_Item : Access_Log_Entry);

   procedure Log_Event
     (Severity : Log_Severity;
      Event    : String;
      Message  : String);

end HTTP2_Webserver.Logger;
