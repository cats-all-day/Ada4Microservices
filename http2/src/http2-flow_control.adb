package body HTTP2.Flow_Control
  with SPARK_Mode => On
is
   procedure Consume_Send_Windows
     (Conn_Win    : in out Connection_Window;
      Strm_Win    : in out Stream_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
   is
   begin
      if Payload_Len = 0 then
         Status := Status_OK;
         return;
      end if;

      if Window_Size (Payload_Len) <= Conn_Win
        and then Window_Size (Payload_Len) <= Strm_Win
      then
         Conn_Win := Conn_Win - Window_Size (Payload_Len);
         Strm_Win := Strm_Win - Window_Size (Payload_Len);
         Status := Status_OK;
      else
         Status := Make_Connection_Error (Err_Flow_Control_Error);
      end if;
   end Consume_Send_Windows;

   procedure Consume_Recv_Connection_Window
     (Conn_Win    : in out Connection_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
   is
   begin
      if Window_Size (Payload_Len) > Conn_Win then
         Status := Make_Connection_Error (Err_Flow_Control_Error);
      else
         Conn_Win := Conn_Win - Window_Size (Payload_Len);
         Status := Status_OK;
      end if;
   end Consume_Recv_Connection_Window;

   procedure Consume_Recv_Stream_Window
     (Stream      : Non_Zero_Stream_ID;
      Strm_Win    : in out Stream_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
   is
   begin
      if Payload_Len = 0 then
         Status := Status_OK;
      elsif Window_Size (Payload_Len) > Strm_Win then
         Status := Make_Stream_Error (Stream, Err_Flow_Control_Error);
      else
         Strm_Win := Strm_Win - Window_Size (Payload_Len);
         Status := Status_OK;
      end if;
   end Consume_Recv_Stream_Window;

   procedure Apply_Connection_Window_Update
     (Conn_Win  : in out Connection_Window;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
   is
      Sum : constant Long_Long_Integer :=
        Long_Long_Integer (Conn_Win) + Long_Long_Integer (Increment);
   begin
      if Sum > Long_Long_Integer (Max_Window_Size) then
         Status := Make_Connection_Error (Err_Flow_Control_Error);
      else
         Conn_Win := Connection_Window (Sum);
         Status := Status_OK;
      end if;
   end Apply_Connection_Window_Update;

   procedure Apply_Stream_Window_Update
     (Stream    : Non_Zero_Stream_ID;
      Strm_Win  : in out Stream_Window;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
   is
      Sum : constant Long_Long_Integer :=
        Long_Long_Integer (Strm_Win) + Long_Long_Integer (Increment);
   begin
      if Sum > Long_Long_Integer (Max_Window_Size) then
         Status := Make_Stream_Error (Stream, Err_Flow_Control_Error);
      else
         Strm_Win := Stream_Window (Sum);
         Status := Status_OK;
      end if;
   end Apply_Stream_Window_Update;

   procedure Adjust_Stream_Window_On_Settings
     (Strm_Win    : in out Stream_Window;
      Old_Initial : UInt31;
      New_Initial : UInt31;
      Status      : out Protocol_Status)
   is
      Delta_Win : constant Long_Long_Integer :=
        Long_Long_Integer (New_Initial) - Long_Long_Integer (Old_Initial);
      Next_Win  : constant Long_Long_Integer :=
        Long_Long_Integer (Strm_Win) + Delta_Win;
   begin
      if Next_Win in Long_Long_Integer (Min_Window_Size) ..
                     Long_Long_Integer (Max_Window_Size)
      then
         Strm_Win := Stream_Window (Next_Win);
         Status := Status_OK;
      else
         Status := Make_Connection_Error (Err_Flow_Control_Error);
      end if;
   end Adjust_Stream_Window_On_Settings;

end HTTP2.Flow_Control;
