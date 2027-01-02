--  Pure SPARK Gold Sans-I/O HTTP/2 server connection state machine extracted
--  from HTTP2_Webserver.Server: connection preface consumption, frame
--  decoding, RFC 9113 connection & stream WINDOW_UPDATE admission, buffered
--  and streaming DATA response pacing, stream-slot lifecycle, deadline
--  tracking, two-phase GOAWAY graceful drain, and builtin probe-route
--  registration.
--
--  Leaves HTTP2_Webserver.Server as a thin poll(2) + socket I/O + callback
--  dispatcher shell.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Frames;
with HTTP2.Connection;
with HTTP2_Router.Types;
with HTTP2_Router.Auth;
with HTTP2_Router.Params;
with HTTP2_Router.Pipeline;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.Server_Logic;

package HTTP2_Webserver.Server_Core
  with SPARK_Mode => On
is
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Connection.Connection_State;
   use type HTTP2_Webserver.Server_Logic.Stream_Slot_Phase;

   Tx_Buf_Cap          : constant Positive := 65_536;
   Max_Session_Streams : constant Positive := 8;
   Max_Rx_Buffer_Size  : constant Positive := 32_768;
   Max_Rx_Payload_Size : constant Positive :=
     Max_Rx_Buffer_Size - HTTP2.Types.Frame_Header_Size;

   subtype Session_Slot_Index is Positive range 1 .. Max_Session_Streams;
   subtype Rx_Len_Type is Natural range 0 .. Max_Rx_Buffer_Size;
   subtype Tx_Len_Type is Natural range 0 .. Tx_Buf_Cap;
   subtype Rx_Buffer is HTTP2.Types.Octet_Array (1 .. Max_Rx_Buffer_Size);
   subtype Tx_Buffer is HTTP2.Types.Octet_Array (1 .. Tx_Buf_Cap);
   subtype Peer_IP_Len_Type is Natural range 0 .. 64;

   subtype Slot_Phase is HTTP2_Webserver.Server_Logic.Stream_Slot_Phase;

   Default_Match_Result : constant HTTP2_Router.Dispatch.Match_Result :=
     (Outcome             => HTTP2_Router.Dispatch.Match_Not_Found,
      HTTP_Status         => HTTP2_Router.Types.Status_404_Not_Found,
      Matched_Index       => 0,
      Target              => HTTP2_Router.Dispatch.Target_None,
      Handler             => HTTP2_Router.Dispatch.No_Handler,
      Max_Body_Bytes      => HTTP2_Router.Types.Max_Request_Body_Size,
      Stream_Inbound_Body => False,
      Allowed_Methods     => HTTP2_Router.Types.No_Methods,
      Auth_Policy         => HTTP2_Router.Auth.Default_Deny_Policy,
      Pipeline            => HTTP2_Router.Pipeline.Default_Route_Pipeline,
      Params              => HTTP2_Router.Params.Empty_Path_Params);

   type Stream_Slot_Core is record
      Phase             : Slot_Phase := Server_Logic.Slot_Unused;
      ID                : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Head              : HTTP2_Router.Types.Request_Head :=
        HTTP2_Router.Types.Empty_Request_Head;
      Meta              : HTTP2_Webserver.App.Request_Metadata :=
        HTTP2_Webserver.App.Empty_Request_Metadata;
      Has_Deadline      : Boolean := False;
      Deadline_Ms       : Interfaces.Unsigned_64 := 0;
      Pending_DB        : Boolean := False;
      Pending_HTTP      : Boolean := False;
      Streamed_Inbound  : Boolean := False;
      Inbound_Aborted   : Boolean := False;
      Match             : HTTP2_Router.Dispatch.Match_Result :=
        Default_Match_Result;
      Body_Buf          : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_Inbound_Body_Bytes) := [others => 0];
      Body_Len          : HTTP2_Webserver.Config.Inbound_Body_Len_Type := 0;
      Body_Overflowed   : Boolean := False;
      Resp_Buf          : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Response_Body_Size) := [others => 0];
      Resp_Len          : HTTP2_Router.Types.Response_Body_Len_Type := 0;
      Resp_Sent         : HTTP2_Router.Types.Response_Body_Len_Type := 0;
      Stream_Tag        : Interfaces.Unsigned_32 := 0;
      Stream_Status     : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_200_OK;
      Stream_Bytes_Sent : Interfaces.Unsigned_64 := 0;
      Stream_EOF        : Boolean := False;
      Steps             : HTTP2_Webserver.Workflow.Step_Count_Type := 0;
   end record;

   type Stream_Slot_Core_Array is
     array (Session_Slot_Index) of Stream_Slot_Core;

   type HTTP_Conn_Core is record
      Active         : Boolean          := False;
      Peer_IP        : String (1 .. 64) := [others => ' '];
      Peer_IP_Len    : Peer_IP_Len_Type := 0;
      Conn           : HTTP2.Connection.Connection;
      Preface_Done   : Boolean          := False;
      Should_Close   : Boolean          := False;
      Peer_GoAway    : Boolean          := False;
      Rx_Buf         : Rx_Buffer        := [others => 0];
      Rx_Len         : Rx_Len_Type      := 0;
      Slots          : Stream_Slot_Core_Array;
      Tx_Buf         : Tx_Buffer        := [others => 0];
      Tx_Len         : Tx_Len_Type      := 0;
      GoAway_Queued  : Boolean          := False;
      Close_After_Tx : Boolean          := False;
      Pending_DB     : Natural          := 0;
      Pending_HTTP   : Natural          := 0;
   end record;

   function Connection_State_Valid
     (Conn : HTTP2.Connection.Connection) return Boolean
     with Ghost, Global => null;

   function Conn_Core_Valid (C : HTTP_Conn_Core) return Boolean
   is (Connection_State_Valid (C.Conn))
     with Ghost;

   --  Resets a single stream slot to Slot_Unused.
   procedure Reset_Stream_Slot (S : out Stream_Slot_Core)
     with Post => S.Phase = Server_Logic.Slot_Unused
                  and then not S.Pending_DB
                  and then not S.Pending_HTTP;

   --  Locates an active stream slot matching SID.
   procedure Find_Slot
     (Slots : Stream_Slot_Core_Array;
      SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
     with Post =>
       (if Found then
          Slots (Slot).Phase /= Server_Logic.Slot_Unused
          and then Slots (Slot).ID = SID);

   --  Allocates the first unused stream slot.
   procedure Alloc_Slot
     (Slots : Stream_Slot_Core_Array;
      Found : out Boolean;
      Slot  : out Session_Slot_Index)
     with Post =>
       (if Found then Slots (Slot).Phase = Server_Logic.Slot_Unused);

   --  Initializes a fresh server-side HTTP/2 connection core and queues
   --  the initial server SETTINGS frame into Tx_Buf.
   procedure Initialize_Conn_Core
     (C  : out HTTP_Conn_Core;
      OK : out Boolean)
     with Post => Conn_Core_Valid (C)
                  and then not C.Preface_Done
                  and then C.Should_Close = not OK
                  and then C.Rx_Len = 0;

   --  Drains queued HTTP/2 frames from C.Conn into C.Tx_Buf.
   procedure Pull_Outbound (C : in out HTTP_Conn_Core)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old
                  and then C.Preface_Done = C.Preface_Done'Old
                  and then C.Should_Close = C.Should_Close'Old
                  and then C.Rx_Len = C.Rx_Len'Old;

   --  Removes Sent bytes from the front of C.Tx_Buf.
   procedure Consume_Tx_Bytes
     (C    : in out HTTP_Conn_Core;
      Sent : Natural)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Appends inbound socket bytes into C.Rx_Buf.
   procedure Append_Rx_Bytes
     (C        : in out HTTP_Conn_Core;
      Input    : HTTP2.Types.Octet_Array;
      Consumed : out Natural)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old
                  and then Consumed <= Input'Length;

   --  Shifts Total_Len consumed frame bytes off the front of C.Rx_Buf.
   procedure Consume_Rx_Frame
     (C         : in out HTTP_Conn_Core;
      Total_Len : Natural)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Validates and consumes the 24-byte HTTP/2 client connection preface.
   procedure Check_Preface (C : in out HTTP_Conn_Core)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Decodes and processes the next complete HTTP/2 frame in C.Rx_Buf.
   --  When Has_Frame is True, Total_Len gives the frame byte span at the
   --  front of C.Rx_Buf (1 .. Total_Len); the caller must call
   --  Consume_Rx_Frame (C, Total_Len) after handling Evt.
   procedure Pop_Next_Frame
     (C         : in out HTTP_Conn_Core;
      Has_Frame : out Boolean;
      Hdr       : out HTTP2.Frames.Frame_Header;
      Evt       : out HTTP2.Connection.Inbound_Event;
      Total_Len : out Rx_Len_Type)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old
                  and then (if Has_Frame then
                              Total_Len in HTTP2.Types.Frame_Header_Size
                                           .. C.Rx_Len);

   --  Queues RFC 9113 connection & stream WINDOW_UPDATE frames for DATA.
   procedure Apply_Data_Window_Updates
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Frame_Len  : HTTP2.Types.UInt24;
      End_Stream : Boolean)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old
                  and then C.Rx_Len = C.Rx_Len'Old;

   --  Applies a buffered inbound DATA frame to Slot and updates Phase.
   procedure Apply_Buffered_Data_Frame
     (C       : in out HTTP_Conn_Core;
      Slot    : Session_Slot_Index;
      Evt     : HTTP2.Connection.Inbound_Event;
      Pay_End : Rx_Len_Type)
     with Pre  => Conn_Core_Valid (C) and then Pay_End <= C.Rx_Len,
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Allocates and populates a stream slot on initial HEADERS receipt.
   procedure Init_New_Stream_Slot
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Head       : HTTP2_Router.Types.Request_Head;
      Meta       : HTTP2_Webserver.App.Request_Metadata;
      Match      : HTTP2_Router.Dispatch.Match_Result;
      End_Stream : Boolean;
      Now_Ms     : Interfaces.Unsigned_64;
      Timeout_Ms : Positive;
      Allocated  : out Boolean;
      Slot       : out Session_Slot_Index)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Handles RST_STREAM or Stream_Error on SID, reporting downstream
   --  cancellation actions for the shell.
   procedure Apply_Stream_Reset_Or_Error
     (C           : in out HTTP_Conn_Core;
      SID         : HTTP2.Types.Non_Zero_Stream_ID;
      Was_Found   : out Boolean;
      Cancel_DB   : out Boolean;
      Abort_Tx    : out Boolean;
      Cancel_HTTP : out Boolean;
      Reset_Slot  : out Session_Slot_Index)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Handles Connection_Error by queuing GOAWAY and marking Should_Close.
   procedure Apply_Connection_Error
     (C   : in out HTTP_Conn_Core;
      Err : HTTP2.Types.Error_Code)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old
                  and then C.Should_Close;

   --  Queues buffered response headers and body (or completes immediately if
   --  Body_Len = 0), pacing DATA frames via Flush_Buffered_Responses.
   procedure Queue_Buffered_Response
     (C          : in out HTTP_Conn_Core;
      SID        : HTTP2.Types.Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      Body_Buf   : HTTP2.Types.Octet_Array;
      Body_Len   : Natural;
      Reset_Ctx  : out Boolean;
      Reset_Slot : out Session_Slot_Index)
     with Pre  => Conn_Core_Valid (C)
                  and then Body_Len <= Body_Buf'Length
                  and then Body_Len <=
                    HTTP2_Router.Types.Max_Response_Body_Size,
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Flushes flow-controlled DATA chunks for all Slot_Sending_Buffered slots.
   procedure Flush_Buffered_Responses (C : in out HTTP_Conn_Core)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Queues streaming response headers and transitions Slot into
   --  Slot_Streaming_Response (or completes immediately for HEAD).
   procedure Start_Streaming_Response
     (C              : in out HTTP_Conn_Core;
      SID            : HTTP2.Types.Non_Zero_Stream_ID;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Headers        : HTTP2.HPACK.Field_List;
      Stream_Tag     : Interfaces.Unsigned_32;
      Head_Only      : Boolean;
      Slot_Found     : out Boolean;
      Slot_Used      : out Session_Slot_Index;
      Completed_Head : out Boolean)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Advances one flow-controlled DATA send step on a Slot_Streaming_Response
   --  slot. Sets Need_Refill when Resp_Buf is empty and windows are open so
   --  the shell can invoke On_Stream_Chunk, or Completed when END_STREAM was
   --  queued.
   procedure Step_Streaming_Slot
     (C           : in out HTTP_Conn_Core;
      Slot        : Session_Slot_Index;
      Need_Refill : out Boolean;
      Sent_Any    : out Boolean;
      Completed   : out Boolean;
      Reset_Now   : out Boolean)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Queues an RST_STREAM (Err_Cancel) frame for an expired stream.
   procedure Queue_Stream_Cancel
     (C   : in out HTTP_Conn_Core;
      SID : HTTP2.Types.Non_Zero_Stream_ID)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Queues phase-1 graceful shutdown GOAWAY (Last_Stream = Stream_ID'Last).
   procedure Queue_Graceful_GoAway (C : in out HTTP_Conn_Core)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Queues final GOAWAY with Last_Peer_Stream_ID and pulls outbound frames.
   procedure Queue_Final_GoAway
     (C   : in out HTTP_Conn_Core;
      Err : HTTP2.Types.Error_Code := HTTP2.Types.Err_No_Error)
     with Pre  => Conn_Core_Valid (C),
          Post => Conn_Core_Valid (C)
                  and then C.Active = C.Active'Old;

   --  Connection state queries.
   function Should_Close_Conn (C : HTTP_Conn_Core) return Boolean
   is (C.Should_Close or else C.Conn.State = HTTP2.Connection.Closed);

   function Has_Pending_Request (C : HTTP_Conn_Core) return Boolean;

   function Has_Open_Stream_Slots (C : HTTP_Conn_Core) return Boolean;

   function Is_Conn_Drained (C : HTTP_Conn_Core) return Boolean
   is (not C.Active
       or else (C.Tx_Len = 0
                and then C.Conn.Out_Len = 0
                and then not Has_Pending_Request (C)
                and then C.Pending_DB = 0
                and then C.Pending_HTTP = 0
                and then not Has_Open_Stream_Slots (C)));

   --  Updates Best_Found / Best_Rem_Ms with the earliest active stream
   --  deadline on C.
   procedure Update_Earliest_Deadline
     (C           : HTTP_Conn_Core;
      Now_Ms      : Interfaces.Unsigned_64;
      Best_Found  : in out Boolean;
      Best_Rem_Ms : in out Natural);

   --  Ensures /healthz and /readyz builtin probe routes exist in Table.
   procedure Ensure_Probe_Routes
     (Table    : in out HTTP2_Router.Dispatch.Route_Table;
      Added_OK : out Boolean);

end HTTP2_Webserver.Server_Core;
