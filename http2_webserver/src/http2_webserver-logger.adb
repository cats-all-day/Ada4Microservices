--  SPARK Gold stdout I/O shell for HTTP2_Webserver.Logger.

package body HTTP2_Webserver.Logger
  with SPARK_Mode => On
is
   procedure Write_Line
     (Buf : Log_Buffer;
      Len : Natural)
     with Global => (In_Out => POSIX.OS_Runtime),
          Pre    => Len <= Max_Log_Line_Bytes;

   procedure Write_Line
     (Buf : Log_Buffer;
      Len : Natural)
   is
      Line    : Log_Buffer := Buf;
      Out_Len : Natural := Len;
   begin
      if Out_Len < Max_Log_Line_Bytes then
         Out_Len := Out_Len + 1;
         Line (Out_Len) := ASCII.LF;
      else
         Line (Max_Log_Line_Bytes) := ASCII.LF;
      end if;
      POSIX.Write_Stdout (Line, Out_Len);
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
