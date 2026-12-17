--  RFC 9113 Full Sans-I/O HTTP/2 Connection Engine.
--  Integrates connection preface, settings sync, CONTINUATION lockstep,
--  flow control, stream state machine, HPACK, and Section 8 field validation.

with Interfaces;
with HTTP2.Types;        use HTTP2.Types;
with HTTP2.Frames;       use HTTP2.Frames;
with HTTP2.Settings;     use HTTP2.Settings;
with HTTP2.Flow_Control; use HTTP2.Flow_Control;
with HTTP2.Streams;      use HTTP2.Streams;
with HTTP2.HPACK;        use HTTP2.HPACK;

package HTTP2.Connection
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   Max_Field_Block_Size     : constant := 16_384;
   Max_Outbound_Buffer_Size : constant := 32_768;

   subtype Field_Block_Buffer is Octet_Array (1 .. Max_Field_Block_Size);
   subtype Field_Block_Len_Type is Natural range 0 .. Max_Field_Block_Size;
   subtype Outbound_Buffer is Octet_Array (1 .. Max_Outbound_Buffer_Size);
   subtype Outbound_Len_Type is Natural range 0 .. Max_Outbound_Buffer_Size;

   type Connection_State is
     (Awaiting_Preface,
      Awaiting_Initial_Settings,
      Open,
      GoAway_Sent,
      GoAway_Received,
      Closed);

   type Event_Kind is
     (Event_None,
      Event_Settings_Received,
      Event_Settings_Ack,
      Event_Ping_Received,
      Event_Ping_Ack,
      Event_Headers_Received,
      Event_Push_Promise_Received,
      Event_Data_Received,
      Event_RST_Stream_Received,
      Event_GoAway_Received,
      Event_Window_Update_Received,
      Event_Stream_Error,
      Event_Connection_Error);

   type Inbound_Event is record
      Kind            : Event_Kind       := Event_None;
      Stream          : Stream_ID        := Connection_Stream_ID;
      Promised_Stream : Stream_ID        := Connection_Stream_ID;
      End_Stream      : Boolean          := False;
      Status          : Protocol_Status  := Status_OK;
      Fields          : Field_List       := Empty_Field_List;
      Has_Priority    : Boolean          := False;
      Priority        : Priority_Spec    :=
        (Exclusive => False, Dependency => 0, Weight => 0);
      Pad_Length      : Octet            := 0;
      Data_Offset     : UInt24           := 0;
      Data_Length     : UInt24           := 0;
      Ping_Payload    : Ping_Data        := [others => 0];
      Error           : Error_Code       := Err_No_Error;
      Last_Stream     : Stream_ID        := Connection_Stream_ID;
   end record;

   type Connection is record
      Role                         : Endpoint_Role        := Client;
      State                        : Connection_State     :=
        Awaiting_Initial_Settings;
      Local_Settings               : Settings_State       :=
        Default_Settings (Client);
      Pending_Local_Settings       : Settings_Sync_Queue  :=
        (Items => [others => Default_Settings (Client)], Count => 0);
      Peer_Settings                : Settings_State       :=
        Default_Settings (Server);
      Send_Conn_Window             : Connection_Window    :=
        Connection_Window (Default_Initial_Window_Size);
      Recv_Conn_Window             : Connection_Window    :=
        Connection_Window (Default_Initial_Window_Size);
      Streams                      : Stream_Table         :=
        Init_Table (Client);
      Encoder                      : HPACK_Context        := Init_Context;
      Decoder                      : HPACK_Context        := Init_Context;
      Expecting_Continuation       : Boolean              := False;
      Continuation_Stream          : Stream_ID            := 0;
      Continuation_Is_Push_Promise : Boolean              := False;
      Continuation_Promised_Stream : Stream_ID            := 0;
      Continuation_End_Stream      : Boolean              := False;
      Field_Block_Buf              : Field_Block_Buffer   := [others => 0];
      Field_Block_Len              : Field_Block_Len_Type := 0;
      GoAway_Sent_Flag             : Boolean              := False;
      GoAway_Sent_Last_Stream      : Stream_ID            := Stream_ID'Last;
      GoAway_Recv_Flag             : Boolean              := False;
      GoAway_Recv_Last_Stream      : Stream_ID            := Stream_ID'Last;
      GoAway_Recv_Error            : Error_Code           := Err_No_Error;
      Out_Buf                      : Outbound_Buffer      := [others => 0];
      Out_Len                      : Outbound_Len_Type    := 0;
   end record;

   function Connection_Valid (Conn : Connection) return Boolean
   is (Table_Valid (Conn.Streams)
       and then Context_Valid (Conn.Encoder)
       and then Context_Valid (Conn.Decoder)
       and then Conn.Streams.Role = Conn.Role)
     with Ghost;

   procedure Initialize
     (Conn : out Connection;
      Role : Endpoint_Role)
     with Post => Connection_Valid (Conn) and then Conn.Role = Role;

   procedure Initialize_With_Settings
     (Conn    : out Connection;
      Role    : Endpoint_Role;
      Entries : Setting_Entry_Array;
      Status  : out Protocol_Status)
     with Pre  => Entries'Length <=
                    (Max_Outbound_Buffer_Size - Client_Preface_Length
                     - Frame_Header_Size) / Setting_Entry_Size,
          Post => Connection_Valid (Conn) and then Conn.Role = Role;

   --  RFC 9113 Section 3.4: Server-side client connection preface check.
   procedure Consume_Client_Preface
     (Conn     : in out Connection;
      Input    : Octet_Array;
      Consumed : out Natural;
      Status   : out Protocol_Status)
     with Pre  => Connection_Valid (Conn)
                  and then Input'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   --  Process one decoded HTTP/2 frame header + payload slice.
   procedure Process_Frame
     (Conn    : in out Connection;
      Header  : Frame_Header;
      Payload : Octet_Array;
      Event   : out Inbound_Event)
     with Pre  => Connection_Valid (Conn)
                  and then Payload'Length <= Natural (Max_Max_Frame_Size)
                  and then Natural (Header.Length) = Payload'Length,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   --  Outbound frame queuing helpers.
   procedure Queue_Request_Headers
     (Conn        : in out Connection;
      Stream      : Non_Zero_Stream_ID;
      Fields      : Field_List;
      End_Stream  : Boolean;
      Use_Huffman : Boolean;
      Status      : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Response_Headers
     (Conn        : in out Connection;
      Stream      : Non_Zero_Stream_ID;
      Fields      : Field_List;
      End_Stream  : Boolean;
      Use_Huffman : Boolean;
      Status      : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Data
     (Conn       : in out Connection;
      Stream     : Non_Zero_Stream_ID;
      Data       : Octet_Array;
      End_Stream : Boolean;
      Status     : out Protocol_Status)
     with Pre  => Connection_Valid (Conn)
                  and then Data'Length <= Natural (Max_Max_Frame_Size),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Settings
     (Conn    : in out Connection;
      Entries : Setting_Entry_Array;
      Status  : out Protocol_Status)
     with Pre  => Connection_Valid (Conn)
                  and then Entries'Length <=
                    Natural (Max_Max_Frame_Size) / Setting_Entry_Size,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Push_Promise
     (Conn            : in out Connection;
      Assoc_Stream    : Non_Zero_Stream_ID;
      Promised_Stream : Non_Zero_Stream_ID;
      Fields          : Field_List;
      Use_Huffman     : Boolean;
      Status          : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Ping
     (Conn   : in out Connection;
      Data   : Ping_Data;
      Ack    : Boolean;
      Status : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_Window_Update
     (Conn      : in out Connection;
      Stream    : Stream_ID;
      Increment : Window_Increment;
      Status    : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_RST_Stream
     (Conn   : in out Connection;
      Stream : Non_Zero_Stream_ID;
      Error  : Error_Code;
      Status : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Queue_GoAway
     (Conn        : in out Connection;
      Last_Stream : Stream_ID;
      Error       : Error_Code;
      Status      : out Protocol_Status)
     with Pre  => Connection_Valid (Conn),
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old;

   procedure Drain_Outbound
     (Conn    : in out Connection;
      Output  : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Connection_Valid (Conn)
                  and then Output'Length >= Max_Outbound_Buffer_Size,
          Post => Connection_Valid (Conn)
                  and then Conn.Role = Conn.Role'Old
                  and then Out_Len <= Output'Length
                  and then Conn.Out_Len = 0;

end HTTP2.Connection;
