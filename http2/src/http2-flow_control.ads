--  RFC 9113 Sections 5.2 & 6.9: HTTP/2 connection and stream flow control.

with HTTP2.Types; use HTTP2.Types;

package HTTP2.Flow_Control
  with Pure, SPARK_Mode => On
is
   subtype Connection_Window is Non_Negative_Window_Size;
   subtype Stream_Window is Window_Size;

   --  RFC 9113 Section 6.9.1: Zero-length DATA frames (e.g. END_STREAM) may
   --  be sent even when either flow-control window is zero or negative.
   function Can_Send_Data
     (Conn_Win    : Connection_Window;
      Strm_Win    : Stream_Window;
      Payload_Len : UInt24) return Boolean
   is (Payload_Len = 0
       or else (Window_Size (Payload_Len) <= Conn_Win
                and then Window_Size (Payload_Len) <= Strm_Win));

   procedure Consume_Send_Windows
     (Conn_Win    : in out Connection_Window;
      Strm_Win    : in out Stream_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
     with Contract_Cases =>
       (Payload_Len = 0 =>
          Is_OK (Status)
          and then Conn_Win = Conn_Win'Old
          and then Strm_Win = Strm_Win'Old,
        Payload_Len > 0
        and then Window_Size (Payload_Len) <= Conn_Win
        and then Window_Size (Payload_Len) <= Strm_Win =>
          Is_OK (Status)
          and then Conn_Win = Conn_Win'Old - Window_Size (Payload_Len)
          and then Strm_Win = Strm_Win'Old - Window_Size (Payload_Len),
        Payload_Len > 0
        and then (Window_Size (Payload_Len) > Conn_Win
                  or else Window_Size (Payload_Len) > Strm_Win) =>
          Status = Make_Connection_Error (Err_Flow_Control_Error)
          and then Conn_Win = Conn_Win'Old
          and then Strm_Win = Strm_Win'Old);

   procedure Consume_Recv_Connection_Window
     (Conn_Win    : in out Connection_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
     with Contract_Cases =>
       (Window_Size (Payload_Len) <= Conn_Win =>
          Is_OK (Status)
          and then Conn_Win = Conn_Win'Old - Window_Size (Payload_Len),
        Window_Size (Payload_Len) > Conn_Win =>
          Status = Make_Connection_Error (Err_Flow_Control_Error)
          and then Conn_Win = Conn_Win'Old);

   procedure Consume_Recv_Stream_Window
     (Stream      : Non_Zero_Stream_ID;
      Strm_Win    : in out Stream_Window;
      Payload_Len : UInt24;
      Status      : out Protocol_Status)
     with Contract_Cases =>
       (Payload_Len = 0 =>
          Is_OK (Status) and then Strm_Win = Strm_Win'Old,
        Payload_Len > 0
        and then Window_Size (Payload_Len) <= Strm_Win =>
          Is_OK (Status)
          and then Strm_Win = Strm_Win'Old - Window_Size (Payload_Len),
        Payload_Len > 0
        and then Window_Size (Payload_Len) > Strm_Win =>
          Status = Make_Stream_Error (Stream, Err_Flow_Control_Error)
          and then Strm_Win = Strm_Win'Old);

   procedure Apply_Connection_Window_Update
     (Conn_Win  : in out Connection_Window;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
     with Contract_Cases =>
       (Long_Long_Integer (Conn_Win) + Long_Long_Integer (Increment)
          <= Long_Long_Integer (Max_Window_Size) =>
          Is_OK (Status)
          and then Conn_Win = Conn_Win'Old + Window_Size (Increment),
        Long_Long_Integer (Conn_Win) + Long_Long_Integer (Increment)
          > Long_Long_Integer (Max_Window_Size) =>
          Status = Make_Connection_Error (Err_Flow_Control_Error)
          and then Conn_Win = Conn_Win'Old);

   procedure Apply_Stream_Window_Update
     (Stream    : Non_Zero_Stream_ID;
      Strm_Win  : in out Stream_Window;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
     with Contract_Cases =>
       (Long_Long_Integer (Strm_Win) + Long_Long_Integer (Increment)
          <= Long_Long_Integer (Max_Window_Size) =>
          Is_OK (Status)
          and then Long_Long_Integer (Strm_Win) =
            Long_Long_Integer (Strm_Win'Old) + Long_Long_Integer (Increment),
        Long_Long_Integer (Strm_Win) + Long_Long_Integer (Increment)
          > Long_Long_Integer (Max_Window_Size) =>
          Status = Make_Stream_Error (Stream, Err_Flow_Control_Error)
          and then Strm_Win = Strm_Win'Old);

   --  RFC 9113 Section 6.9.2: Adjust active stream windows when
   --  SETTINGS_INITIAL_WINDOW_SIZE changes.
   procedure Adjust_Stream_Window_On_Settings
     (Strm_Win    : in out Stream_Window;
      Old_Initial : UInt31;
      New_Initial : UInt31;
      Status      : out Protocol_Status)
     with Contract_Cases =>
       (((Long_Long_Integer (Strm_Win)
          + (Long_Long_Integer (New_Initial)
             - Long_Long_Integer (Old_Initial)))
         in Long_Long_Integer (Min_Window_Size) ..
            Long_Long_Integer (Max_Window_Size)) =>
          Is_OK (Status)
          and then Long_Long_Integer (Strm_Win) =
            Long_Long_Integer (Strm_Win'Old)
            + (Long_Long_Integer (New_Initial)
               - Long_Long_Integer (Old_Initial)),
        ((Long_Long_Integer (Strm_Win)
          + (Long_Long_Integer (New_Initial)
             - Long_Long_Integer (Old_Initial)))
         not in Long_Long_Integer (Min_Window_Size) ..
                Long_Long_Integer (Max_Window_Size)) =>
          Status = Make_Connection_Error (Err_Flow_Control_Error)
          and then Strm_Win = Strm_Win'Old);

end HTTP2.Flow_Control;
