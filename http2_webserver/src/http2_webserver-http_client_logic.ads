--  Pure SPARK Gold Sans-I/O state-transition logic extracted from
--  HTTP2_Webserver.HTTP_Client_Driver: ALPN/endpoint matching, DNS failover
--  classification, poll-interest mapping, outbound W3C traceparent/tracestate
--  propagation, HTTP/2 request header normalization, HTTP/2 response header
--  validation/extraction, and static buffer-pool slot allocation.

with Interfaces;
with DNS_Resolver.Types;
with DNS_Resolver.Client;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP_Client.Types;
with TLS_Client.Types;
with HTTP2_Webserver.DNS_Local;
with HTTP2_Webserver.Traceparent;
with HTTP2_Webserver.Workflow;

package HTTP2_Webserver.HTTP_Client_Logic
  with SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type TLS_Client.Types.Status_Code;
   type Outbound_Slot_State is
     (Slot_Unused,
      Slot_Resolving_DNS,
      Slot_Connecting,
      Slot_TLS_Handshaking,
      Slot_Exchanging);

   type H2_Conn_State is
     (H2C_Unused,
      H2C_Connecting,
      H2C_TLS_Handshaking,
      H2C_Open,
      H2C_Draining);

   type Poll_Interest is
     (Poll_None,
      Poll_Read,
      Poll_Write,
      Poll_Read_Write);

   type H2_Headers_Outcome is
     (H2_Hdr_Invalid,
      H2_Hdr_Interim,
      H2_Hdr_Too_Many_Interim,
      H2_Hdr_Final);

   type DNS_Eval_Outcome is
     (DNS_Wait,
      DNS_Resolved,
      DNS_Next_NS,
      DNS_Next_Candidate,
      DNS_Exhausted);

   type TLS_Step_Outcome is
     (TLS_Done,
      TLS_Want_Read,
      TLS_Want_Write,
      TLS_Failed);

   Max_H2_Interim_Responses : constant Positive := 8;

   type Boolean_Slot_Map is array (Positive range <>) of Boolean;

   function To_ALPN
     (P : HTTP2_Webserver.Workflow.Outbound_Protocol_Pref)
      return TLS_Client.Types.ALPN_Preference
   is (case P is
         when HTTP2_Webserver.Workflow.Prefer_Auto_ALPN =>
            TLS_Client.Types.ALPN_H2_Or_HTTP1_1,
         when HTTP2_Webserver.Workflow.Force_HTTP_1_1 =>
            TLS_Client.Types.ALPN_HTTP1_1,
         when HTTP2_Webserver.Workflow.Force_HTTP_2 =>
            TLS_Client.Types.ALPN_H2);

   function Same_Host_Port_TLS
     (H1      : HTTP_Client.Types.Bounded_Host;
      P1      : HTTP_Client.Types.Port_Number;
      TLS1    : Boolean;
      CA1     : String;
      CA1_Len : Natural;
      H2      : HTTP_Client.Types.Bounded_Host;
      P2      : HTTP_Client.Types.Port_Number;
      TLS2    : Boolean;
      CA2     : String;
      CA2_Len : Natural) return Boolean
     with Pre => CA1_Len <= CA1'Length and then CA2_Len <= CA2'Length;

   function Is_DNS_Failover_Error
     (Failed : Boolean;
      Reason : DNS_Resolver.Client.Failure_Reason;
      RCode  : DNS_Resolver.Types.RCode_Value) return Boolean;

   function Slot_Poll_Interest
     (State          : Outbound_Slot_State;
      Tx_Pending     : Boolean;
      TLS_Want_Write : Boolean) return Poll_Interest
   is (case State is
         when Slot_Unused | Slot_Resolving_DNS => Poll_None,
         when Slot_Connecting => Poll_Write,
         when Slot_TLS_Handshaking =>
            (if TLS_Want_Write then Poll_Write else Poll_Read),
         when Slot_Exchanging =>
            (if Tx_Pending or else TLS_Want_Write
             then Poll_Read_Write else Poll_Read));

   function H2_Poll_Interest
     (State          : H2_Conn_State;
      Tx_Pending     : Boolean;
      TLS_Want_Write : Boolean) return Poll_Interest
   is (case State is
         when H2C_Unused => Poll_None,
         when H2C_Connecting => Poll_Write,
         when H2C_TLS_Handshaking =>
            (if TLS_Want_Write then Poll_Write else Poll_Read),
         when H2C_Open | H2C_Draining =>
            (if Tx_Pending or else TLS_Want_Write
             then Poll_Read_Write else Poll_Read));

   --  Prepares outbound W3C Trace Context headers on Req:
   --  - If Parent_Trace is valid and Has_Entropy is True, derives a child
   --    span and injects `traceparent` (unless already present).
   --  - If Parent_Trace is valid and Parent_Tracestate is valid, forwards
   --    `tracestate` unchanged (unless already present).
   --  - If Parent_Trace is invalid, neither header is injected.
   procedure Prepare_Outbound_Trace
     (Req               : in out HTTP_Client.Types.Request_Spec;
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Span_Entropy      : HTTP2_Webserver.Traceparent.Span_ID_Bytes;
      Has_Entropy       : Boolean;
      Traceparent_OK    : out Boolean;
      Tracestate_OK     : out Boolean)
     with Post =>
       (if not HTTP2_Webserver.Traceparent.Is_Valid_Context (Parent_Trace) then
          not Traceparent_OK and then not Tracestate_OK);

   --  Builds normalized HTTP/2 request headers (:method, :scheme, :authority,
   --  :path + lowercased custom headers excluding Host and forbidden
   --  connection-specific headers).
   procedure Build_H2_Request_Headers
     (Req    : HTTP_Client.Types.Request_Spec;
      Fields : out HTTP2.HPACK.Field_List;
      OK     : out Boolean)
     with Pre => HTTP_Client.Types.Is_Valid_Request (Req);

   --  Validates inbound HTTP/2 response headers, tracks 1xx interim responses,
   --  and extracts status, Content-Length, and non-pseudo headers into Head.
   procedure Extract_H2_Response_Head
     (Fields        : HTTP2.HPACK.Field_List;
      End_Stream    : Boolean;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Interim_Count : in out Natural;
      Head          : out HTTP_Client.Types.Response_Head;
      Outcome       : out H2_Headers_Outcome)
     with Pre  => Interim_Count <= Max_H2_Interim_Responses,
          Post => Interim_Count <= Max_H2_Interim_Responses
                  and then
                    (if Outcome = H2_Hdr_Interim then
                       Interim_Count = Interim_Count'Old + 1);

   --  Allocates the first unused slot in In_Use, or returns Idx = 0 if full.
   procedure Alloc_Pool_Slot
     (In_Use : in out Boolean_Slot_Map;
      Idx    : out Natural)
     with Pre  => In_Use'First = 1,
          Post => (if Idx > 0 then
                     Idx in In_Use'Range
                     and then In_Use (Idx)
                     and then not In_Use'Old (Idx)
                   else
                     (for all I in In_Use'Range => In_Use'Old (I)));

   --  Frees a previously allocated pool slot and resets Idx to 0.
   procedure Free_Pool_Slot
     (In_Use : in out Boolean_Slot_Map;
      Idx    : in out Natural)
     with Pre  => In_Use'First = 1 and then Idx <= In_Use'Last,
          Post => Idx = 0
                  and then (if Idx'Old in In_Use'Range then
                              not In_Use (Idx'Old));

   --  Classifies a TLS_Client.Session status code into a poll/transition
   --  decision for non-blocking TLS handshakes and reads/writes.
   function Classify_TLS_Status
     (Stat : TLS_Client.Types.Status_Code) return TLS_Step_Outcome
   is (case Stat is
         when TLS_Client.Types.Status_OK         => TLS_Done,
         when TLS_Client.Types.Status_Want_Read  => TLS_Want_Read,
         when TLS_Client.Types.Status_Want_Write => TLS_Want_Write,
         when others                             => TLS_Failed);

   --  Updates Current_Best (ms) with a monotonic deadline if Has_DL is True.
   function Compute_Min_Timeout_Ms
     (Current_Best : Natural;
      Has_DL       : Boolean;
      Now_Ms       : Interfaces.Unsigned_64;
      DL_Ms        : Interfaces.Unsigned_64) return Natural
     with Post => Compute_Min_Timeout_Ms'Result <= Current_Best;

   --  Modular-free circular ring-buffer index helpers.
   function Ring_Advance (Idx : Positive; Cap : Positive) return Positive
   is (if Idx >= Cap then 1 else Idx + 1)
     with Post => Ring_Advance'Result in 1 .. Cap;

   function Ring_Push_Slot
     (Head  : Positive;
      Count : Natural;
      Cap   : Positive) return Positive
   is (if Count <= Cap - Head then Head + Count
       else Head - (Cap - Count))
     with Pre  => Head <= Cap and then Count < Cap,
          Post => Ring_Push_Slot'Result in 1 .. Cap;

   function Is_Idle_Expired
     (Occupied    : Boolean;
      Now_S       : Interfaces.Integer_64;
      Last_Used_S : Interfaces.Integer_64;
      TTL_S       : Interfaces.Integer_64) return Boolean
   is (Occupied
       and then TTL_S > 0
       and then Last_Used_S >= 0
       and then Now_S >= Last_Used_S
       and then Now_S - Last_Used_S > TTL_S);

   --  Pure SPARK Gold dual-query (A + AAAA) DNS evaluation state machine
   --  shared by HTTP_Client_Driver and PG_Driver: merges Happy Eyeballs
   --  endpoints, computes clamped TTL, or selects next NS / search candidate.
   procedure Decide_DNS_Evaluation
     (Any_In_Flight   : Boolean;
      V6_Done         : Boolean;
      V6_Resp         : DNS_Resolver.Types.Decoded_Response;
      V4_Done         : Boolean;
      V4_Resp         : DNS_Resolver.Types.Decoded_Response;
      A_Failover      : Boolean;
      AAAA_Failover   : Boolean;
      NS_Idx          : Positive;
      NS_Count        : Natural;
      Cand_Idx        : Positive;
      Cand_Count      : Natural;
      Default_TTL_S   : Positive;
      Outcome         : out DNS_Eval_Outcome;
      Merged          : out HTTP2_Webserver.DNS_Local.Merged_Endpoint_List;
      Effective_TTL_S : out Interfaces.Integer_64)
     with Post =>
       (if Outcome = DNS_Resolved then
          Merged.Count > 0 and then Effective_TTL_S >= 1
        else
          Merged.Count = 0 and then Effective_TTL_S = 0);

end HTTP2_Webserver.HTTP_Client_Logic;
