--  Pure SPARK Gold Sans-I/O state-transition logic extracted from
--  HTTP2_Webserver.Server: monotonic stream deadlines, remaining-budget
--  propagation, poll timeout planning, configurable inbound body ceilings,
--  buffered and uniform-slot streaming DATA reducers, and octet shifting.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Bookends;
with HTTP2_Webserver.Log_Format;

package HTTP2_Webserver.Server_Logic
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_64;
   use type HTTP2.Types.UInt24;
   use type HTTP2_Router.Dispatch.Match_Outcome;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;

   type Stream_Slot_Phase is
     (Slot_Unused,
      Slot_Receiving_Body,
      Slot_Pending_App,
      Slot_Sending_Buffered,
      Slot_Streaming_Response,
      Slot_Streaming_External);

   type Timeout_Action is
     (Timeout_None,
      Timeout_Send_504,
      Timeout_Reset_Stream);

   --  Computes a monotonic deadline timestamp (ms) with saturation so
   --  Unsigned_64 addition can never wrap around.
   function Compute_Deadline_Ms
     (Now_Ms     : Interfaces.Unsigned_64;
      Timeout_Ms : Positive) return Interfaces.Unsigned_64
   is (if Interfaces.Unsigned_64 (Timeout_Ms) >
            Interfaces.Unsigned_64'Last - Now_Ms
       then Interfaces.Unsigned_64'Last
       else Now_Ms + Interfaces.Unsigned_64 (Timeout_Ms))
     with Post => Compute_Deadline_Ms'Result >= Now_Ms;

   function Is_Deadline_Expired
     (Has_Deadline : Boolean;
      Now_Ms       : Interfaces.Unsigned_64;
      Deadline_Ms  : Interfaces.Unsigned_64) return Boolean
   is (Has_Deadline and then Now_Ms >= Deadline_Ms);

   --  Returns remaining request budget in milliseconds, capped at
   --  Config.Max_Timeout_Ms, or 0 once Now_Ms >= Deadline_Ms.
   function Remaining_Budget_Ms
     (Now_Ms      : Interfaces.Unsigned_64;
      Deadline_Ms : Interfaces.Unsigned_64) return Natural
   is (if Now_Ms >= Deadline_Ms then 0
       elsif Deadline_Ms - Now_Ms >
               Interfaces.Unsigned_64 (Config.Max_Timeout_Ms)
       then Config.Max_Timeout_Ms
       else Natural (Deadline_Ms - Now_Ms))
     with Post =>
       Remaining_Budget_Ms'Result <= Config.Max_Timeout_Ms
       and then (Remaining_Budget_Ms'Result = 0) = (Now_Ms >= Deadline_Ms);

   --  Clamps a downstream step timeout (DB query or outbound HTTP call) so it
   --  never exceeds the stream's remaining request deadline budget.
   function Clamp_Step_Timeout_Ms
     (Requested_Ms : Positive;
      Remaining_Ms : Positive) return Positive
   is (Positive'Min (Requested_Ms, Remaining_Ms))
     with Post =>
       Clamp_Step_Timeout_Ms'Result <= Requested_Ms
       and then Clamp_Step_Timeout_Ms'Result <= Remaining_Ms;

   --  Determines how the server should terminate a stream whose overall
   --  request deadline has expired.
   function Plan_Timeout_Action
     (Phase : Stream_Slot_Phase) return Timeout_Action
   is (case Phase is
         when Slot_Unused => Timeout_None,
         when Slot_Receiving_Body
            | Slot_Pending_App
            | Slot_Streaming_External => Timeout_Send_504,
         when Slot_Sending_Buffered
            | Slot_Streaming_Response => Timeout_Reset_Stream);

   --  Computes the next poll(2) timeout (ms) taking into account the default
   --  poll interval, graceful shutdown deadline, and earliest stream deadline.
   function Compute_Poll_Timeout_Ms
     (Default_Ms      : Natural;
      Shutting_Down   : Boolean;
      Shutdown_Rem_Ms : Natural;
      Has_Stream_DL   : Boolean;
      Stream_Rem_Ms   : Natural) return Natural
     with Post =>
       Compute_Poll_Timeout_Ms'Result <= Default_Ms
       and then (if Shutting_Down then
                   Compute_Poll_Timeout_Ms'Result <= Shutdown_Rem_Ms)
       and then (if Has_Stream_DL then
                   Compute_Poll_Timeout_Ms'Result <= Stream_Rem_Ms);

   --  Computes the effective inbound request body limit for a matched route.
   --  Routes left at the router's default (16_384) automatically scale to the
   --  build-time ADA4M_INBOUND_BODY_CEILING; routes with an explicit smaller
   --  per-route cap retain their tighter cap.
   function Effective_Inbound_Body_Limit
     (Route_Limit : Natural;
      Build_Limit : Positive) return Natural
   is (if Route_Limit = HTTP2_Router.Types.Max_Request_Body_Size
       then Build_Limit
       else Natural'Min (Route_Limit, Build_Limit))
     with Post => Effective_Inbound_Body_Limit'Result <= Build_Limit;

   function Is_Builtin_Route
     (Match : HTTP2_Router.Dispatch.Match_Result) return Boolean
   is (Match.Outcome /= HTTP2_Router.Dispatch.Match_OK
       or else Match.Target = HTTP2_Router.Dispatch.Target_Health_Live
       or else Match.Target = HTTP2_Router.Dispatch.Target_Health_Ready
       or else Match.Target = HTTP2_Router.Dispatch.Target_None);

   --  Activates uniform-slot inbound DATA streaming only when the server has
   --  a custom On_Request_Chunk hook AND the matched non-builtin route
   --  explicitly opted in via Stream_Inbound_Body => True.
   function Should_Stream_Inbound
     (Has_Chunk_Hook : Boolean;
      Match          : HTTP2_Router.Dispatch.Match_Result) return Boolean
   is (Has_Chunk_Hook
       and then not Is_Builtin_Route (Match)
       and then Match.Stream_Inbound_Body);

   --  Saturating / underflow-free pending operation counter helpers for
   --  connection-level DB and outbound HTTP bookkeeping.
   function Inc_Pending (Count : Natural) return Natural
   is (if Count < Natural'Last then Count + 1 else Natural'Last)
     with Post => Inc_Pending'Result >= Count;

   function Dec_Pending (Count : Natural) return Natural
   is (if Count > 0 then Count - 1 else 0)
     with Post => Dec_Pending'Result <= Count;

   --  Overflow-safe RFC 9113 WINDOW_UPDATE admission checks for connection
   --  and stream receive windows.
   function Can_Send_Conn_Window_Update
     (Recv_Conn_Window : HTTP2.Types.Window_Size;
      Frame_Len        : HTTP2.Types.UInt24) return Boolean
   is (Frame_Len > 0
       and then Long_Long_Integer (Recv_Conn_Window)
                + Long_Long_Integer (Frame_Len) <=
                Long_Long_Integer (HTTP2.Types.Max_Window_Size));

   function Can_Send_Stream_Window_Update
     (Stream_Recv_Window : HTTP2.Types.Window_Size;
      Frame_Len          : HTTP2.Types.UInt24) return Boolean
   is (Frame_Len > 0
       and then Long_Long_Integer (Stream_Recv_Window)
                + Long_Long_Integer (Frame_Len) <=
                Long_Long_Integer (HTTP2.Types.Max_Window_Size));

   function Can_Reap_Idle_Conn
     (Shutting_Down : Boolean;
      Pending_DB    : Natural;
      Pending_HTTP  : Natural;
      Tx_Len        : Natural;
      Idle_Elapsed  : Boolean) return Boolean
   is (not Shutting_Down
       and then Pending_DB = 0
       and then Pending_HTTP = 0
       and then Tx_Len = 0
       and then Idle_Elapsed);

   function Build_Bookend_Request_Info
     (SID   : HTTP2.Types.Non_Zero_Stream_ID;
      Head  : HTTP2_Router.Types.Request_Head;
      Meta  : HTTP2_Webserver.App.Request_Metadata;
      Match : HTTP2_Router.Dispatch.Match_Result)
      return HTTP2_Webserver.Bookends.Bookend_Request_Info
   is ((Stream_ID      => SID,
        Method         => Head.Method,
        Path           => Head.Path,
        Has_Request_ID => Meta.Has_Request_ID,
        Request_ID     => Meta.Request_ID,
        Has_Trace      => Meta.Has_Trace,
        Trace_Context  => Meta.Trace_Context,
        Matched        => (Match.Outcome = HTTP2_Router.Dispatch.Match_OK),
        Handler        => Match.Handler));

   --  Builds a complete Access_Log_Entry from request metadata, wall clock,
   --  latency, status, and traceparent context in pure SPARK Gold.
   procedure Build_Access_Log_Entry
     (Meta         : HTTP2_Webserver.App.Request_Metadata;
      Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Latency_Ms   : Interfaces.Unsigned_64;
      Status       : Natural;
      Bytes_Sent   : Interfaces.Unsigned_64;
      Rate_Limited : Boolean;
      Retry_After  : Natural;
      Entry_Item   : out HTTP2_Webserver.Log_Format.Access_Log_Entry);

   --  Shifts the remaining tail of Buf(1 .. Len) left by Count bytes.
   procedure Shift_Octets
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
     with Pre  => Buf'First = 1 and then Len <= Buf'Length,
          Post => Len = (if Count >= Len'Old then 0 else Len'Old - Count);

   --  Pure buffered inbound DATA frame reducer: appends Payload into Buf up
   --  to Limit bytes, setting Overflowed if the combined length exceeds Limit.
   procedure Step_Buffered_Data
     (Buf        : in out HTTP2.Types.Octet_Array;
      Body_Len   : in out Natural;
      Overflowed : in out Boolean;
      Limit      : Natural;
      Payload    : HTTP2.Types.Octet_Array)
     with Pre  => Buf'First = 1
                  and then Limit <= Buf'Length
                  and then Body_Len <= Limit,
          Post => Body_Len <= Limit
                  and then (if Overflowed'Old then Overflowed)
                  and then
                    (if not Overflowed'Old
                       and then Payload'Length <= Limit - Body_Len'Old
                     then
                       not Overflowed
                       and then Body_Len = Body_Len'Old + Payload'Length
                     else
                       Overflowed);

   --  Pure uniform-slot inbound DATA streaming reducer: packs as many bytes
   --  as fit from Payload (from Payload_Offset) into Buf (1 .. Slot_Cap)
   --  and signals Flush_Needed when the fixed slot buffer is full.
   procedure Step_Streaming_Data
     (Buf            : in out HTTP2.Types.Octet_Array;
      Body_Len       : in out Natural;
      Slot_Cap       : Positive;
      Payload        : HTTP2.Types.Octet_Array;
      Payload_Offset : in out Natural;
      Flush_Needed   : out Boolean)
     with Pre  => Buf'First = 1
                  and then Slot_Cap <= Buf'Length
                  and then Body_Len <= Slot_Cap
                  and then Payload_Offset <= Payload'Length,
          Post => Body_Len <= Slot_Cap
                  and then Payload_Offset <= Payload'Length
                  and then Payload_Offset >= Payload_Offset'Old
                  and then
                    (if Body_Len'Old < Slot_Cap
                       and then Payload_Offset'Old < Payload'Length
                     then Payload_Offset > Payload_Offset'Old)
                  and then Flush_Needed = (Body_Len = Slot_Cap);

end HTTP2_Webserver.Server_Logic;
