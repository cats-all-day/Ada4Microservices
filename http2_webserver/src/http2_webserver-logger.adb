--  Thin stdout I/O shell for HTTP2_Webserver.Logger (SPARK_Mode => Off).

with HTTP2_Webserver.POSIX;

package body HTTP2_Webserver.Logger
  with SPARK_Mode => Off
is
   procedure Write_Line
     (Buf : in out Log_Buffer;
      Len : in out Natural);

   procedure Write_Line
     (Buf : in out Log_Buffer;
      Len : in out Natural)
   is
   begin
      if Len < Max_Log_Line_Bytes then
         Len := Len + 1;
         Buf (Len) := ASCII.LF;
      else
         Buf (Max_Log_Line_Bytes) := ASCII.LF;
      end if;
      POSIX.Write_Stdout (Buf, Len);
   end Write_Line;

   procedure Log_Access (Entry_Item : Access_Log_Entry) is
      Buf : Log_Buffer;
      Len : Natural;
   begin
      Format_Access_Log (Entry_Item, Buf, Len);
      Write_Line (Buf, Len);
   end Log_Access;

   procedure Log_Event
     (Severity : Log_Severity;
      Event    : String;
      Message  : String)
   is
      Sec : Interfaces.Integer_64;
      Ms  : Natural;
      Buf : Log_Buffer;
      Len : Natural;
   begin
      POSIX.Current_Wall_Time (Sec, Ms);
      Format_Event_Log (Severity, Sec, Ms, Event, Message, Buf, Len);
      Write_Line (Buf, Len);
   end Log_Event;

end HTTP2_Webserver.Logger;
