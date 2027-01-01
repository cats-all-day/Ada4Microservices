--  Pure SPARK Gold Sans-I/O HTTP/2 client connection-pool state machine,
--  static body-buffer pool, and completed-reply ring buffer extracted from
--  HTTP2_Webserver.HTTP_Client_Driver.
--
--  Proves zero body-pool leaks, zero stream-slot leaks, overflow-free
--  Rx/Tx buffering, and exact HTTP/2 client multiplexing, GOAWAY draining,
--  timeout expiry, and stream cancellation invariants without touching OS
--  sockets or TLS sessions.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Connection;
with HTTP_Client.Types;
with TLS_Client.Types;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Workflow;
with HTTP2_Webserver.HTTP_Client_Logic;

package HTTP2_Webserver.H2_Pool_Machine
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2_Webserver.HTTP_Client_Logic.H2_Conn_State;

   subtype Request_Tag_Type is Interfaces.Unsigned_32;

   subtype Outbound_Body_Buffer is HTTP2.Types.Octet_Array
     (1 .. HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes);

   type Completed_HTTP_Reply_Meta is record
      HTTP_Conn     : Positive                            := 1;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Request_Tag   : Request_Tag_Type                    := 0;
      Head_Only     : Boolean                             := False;
      Outcome       : HTTP2_Webserver.Workflow.HTTP_Outcome;
      Resp_Body_Len : Natural                             := 0;
   end record;

   Max_Slots           : constant Positive :=
     HTTP2_Webserver.Config.Max_Outbound_HTTP_Requests;
   Max_Body_Pool_Slots : constant Positive := Max_Slots + 8;
   Max_Reply_Cap       : constant Positive := Max_Slots * 4;
   Max_CA_Len          : constant Positive :=
     TLS_Client.Types.Max_CA_Path_Length;
   Max_H2_Pool         : constant Positive := 8;
   Max_H2_Streams      : constant Positive := 8;
   Idle_TTL_S          : constant Interfaces.Integer_64 := 30;
   H2_Rx_Buf_Cap       : constant Positive := 32_768;
   H2_Tx_Buf_Cap       : constant Positive := 65_536;

   subtype Body_Pool_Index is Natural range 0 .. Max_Body_Pool_Slots;
   subtype Body_Pool_Slot_ID is Positive range 1 .. Max_Body_Pool_Slots;
   subtype H2_Pool_Index is Positive range 1 .. Max_H2_Pool;
   subtype H2_Stream_Index is Positive range 1 .. Max_H2_Streams;
   subtype H2_Interim_Count is
     Natural range 0 .. HTTP_Client_Logic.Max_H2_Interim_Responses;
   subtype Outbound_Body_Len_Type is
     Natural range 0 .. HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes;
   subtype CA_Len_Type is Natural range 0 .. Max_CA_Len;
   subtype H2_Rx_Len_Type is Natural range 0 .. H2_Rx_Buf_Cap;
   subtype H2_Tx_Len_Type is Natural range 0 .. H2_Tx_Buf_Cap;

   type Body_Pool_Entry is record
      In_Use : Boolean := False;
      Data   : aliased Outbound_Body_Buffer := [others => 0];
   end record;

   type Body_Pool_Array is array (Body_Pool_Slot_ID) of Body_Pool_Entry;

   type Queued_HTTP_Reply is record
      Meta          : aliased Completed_HTTP_Reply_Meta;
      Resp_Body_Idx : Body_Pool_Index := 0;
   end record;

   type Reply_Queue_Array is array (1 .. Max_Reply_Cap) of Queued_HTTP_Reply;

   type Reply_Queue_State is record
      Replies : Reply_Queue_Array;
      Head    : Positive := 1;
      Count   : Natural  := 0;
   end record;

   function Reply_Queue_Valid (Q : Reply_Queue_State) return Boolean
   is (Q.Head <= Max_Reply_Cap and then Q.Count <= Max_Reply_Cap);

   subtype H2_Conn_State is HTTP2_Webserver.HTTP_Client_Logic.H2_Conn_State;

   type H2_Stream_Entry is record
      Active        : Boolean                        := False;
      Queued        : Boolean                        := False;
      H2_Stream     : HTTP2.Types.Non_Zero_Stream_ID := 1;
      HTTP_Conn     : Positive                       := 1;
      Req_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Request_Tag   : Request_Tag_Type               := 0;
      Head_Only     : Boolean                        := False;
      Reused_Conn   : Boolean                        := False;
      Got_Headers   : Boolean                        := False;
      Interim_Count : H2_Interim_Count               := 0;
      Req           : HTTP_Client.Types.Request_Spec :=
        HTTP_Client.Types.Empty_Request;
      Req_Body_Idx  : Body_Pool_Index                := 0;
      Req_Body_Len  : Outbound_Body_Len_Type         := 0;
      Resp_Head     : HTTP_Client.Types.Response_Head :=
        HTTP_Client.Types.Empty_Response_Head;
      Resp_Body_Idx : Body_Pool_Index                := 0;
      Resp_Body_Len : Outbound_Body_Len_Type         := 0;
      Deadline_Ms   : Interfaces.Unsigned_64         :=
        Interfaces.Unsigned_64'Last;
   end record;

   type H2_Stream_Array is array (H2_Stream_Index) of H2_Stream_Entry;

   type H2_Conn_Core is record
      State          : H2_Conn_State                  :=
        HTTP_Client_Logic.H2C_Unused;
      Host           : HTTP_Client.Types.Bounded_Host :=
        HTTP_Client.Types.Empty_Host;
      Port           : HTTP_Client.Types.Port_Number  := 80;
      Use_TLS        : Boolean                        := False;
      CA_File        : String (1 .. Max_CA_Len)       := [others => ' '];
      CA_Len         : CA_Len_Type                    := 0;
      Conn           : HTTP2.Connection.Connection;
      Next_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Last_Used      : Interfaces.Integer_64          := 0;
      Rx_Buf         : HTTP2.Types.Octet_Array (1 .. H2_Rx_Buf_Cap) :=
        [others => 0];
      Rx_Len         : H2_Rx_Len_Type                 := 0;
      Tx_Buf         : HTTP2.Types.Octet_Array (1 .. H2_Tx_Buf_Cap) :=
        [others => 0];
      Tx_Len         : H2_Tx_Len_Type                 := 0;
      Tx_Sent        : H2_Tx_Len_Type                 := 0;
      Streams        : H2_Stream_Array;
   end record;

   function Core_Well_Formed (H : H2_Conn_Core) return Boolean
     with Ghost;

   --  Action descriptor returned by pure H2 state-machine transitions for the
   --  thin I/O shell to execute.
   type H2_Step_Actions is record
      Need_Flush_Tx       : Boolean := False;
      Need_Close_Conn     : Boolean := False;
      Need_Fail_Conn      : Boolean := False;
      Fail_Err            : HTTP_Client.Types.Client_Status :=
        HTTP_Client.Types.Status_OK;
      Need_Invalidate_DNS : Boolean := False;
   end record;

   No_Actions : constant H2_Step_Actions :=
     (Need_Flush_Tx       => False,
      Need_Close_Conn     => False,
      Need_Fail_Conn      => False,
      Fail_Err            => HTTP_Client.Types.Status_OK,
      Need_Invalidate_DNS => False);

   --  Compactly copies only the active spans and arena prefix of Src into Dst.
   procedure Copy_Field_List_Compact
     (Src : HTTP2.HPACK.Field_List;
      Dst : in out HTTP2.HPACK.Field_List);

   --  Static body-buffer pool allocation & deallocation.
   procedure Alloc_Body_Buf
     (Pool : in out Body_Pool_Array;
      Idx  : out Body_Pool_Index)
     with Post =>
       (if Idx > 0 then
          Pool (Idx).In_Use and then not Pool'Old (Idx).In_Use
        else
          (for all I in Body_Pool_Slot_ID => Pool'Old (I).In_Use));

   procedure Free_Body_Buf
     (Pool : in out Body_Pool_Array;
      Idx  : in out Body_Pool_Index)
     with Post =>
       Idx = 0
       and then (if Idx'Old > 0 then not Pool (Idx'Old).In_Use);

   --  Completed-reply ring-buffer operations.
   procedure Enqueue_Error_Reply
     (Q           : in out Reply_Queue_State;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : HTTP_Client.Types.Client_Status)
     with Pre  => Reply_Queue_Valid (Q),
          Post => Reply_Queue_Valid (Q);

   procedure Enqueue_Success_Reply
     (Q             : in out Reply_Queue_State;
      Pool          : in out Body_Pool_Array;
      HTTP_Conn     : Positive;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Resp_Head     : HTTP_Client.Types.Response_Head;
      Resp_Body_Idx : in out Body_Pool_Index;
      Body_Len      : Natural)
     with Pre  => Reply_Queue_Valid (Q)
                  and then Body_Len <=
                    HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes,
          Post => Reply_Queue_Valid (Q) and then Resp_Body_Idx = 0;

   procedure Consume_Completed_Reply
     (Q    : in out Reply_Queue_State;
      Pool : in out Body_Pool_Array)
     with Pre  => Reply_Queue_Valid (Q),
          Post => Reply_Queue_Valid (Q);

   --  Counts active streams on an HTTP/2 connection core.
   function Active_Stream_Count (H : H2_Conn_Core) return Natural
     with Post =>
       Active_Stream_Count'Result <= Max_H2_Streams
       and then (Active_Stream_Count'Result = 0) =
                  (for all I in H2_Stream_Index => not H.Streams (I).Active);

   --  Locates an active, non-queued stream matching wire stream ID SID.
   procedure Find_Stream
     (H     : H2_Conn_Core;
      SID   : HTTP2.Types.Stream_ID;
      Found : out Boolean;
      S_Idx : out H2_Stream_Index)
     with Post =>
       (if Found then
          H.Streams (S_Idx).Active
          and then not H.Streams (S_Idx).Queued
          and then HTTP2.Types.Stream_ID (H.Streams (S_Idx).H2_Stream) = SID);

   --  Resets H to H2C_Unused and releases all stream body-pool buffers.
   procedure Reset_Conn_Core
     (H    : in out H2_Conn_Core;
      Pool : in out Body_Pool_Array)
     with Post =>
       Core_Well_Formed (H)
       and then H.State = HTTP_Client_Logic.H2C_Unused
       and then not H.Use_TLS
       and then Active_Stream_Count (H) = 0
       and then (for all I in H2_Stream_Index =>
                   H.Streams (I).Req_Body_Idx = 0
                   and then H.Streams (I).Resp_Body_Idx = 0);

   --  Drains pending outbound HTTP/2 frames from H.Conn into H.Tx_Buf.
   procedure Drain_Conn_Outbound
     (H  : in out H2_Conn_Core;
      OK : out Boolean)
     with Pre  => Core_Well_Formed (H),
          Post => Core_Well_Formed (H)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old;

   --  Completes a single stream with an error, releasing its body buffers.
   procedure Complete_Stream_Error
     (H         : in out H2_Conn_Core;
      S_Idx     : H2_Stream_Index;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Timed_Out : Boolean;
      Err       : HTTP_Client.Types.Client_Status;
      Close_Now : out Boolean)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old
                  and then not H.Streams (S_Idx).Active
                  and then H.Streams (S_Idx).Req_Body_Idx = 0
                  and then H.Streams (S_Idx).Resp_Body_Idx = 0;

   --  Completes a single stream with success, transferring Resp_Body_Idx to Q.
   procedure Complete_Stream_Success
     (H         : in out H2_Conn_Core;
      S_Idx     : H2_Stream_Index;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Close_Now : out Boolean)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old
                  and then not H.Streams (S_Idx).Active
                  and then H.Streams (S_Idx).Req_Body_Idx = 0
                  and then H.Streams (S_Idx).Resp_Body_Idx = 0;

   --  Enqueues error replies for every active stream on H and resets H.
   procedure Fail_All_Streams_And_Reset
     (H    : in out H2_Conn_Core;
      Pool : in out Body_Pool_Array;
      Q    : in out Reply_Queue_State;
      Err  : HTTP_Client.Types.Client_Status)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.State = HTTP_Client_Logic.H2C_Unused
                  and then not H.Use_TLS
                  and then Active_Stream_Count (H) = 0;

   --  Queues a single pending stream's HEADERS + optional DATA frames.
   procedure Queue_Stream_Request
     (H       : in out H2_Conn_Core;
      S_Idx   : H2_Stream_Index;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then (H.State = H.State'Old
                            or else (H.State'Old in
                                       HTTP_Client_Logic.H2C_Open
                                       | HTTP_Client_Logic.H2C_Draining
                                     and then H.State =
                                       HTTP_Client_Logic.H2C_Draining));

   --  Transitions H into H2C_Open, initializes HTTP/2 client preface +
   --  SETTINGS, and queues all waiting streams.
   procedure Enter_Open
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then (if not Actions.Need_Fail_Conn then
                              H.State in HTTP_Client_Logic.H2C_Open
                                       | HTTP_Client_Logic.H2C_Draining
                            else
                              H.State in H.State'Old
                                       | HTTP_Client_Logic.H2C_Open
                                       | HTTP_Client_Logic.H2C_Draining);

   --  Appends inbound network bytes into H.Rx_Buf.
   procedure Append_Rx_Bytes
     (H        : in out H2_Conn_Core;
      Data     : HTTP2.Types.Octet_Array;
      Data_Len : Natural;
      Overflow : out Boolean)
     with Pre  => Core_Well_Formed (H)
                  and then Data_Len <= Data'Length,
          Post => Core_Well_Formed (H)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old;

   --  Processes all complete HTTP/2 frames buffered in H.Rx_Buf, updating
   --  streams, Body_Pool, Reply_Queue, WINDOW_UPDATEs, and GOAWAY draining.
   procedure Process_Frames
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
     with Pre  => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.State in HTTP_Client_Logic.H2C_Open
                                    | HTTP_Client_Logic.H2C_Draining,
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State in HTTP_Client_Logic.H2C_Open
                                    | HTTP_Client_Logic.H2C_Draining;

   --  Cancels matching stream(s) on H, queuing RST_STREAM and freeing buffers.
   procedure Cancel_Streams
     (H         : in out H2_Conn_Core;
      Pool      : in out Body_Pool_Array;
      HTTP_Conn : Positive;
      Match_SID : Boolean;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Need_Tx   : out Boolean)
     with Pre  => Core_Well_Formed (H),
          Post => Core_Well_Formed (H)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old;

   --  Sweeps expired stream deadlines and idle connection TTL on H.
   procedure Sweep_Timeouts
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_Ms  : Interfaces.Unsigned_64;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
     with Pre  => Core_Well_Formed (H) and then Reply_Queue_Valid (Q),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old;

   --  Initializes a stream slot for a newly submitted request.
   procedure Init_Stream_Slot
     (H             : in out H2_Conn_Core;
      S_Idx         : H2_Stream_Index;
      HTTP_Conn     : Positive;
      Req_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Reused_Conn   : Boolean;
      Req           : HTTP_Client.Types.Request_Spec;
      Req_Body_Idx  : Body_Pool_Index;
      Req_Body_Len  : Natural;
      Deadline_Ms   : Interfaces.Unsigned_64)
     with Pre  => Core_Well_Formed (H)
                  and then Req_Body_Len <=
                    HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes,
          Post => Core_Well_Formed (H)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old
                  and then H.Streams (S_Idx).Active
                  and then H.Streams (S_Idx).Queued;

   --  Initializes a fresh H2_Conn_Core target peer metadata before connect.
   procedure Init_New_Conn_Core
     (H       : in out H2_Conn_Core;
      Host    : HTTP_Client.Types.Bounded_Host;
      Port    : HTTP_Client.Types.Port_Number;
      Use_TLS : Boolean;
      CA_File : String;
      Now_S   : Interfaces.Integer_64)
     with Pre  => Core_Well_Formed (H) and then CA_File'Length <= Max_CA_Len,
          Post => Core_Well_Formed (H)
                  and then H.State = HTTP_Client_Logic.H2C_Unused
                  and then H.Use_TLS = Use_TLS;

   --  Transitions H into a non-Open handshake/connect state preserving
   --  Core_Well_Formed.
   procedure Set_Pre_Open_State
     (H     : in out H2_Conn_Core;
      State : HTTP_Client_Logic.H2_Conn_State)
     with Pre  => Core_Well_Formed (H)
                  and then State not in HTTP_Client_Logic.H2C_Open
                                      | HTTP_Client_Logic.H2C_Draining,
          Post => Core_Well_Formed (H)
                  and then H.State = State
                  and then H.Use_TLS = H.Use_TLS'Old;

   --  Advances Tx_Sent after a non-blocking write, resetting Tx_Len/Tx_Sent
   --  to 0 once all buffered bytes are flushed.
   procedure Advance_Tx_Sent
     (H    : in out H2_Conn_Core;
      Sent : Natural)
     with Pre  => Core_Well_Formed (H)
                  and then Sent <= H.Tx_Len - H.Tx_Sent,
          Post => Core_Well_Formed (H)
                  and then H.State = H.State'Old
                  and then H.Use_TLS = H.Use_TLS'Old;

end HTTP2_Webserver.H2_Pool_Machine;
