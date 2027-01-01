--  Pure SPARK Gold Sans-I/O PostgreSQL connection-pool, query/transaction
--  orchestration, response-buffer pool, and reply ring-buffer state machine
--  extracted from HTTP2_Webserver.PG_Driver.
--
--  Proves zero query-slot leaks, zero response-pool leaks, pool invariant
--  preservation, overflow-free Rx/Tx buffering, and orphan/timeout cleanup
--  invariants without touching OS sockets, timers, or loggers.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Health;
with PG_Wire.Types;
with PG_Wire.Auth;
with PG_Wire.Session;
with PG_Pooler.Types;
with PG_Pooler.Pool;
with PG_Pooler.Transaction;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.PG_Logic;

package HTTP2_Webserver.PG_Core
  with SPARK_Mode => On
is
   use type PG_Pooler.Types.Pool_Error;
   use type HTTP2_Webserver.PG_Logic.Backend_Slot_State;

   subtype Query_Tag_Type is Interfaces.Unsigned_32;

   subtype DB_Resp_Buffer is PG_Wire.Types.Octet_Array
     (1 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes);

   subtype Error_Code_Len_Type is Natural range 0 .. 32;
   subtype DB_Resp_Len_Type is
     Natural range 0 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes;
   subtype DB_Query_Len_Type is
     Natural range 0 .. HTTP2_Webserver.Config.Max_DB_Query_Bytes;

   type Completed_Reply_Meta is record
      HTTP_Conn      : Positive                            := 1;
      Stream_ID      : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Query_Tag      : Query_Tag_Type                      := 0;
      Head_Only      : Boolean                             := False;
      Service_Error  : Boolean                             := False;
      In_Transaction : Boolean                             := False;
      Tx_Failed      : Boolean                             := False;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_503_Service_Unavailable;
      Error_Code     : String (1 .. 32)                    := [others => ' '];
      Error_Len      : Error_Code_Len_Type                 := 0;
      Resp_Len       : DB_Resp_Len_Type                    := 0;
   end record;

   Max_PG_Buf             : constant Positive :=
     Positive'Max (32_768, HTTP2_Webserver.Config.Max_DB_Query_Bytes);
   Max_DB_Resp_Pool_Slots : constant Positive :=
     HTTP2_Webserver.Config.Max_PG_Servers + 4;
   Max_Reply_Cap          : constant Positive :=
     HTTP2_Webserver.Config.Max_PG_Clients * 2;

   subtype Backend_Index is
     Positive range 1 .. HTTP2_Webserver.Config.Max_PG_Servers;
   subtype Query_Index is
     Positive range 1 .. HTTP2_Webserver.Config.Max_PG_Clients;
   subtype DB_Resp_Pool_Index is Natural range 0 .. Max_DB_Resp_Pool_Slots;
   subtype DB_Resp_Pool_Slot_ID is Positive range 1 .. Max_DB_Resp_Pool_Slots;
   subtype PG_Buf_Len_Type is Natural range 0 .. Max_PG_Buf;
   subtype Reply_Slot_Index is Positive range 1 .. Max_Reply_Cap;
   subtype Reply_Count_Type is Natural range 0 .. Max_Reply_Cap;

   type DB_Resp_Pool_Entry is record
      In_Use : Boolean := False;
      Data   : aliased DB_Resp_Buffer := [others => 0];
   end record;

   type DB_Resp_Pool_Array is
     array (DB_Resp_Pool_Slot_ID) of DB_Resp_Pool_Entry;

   type Backend_Core is record
      State       : HTTP2_Webserver.PG_Logic.Backend_Slot_State :=
        HTTP2_Webserver.PG_Logic.Slot_Disconnected;
      Wire_Sess   : PG_Wire.Session.Session_State;
      SCRAM       : PG_Wire.Auth.SCRAM_Client_State;
      Pool_Server : PG_Pooler.Types.Server_Id := 1;
      Registered  : Boolean := False;
      Rx_Buf      : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Rx_Len      : PG_Buf_Len_Type := 0;
      Tx_Buf      : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Tx_Len      : PG_Buf_Len_Type := 0;
   end record;

   type Backend_Core_Array is array (Backend_Index) of Backend_Core;

   type Query_Slot is record
      Active            : Boolean                        := False;
      Orphaned          : Boolean                        := False;
      Registered        : Boolean                        := False;
      In_Tx             : Boolean                        := False;
      Waiting_Reply     : Boolean                        := False;
      PG_Client         : PG_Pooler.Types.Client_Id      := 1;
      HTTP_Conn         : Positive                       := 1;
      Stream_ID         : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Query_Tag         : Query_Tag_Type                 := 0;
      Head_Only         : Boolean                        := False;
      Req_Buf           : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Query_Bytes) := [others => 0];
      Req_Len           : DB_Query_Len_Type              := 0;
      Req_Offset        : DB_Query_Len_Type              := 0;
      Resp_Pool_Idx     : DB_Resp_Pool_Index             := 0;
      Resp_Len          : DB_Resp_Len_Type               := 0;
      Resp_Overflow     : Boolean                        := False;
      Query_Deadline_Ms : Interfaces.Unsigned_64         := 0;
      Tx_Deadline_Ms    : Interfaces.Unsigned_64         := 0;
   end record;

   type Query_Array is array (Query_Index) of Query_Slot;

   type Queued_Reply is record
      Meta          : aliased Completed_Reply_Meta;
      Resp_Pool_Idx : DB_Resp_Pool_Index := 0;
   end record;

   type Reply_Array is array (Reply_Slot_Index) of Queued_Reply;

   type Reply_Queue_State is record
      Replies : Reply_Array;
      Head    : Reply_Slot_Index := 1;
      Tail    : Reply_Slot_Index := 1;
      Count   : Reply_Count_Type := 0;
   end record;

   type PG_Core_State is record
      Pool      : PG_Pooler.Pool.Pool_State;
      Resp_Pool : DB_Resp_Pool_Array;
      Backends  : Backend_Core_Array;
      Queries   : Query_Array;
      Reply_Q   : Reply_Queue_State;
   end record;

   function Core_Valid (Core : PG_Core_State) return Boolean
     with Global => null;

   procedure Set_Backend_State
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      State : HTTP2_Webserver.PG_Logic.Backend_Slot_State)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core)
                  and then Core.Backends (B_Idx).State = State;

   procedure Reset_Backend_Buffers
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core)
                  and then Core.Backends (B_Idx).Rx_Len = 0
                  and then Core.Backends (B_Idx).Tx_Len = 0;

   procedure Append_Backend_Rx
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      Chunk : PG_Wire.Types.Octet_Array;
      Len   : Natural)
     with Pre  => Core_Valid (Core)
                  and then Len <= Chunk'Length
                  and then Len <= Max_PG_Buf - Core.Backends (B_Idx).Rx_Len,
          Post => Core_Valid (Core);

   type Backend_Bool_Array is array (Backend_Index) of Boolean;

   type PG_Log_Kind is
     (Log_None,
      Log_Pool_Queue_Full,
      Log_Pool_Rejected_Frame,
      Log_Auth_Failed,
      Log_Backend_Tainted,
      Log_Query_Timeout,
      Log_Tx_Timeout);

   --  Action descriptor returned by pure PG state transitions for the thin
   --  socket I/O shell to execute.
   type PG_Action_Set is record
      Flush_Backend    : Backend_Bool_Array := [others => False];
      Drop_Backend     : Backend_Bool_Array := [others => False];
      Cancel_Backend   : Backend_Bool_Array := [others => False];
      Immediate_Reconn : Backend_Bool_Array := [others => False];
      Log_Kind         : PG_Log_Kind        := Log_None;
   end record;

   No_PG_Actions : constant PG_Action_Set :=
     (Flush_Backend    => [others => False],
      Drop_Backend     => [others => False],
      Cancel_Backend   => [others => False],
      Immediate_Reconn => [others => False],
      Log_Kind         => Log_None);

   --  Initializes PG_Core_State and its underlying PG_Pooler.Pool.
   procedure Initialize_Core
     (Core      : out PG_Core_State;
      Pool_Cfg  : PG_Pooler.Types.Pool_Config)
     with Pre  => PG_Pooler.Types.Is_Valid_Config (Pool_Cfg),
          Post => Core_Valid (Core);

   --  Static response-buffer pool operations.
   procedure Alloc_Resp_Buf
     (Pool : in out DB_Resp_Pool_Array;
      Idx  : out DB_Resp_Pool_Index)
     with Post =>
       (if Idx > 0 then
          Pool (Idx).In_Use and then not Pool'Old (Idx).In_Use
        else
          (for all I in DB_Resp_Pool_Slot_ID => Pool'Old (I).In_Use));

   procedure Free_Resp_Buf
     (Pool : in out DB_Resp_Pool_Array;
      Idx  : in out DB_Resp_Pool_Index)
     with Post =>
       Idx = 0
       and then (if Idx'Old > 0 then not Pool (Idx'Old).In_Use);

   --  Completed-reply ring-buffer operations.
   procedure Enqueue_Error_Reply
     (Q         : in out Reply_Queue_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String);

   procedure Consume_Completed_Reply
     (Q    : in out Reply_Queue_State;
      Pool : in out DB_Resp_Pool_Array);

   --  Counts active non-orphaned queries plus queued replies.
   function In_Flight_Count (Core : PG_Core_State) return Natural;

   --  Appends inbound socket bytes to backend B_Idx's Rx_Buf.
   procedure Append_Backend_Rx
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
     with Pre  => Core_Valid (Core) and then Data_Len <= Data'Length,
          Post => Core_Valid (Core);

   --  Appends outbound wire bytes to backend B_Idx's Tx_Buf.
   procedure Append_Backend_Tx
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
     with Pre  => Core_Valid (Core) and then Data_Len <= Data'Length,
          Post => Core_Valid (Core);

   --  Removes Sent bytes from the front of backend B_Idx's Tx_Buf.
   procedure Consume_Backend_Tx
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      Sent  : Natural)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Encodes and queues the PostgreSQL v3.2 StartupMessage on backend B_Idx.
   procedure Prepare_Startup_Packet
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      User     : PG_Wire.Types.Octet_Array;
      Database : PG_Wire.Types.Octet_Array;
      OK       : out Boolean)
     with Pre  => Core_Valid (Core)
                  and then User'Length <= 256
                  and then Database'Length <= 256,
          Post => Core_Valid (Core);

   --  Releases backend B_Idx from PG_Pooler, fails any assigned client query,
   --  and resets B_Idx's state and buffers.
   procedure Handle_Backend_Dropped
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core)
                  and then not Core.Backends (B_Idx).Registered
                  and then Core.Backends (B_Idx).Rx_Len = 0
                  and then Core.Backends (B_Idx).Tx_Len = 0;

   --  Processes all complete PostgreSQL frames buffered in B_Idx.Rx_Buf,
   --  advancing startup authentication or PG_Pooler routing + reply assembly.
   procedure Process_Backend_Rx
     (Core      : in out PG_Core_State;
      B_Idx     : Backend_Index;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : HTTP2_Webserver.PG_Logic.SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Actions   : out PG_Action_Set)
     with Pre  => Core_Valid (Core)
                  and then User'Length <= 256
                  and then Pass'Length <= 256,
          Post => Core_Valid (Core);

   --  Submits a standalone wire-encoded PostgreSQL query.
   procedure Submit_Query
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Wire_Req         : PG_Wire.Types.Octet_Array;
      Req_Len          : Natural;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
     with Pre  => Core_Valid (Core) and then Req_Len <= Wire_Req'Length,
          Post => Core_Valid (Core);

   --  Starts a pinned multi-statement transaction (BEGIN) for (HTTP_Conn, SID)
   --  with the caller's isolation/read-only options.
   procedure Submit_Tx_Begin
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Tx_Timeout_Ms    : Positive;
      Tx_Opts          : PG_Pooler.Transaction.Tx_Options;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Submits a query on an active pinned transaction.
   procedure Submit_Tx_Query
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Wire_Req         : PG_Wire.Types.Octet_Array;
      Req_Len          : Natural;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
     with Pre  => Core_Valid (Core) and then Req_Len <= Wire_Req'Length,
          Post => Core_Valid (Core);

   --  Submits COMMIT or ROLLBACK on an active pinned transaction.
   procedure Submit_Tx_Control
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      SQL_Cmd          : String;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
     with Pre  => Core_Valid (Core) and then SQL_Cmd'Length <= 16,
          Post => Core_Valid (Core);

   --  Aborts any pinned transaction for (HTTP_Conn, Stream_ID).
   procedure Abort_Tx_For_Stream
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Actions   : out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Cancels any active query/transaction for (HTTP_Conn, Stream_ID),
   --  requesting out-of-band PG CancelRequest + immediate backend reconnect.
   procedure Cancel_For_Stream
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Actions   : out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Orphans in-flight assigned queries or frees queued queries when an
   --  HTTP/2 client connection closes.
   procedure Cancel_For_HTTP_Connection
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Actions   : out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Sweeps expired query and transaction deadlines across all Query_Slots.
   procedure Sweep_Query_Timeouts
     (Core    : in out PG_Core_State;
      Now_Ms  : Interfaces.Unsigned_64;
      Actions : out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Releases all response-pool buffers held in Reply_Q and clears Reply_Q.
   procedure Clear_Replies (Core : in out PG_Core_State)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core) and then Core.Reply_Q.Count = 0;

   --  Consumes head reply while preserving Core_Valid.
   procedure Consume_Completed_Reply_Core (Core : in out PG_Core_State)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   --  Computes HTTP/2 readiness state from PG_Core's underlying pool.
   function Compute_Readiness
     (Core          : PG_Core_State;
      Shutting_Down : Boolean;
      PG_Enabled    : Boolean;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return HTTP2_Router.Health.Readiness_State
     with Global => null,
          Pre    => Core_Valid (Core);

end HTTP2_Webserver.PG_Core;
