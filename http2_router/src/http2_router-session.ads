--  Pure Sans-I/O routed HTTP/2 server session driving HTTP2.Connection.
--  Automatically dispatches routes (404/405/414), serves /healthz and /readyz
--  probes, enforces bounded per-route request bodies (413 overflow flagging),
--  and provides externally streamed response hooks for outer runtimes.

with HTTP2.Types;            use HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Connection;       use HTTP2.Connection;
with HTTP2_Router.Types;     use HTTP2_Router.Types;
with HTTP2_Router.Params;    use HTTP2_Router.Params;
with HTTP2_Router.Auth;      use HTTP2_Router.Auth;
with HTTP2_Router.Dispatch;  use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;    use HTTP2_Router.Health;

package HTTP2_Router.Session
  with Pure, SPARK_Mode => On
is

   Max_Session_Streams : constant := 8;
   subtype Session_Slot_Index is Positive range 1 .. Max_Session_Streams;

   Max_Rx_Buffer_Size  : constant := 32_768;
   Max_Rx_Payload_Size : constant := Max_Rx_Buffer_Size - Frame_Header_Size;
   subtype Rx_Len_Type is Natural range 0 .. Max_Rx_Buffer_Size;
   subtype Rx_Buffer is Octet_Array (1 .. Max_Rx_Buffer_Size);

   Max_Session_Concurrent_Streams : constant UInt32 :=
     UInt32 (Max_Session_Streams);

   type Slot_Phase is
     (Slot_Unused,
      Slot_Receiving_Body,
      Slot_Pending_App,
      Slot_Sending_Buffered,
      Slot_Streaming_External);

   type Stream_Slot is record
      Phase           : Slot_Phase            := Slot_Unused;
      ID              : Non_Zero_Stream_ID    := 1;
      Head            : Request_Head          :=
        (Method                => Method_Unknown,
         Path                  => (Data => [others => 0], Length => 0),
         Has_Query             => False,
         Query                 => (Data => [others => 0], Length => 0),
         Query_Too_Long        => False,
         Path_Too_Long         => False,
         Has_Content_Type      => False,
         Content_Type          => (Data => [others => 0], Length => 0),
         Content_Type_Too_Long => False,
         Has_Content_Length    => False,
         Content_Length        => 0,
         Content_Length_Bad    => False);
      Match           : Match_Result          :=
        (Outcome         => Match_Not_Found,
         HTTP_Status     => Status_404_Not_Found,
         Matched_Index   => 0,
         Target          => Target_None,
         Handler             => No_Handler,
         Max_Body_Bytes      => Max_Request_Body_Size,
         Stream_Inbound_Body => False,
         Allowed_Methods     => [others => False],
         Auth_Policy     =>
           (Mode            => Auth_Deny_By_Default,
            Required_Grants =>
              (Items => [others => (Data => [others => 0], Length => 0)],
               Count => 0)),
         Pipeline        =>
           (Before_Auth => (Steps => [others => 1], Count => 0),
            During_Auth =>
              (Mode            => Auth_Deny_By_Default,
               Required_Grants =>
                 (Items => [others => (Data => [others => 0], Length => 0)],
                  Count => 0)),
            After_Auth  => (Steps => [others => 1], Count => 0)),
         Params          => Empty_Path_Params);
      Body_Buf        : Octet_Array (1 .. Max_Request_Body_Size) :=
        [others => 0];
      Body_Len        : Request_Body_Len_Type := 0;
      Body_Overflowed : Boolean               := False;
      Resp_Buf        : Octet_Array (1 .. Max_Response_Body_Size) :=
        [others => 0];
      Resp_Len        : Response_Body_Len_Type := 0;
      Resp_Sent       : Response_Body_Len_Type := 0;
   end record;

   Empty_Slot : constant Stream_Slot :=
     (Phase           => Slot_Unused,
      ID              => 1,
      Head            =>
        (Method                => Method_Unknown,
         Path                  => (Data => [others => 0], Length => 0),
         Has_Query             => False,
         Query                 => (Data => [others => 0], Length => 0),
         Query_Too_Long        => False,
         Path_Too_Long         => False,
         Has_Content_Type      => False,
         Content_Type          => (Data => [others => 0], Length => 0),
         Content_Type_Too_Long => False,
         Has_Content_Length    => False,
         Content_Length        => 0,
         Content_Length_Bad    => False),
      Match           =>
        (Outcome         => Match_Not_Found,
         HTTP_Status     => Status_404_Not_Found,
         Matched_Index   => 0,
         Target          => Target_None,
         Handler             => No_Handler,
         Max_Body_Bytes      => Max_Request_Body_Size,
         Stream_Inbound_Body => False,
         Allowed_Methods     => [others => False],
         Auth_Policy     =>
           (Mode            => Auth_Deny_By_Default,
            Required_Grants =>
              (Items => [others => (Data => [others => 0], Length => 0)],
               Count => 0)),
         Pipeline        =>
           (Before_Auth => (Steps => [others => 1], Count => 0),
            During_Auth =>
              (Mode            => Auth_Deny_By_Default,
               Required_Grants =>
                 (Items => [others => (Data => [others => 0], Length => 0)],
                  Count => 0)),
            After_Auth  => (Steps => [others => 1], Count => 0)),
         Params          =>
           (Items =>
              [others =>
                 (Name  => (Data => [others => 0], Length => 0),
                  Value => (Data => [others => 0], Length => 0))],
            Count => 0)),
      Body_Buf        => [others => 0],
      Body_Len        => 0,
      Body_Overflowed => False,
      Resp_Buf        => [others => 0],
      Resp_Len        => 0,
      Resp_Sent       => 0);

   type Stream_Slot_Array is array (Session_Slot_Index) of Stream_Slot;

   type Routed_Session is record
      Conn         : HTTP2.Connection.Connection;
      Preface_Done : Boolean           := False;
      Should_Close : Boolean           := False;
      Peer_GoAway  : Boolean           := False;
      Rx_Buf       : Rx_Buffer         := [others => 0];
      Rx_Len       : Rx_Len_Type       := 0;
      Slots        : Stream_Slot_Array := [others => Empty_Slot];
   end record;

   function Slot_Valid (S : Stream_Slot) return Boolean is
     (S.Body_Len <= S.Match.Max_Body_Bytes
      and then S.Resp_Sent <= S.Resp_Len)
     with Ghost;

   function Session_Valid (Sess : Routed_Session) return Boolean is
     (Connection_Valid (Sess.Conn)
      and then Sess.Conn.Role = Server
      and then (for all I in Session_Slot_Index =>
                  Slot_Valid (Sess.Slots (I))))
     with Ghost;

   procedure Initialize_Session (Sess : out Routed_Session)
     with Post => Session_Valid (Sess);

   --  Feeds incoming wire bytes into the Sans-I/O HTTP/2 session, dispatches
   --  routes, answers built-in endpoints (404/405/414, /healthz, /readyz),
   --  buffers bounded handler request bodies, and queues pending responses.
   procedure Feed_Bytes
     (Sess      : in out Routed_Session;
      Table     : Route_Table;
      Readiness : Readiness_State;
      Input     : Octet_Array;
      Consumed  : out Natural)
     with Pre  => Session_Valid (Sess)
                  and then Input'Length <= Max_Rx_Buffer_Size,
          Post => Session_Valid (Sess)
                  and then Consumed <= Input'Length;

   function Has_Pending_Request (Sess : Routed_Session) return Boolean;

   --  Copies the next completed application request waiting for the
   --  outer runtime. Leaves the slot open in Slot_Streaming_External until
   --  the runtime submits a buffered response or streams chunks and closes it.
   procedure Take_Pending_Request
     (Sess            : in out Routed_Session;
      Found           : out Boolean;
      SID             : out Non_Zero_Stream_ID;
      Match           : out Match_Result;
      Head            : out Request_Head;
      Body_Buf        : out Octet_Array;
      Body_Len        : out Request_Body_Len_Type;
      Body_Overflowed : out Boolean)
     with Pre  => Session_Valid (Sess)
                  and then Body_Buf'Length >= Max_Request_Body_Size,
          Post => Session_Valid (Sess)
                  and then Body_Len <= Max_Request_Body_Size
                  and then Body_Len <= Body_Buf'Length;

   --  Submits a complete buffered response (e.g., from JSON_Endpoint or an
   --  error reply). Sends HEADERS immediately and streams Body_Data across
   --  flow-controlled DATA frames via Flush_Pending_Responses.
   procedure Submit_Buffered_Response
     (Sess      : in out Routed_Session;
      SID       : Non_Zero_Stream_ID;
      Headers   : HTTP2.HPACK.Field_List;
      Body_Data : Octet_Array;
      Body_Len  : Response_Body_Len_Type;
      OK        : out Boolean)
     with Pre  => Session_Valid (Sess)
                  and then Body_Len <= Body_Data'Length,
          Post => Session_Valid (Sess);

   --  Begins an externally streamed response for the outer runtime.
   procedure Begin_Stream_Response
     (Sess       : in out Routed_Session;
      SID        : Non_Zero_Stream_ID;
      Headers    : HTTP2.HPACK.Field_List;
      End_Stream : Boolean;
      OK         : out Boolean)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   function Available_Send_Window
     (Sess : Routed_Session;
      SID  : Non_Zero_Stream_ID) return Natural
     with Pre => Session_Valid (Sess);

   procedure Send_Stream_Chunk
     (Sess       : in out Routed_Session;
      SID        : Non_Zero_Stream_ID;
      Chunk      : Octet_Array;
      End_Stream : Boolean;
      OK         : out Boolean)
     with Pre  => Session_Valid (Sess)
                  and then Chunk'Length <= Natural (Max_Max_Frame_Size),
          Post => Session_Valid (Sess);

   procedure Flush_Pending_Responses (Sess : in out Routed_Session)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   procedure Take_Outbound
     (Sess    : in out Routed_Session;
      Output  : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Session_Valid (Sess)
                  and then Output'Length >= Max_Outbound_Buffer_Size,
          Post => Session_Valid (Sess)
                  and then Out_Len <= Output'Length
                  and then Sess.Conn.Out_Len = 0;

   function Has_Pending_Outbound (Sess : Routed_Session) return Boolean is
     (Sess.Conn.Out_Len > 0);

   function Has_Buffered_Input (Sess : Routed_Session) return Boolean is
     (Sess.Rx_Len > 0);

   function Should_Close_Session (Sess : Routed_Session) return Boolean is
     (Sess.Should_Close or else Sess.Conn.State = Closed);

end HTTP2_Router.Session;
