--  Pure SPARK Gold core helpers for the linkable http2_webserver library:
--  probe-only route table initialization (/healthz and /readyz), readiness
--  computation, request metadata extraction, bounded per-instance rate
--  limiting, and error response builders.

with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;       use HTTP2_Router.Health;
with PG_Pooler.Pool;
with Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.Traceparent;

package HTTP2_Webserver.App
  with SPARK_Mode => On
is
   Status_429_Too_Many_Requests : constant HTTP_Status_Code := 429;
   Status_504_Gateway_Timeout   : constant HTTP_Status_Code := 504;
   Max_JSON_Resp_Bytes          : constant := 4_096;

   package Client_Rate_Table is new Rate_Limiter.Memory_Table
     (Max_Entries => HTTP2_Webserver.Config.Max_Rate_Limit_Entries);

   package Client_Rate_Limiter is new Rate_Limiter.Limiter
     (Backend_State => Client_Rate_Table.Rate_Table,
      State_Valid   => Client_Rate_Table.Table_Invariant,
      Execute_Check => Client_Rate_Table.Check_And_Record);

   type Request_Metadata is record
      Raw_Method     : Bounded_Header_Text := Empty_Header_Text;
      Raw_Path       : Bounded_Path        := Empty_Path;
      Has_XFF        : Boolean             := False;
      XFF_Client     : Bounded_Header_Text := Empty_Header_Text;
      Has_Request_ID : Boolean             := False;
      Request_ID     : Bounded_Header_Text := Empty_Header_Text;
      Has_Trace       : Boolean                    := False;
      Trace_Context   : Bounded_Header_Text        := Empty_Header_Text;
      Has_Traceparent : Boolean                    := False;
      Traceparent_Ctx : Traceparent.Trace_Context  :=
        Traceparent.Empty_Trace_Context;
      Has_Tracestate  : Boolean                        := False;
      Tracestate      : Traceparent.Bounded_Tracestate :=
        Traceparent.Empty_Tracestate;
   end record;

   Empty_Request_Metadata : constant Request_Metadata :=
     (Raw_Method      => (Data => [others => 0], Length => 0),
      Raw_Path        => (Data => [others => 0], Length => 0),
      Has_XFF         => False,
      XFF_Client      => (Data => [others => 0], Length => 0),
      Has_Request_ID  => False,
      Request_ID      => (Data => [others => 0], Length => 0),
      Has_Trace       => False,
      Trace_Context   => (Data => [others => 0], Length => 0),
      Has_Traceparent => False,
      Traceparent_Ctx => Traceparent.Empty_Trace_Context,
      Has_Tracestate  => False,
      Tracestate      => Traceparent.Empty_Tracestate);

   procedure Extract_Request_Metadata
     (Fields : HTTP2.HPACK.Field_List;
      Meta   : out Request_Metadata)
     with Post =>
       (if not Meta.Has_Traceparent then
          not Meta.Has_Tracestate and then Meta.Tracestate.Length = 0)
       and then
       (if Meta.Has_Tracestate then
          Traceparent.Is_Valid_Tracestate (Meta.Tracestate));

   procedure Resolve_Client_Key
     (Meta      : Request_Metadata;
      Peer_Addr : String;
      Key       : out Rate_Limiter.Types.Rate_Key)
     with Post => Rate_Limiter.Types.Key_Valid (Key);

   function Is_Rate_Limit_Exempt (Match : Match_Result) return Boolean is
     (Match.Outcome = Match_OK
      and then (Match.Target = Target_Health_Live
                or else Match.Target = Target_Health_Ready));

   procedure Build_Rate_Limit_Response
     (Retry_After : Positive;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 5
                  and then (if Head_Only then Body_Len = 0);

   --  Initializes a route table containing only the standard /healthz and
   --  /readyz serverless probes. Applications add their own routes on top.
   procedure Build_Probe_Route_Table (Table : out Route_Table)
     with Post => Table.Count = 2;

   function Compute_Readiness
     (Shutting_Down : Boolean;
      PG_Enabled    : Boolean;
      Pool          : PG_Pooler.Pool.Pool_State;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return Readiness_State
     with Pre  => PG_Pooler.Pool.Pool_Invariant (Pool),
          Post =>
            (if Shutting_Down then
               not Is_Ready (Compute_Readiness'Result))
            and then
              (if PG_Enabled
                 and then PG_Pooler.Pool.Active_Server_Count (Pool) = 0
               then
                 not Is_Ready (Compute_Readiness'Result))
            and then
              (if not Shutting_Down
                 and then
                   (not PG_Enabled
                    or else PG_Pooler.Pool.Active_Server_Count (Pool) > 0)
               then
                 Is_Ready (Compute_Readiness'Result));

   procedure Build_Service_Error_Response
     (Status      : HTTP_Status_Code;
      Code        : String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes
                  and then Code'Length <= 64,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then Headers.Arena_Len <= 128
                  and then (if Head_Only then Body_Len = 0);

end HTTP2_Webserver.App;
