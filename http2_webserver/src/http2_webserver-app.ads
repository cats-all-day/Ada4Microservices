--  Pure SPARK Gold application wiring delegating routing, JSON binding,
--  health readiness, static-file error formatting, and PostgreSQL Extended
--  Query encoding/decoding to the Sans-I/O library crates.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;        use HTTP2_Router.Types;
with HTTP2_Router.Dispatch;     use HTTP2_Router.Dispatch;
with HTTP2_Router.Health;       use HTTP2_Router.Health;
with HTTP2_Router.Static_Files; use HTTP2_Router.Static_Files;
with PG_Wire.Types;
with PG_Pooler.Pool;
with PG_Data.Types;
with Rate_Limiter.Types;
with Rate_Limiter.Memory_Table;
with Rate_Limiter.Limiter;
with HTTP2_Webserver.Config;

package HTTP2_Webserver.App
  with SPARK_Mode => On
is
   use type Interfaces.Integer_32;
   use type PG_Data.Types.Data_Status;

   Status_429_Too_Many_Requests : constant HTTP_Status_Code := 429;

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
      Has_Trace      : Boolean             := False;
      Trace_Context  : Bounded_Header_Text := Empty_Header_Text;
   end record;

   Empty_Request_Metadata : constant Request_Metadata :=
     (Raw_Method     => (Data => [others => 0], Length => 0),
      Raw_Path       => (Data => [others => 0], Length => 0),
      Has_XFF        => False,
      XFF_Client     => (Data => [others => 0], Length => 0),
      Has_Request_ID => False,
      Request_ID     => (Data => [others => 0], Length => 0),
      Has_Trace      => False,
      Trace_Context  => (Data => [others => 0], Length => 0));

   procedure Extract_Request_Metadata
     (Fields : HTTP2.HPACK.Field_List;
      Meta   : out Request_Metadata);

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

   Handler_Root    : constant Handler_ID := 1;
   Handler_Options : constant Handler_ID := 2;
   Handler_Echo    : constant Handler_ID := 3;
   Handler_DB_Ping : constant Handler_ID := 4;
   Handler_DB_Echo : constant Handler_ID := 5;

   Root_Path    : constant String := "/";
   Options_Path : constant String := "*";
   Echo_Path    : constant String := "/api/echo";
   DB_Ping_Path : constant String := "/api/db/ping";
   DB_Echo_Path : constant String := "/api/db/echo";

   Max_Echo_Message_Len : constant := 256;
   Max_DB_Query_Bytes   : constant := 2_048;
   Max_DB_Resp_Bytes    : constant := 16_384;
   Max_JSON_Resp_Bytes  : constant := 4_096;

   procedure Build_Route_Table
     (Static_Prefix : String;
      Table         : out Route_Table)
     with Pre => Static_Prefix'Length in 1 .. Max_Path_Length;

   function Build_Static_Config
     (Static_Prefix : String;
      Static_Root   : String) return Static_Mount_Config
     with Pre => Static_Prefix'Length in 1 .. Max_Path_Length
                 and then Static_Root'Length in 1 .. Max_Path_Length;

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

   procedure Handle_Root
     (Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

   procedure Handle_Options
     (Headers  : out HTTP2.HPACK.Field_List;
      Body_Len : out Natural)
     with Post => Body_Len = 0 and then Headers.Count = 4;

   procedure Handle_Echo
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Headers         : out HTTP2.HPACK.Field_List;
      Body_Buf        : out HTTP2.Types.Octet_Array;
      Body_Len        : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head.Method = Method_HEAD then Body_Len = 0);

   procedure Encode_DB_Ping_Query
     (Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => Output'Length >= Max_DB_Query_Bytes,
          Post => (if Status = PG_Data.Types.Data_OK then
                     Last >= 41 and then Last <= Output'Length
                   else
                     Last = 0);

   procedure Decode_DB_Ping_Response
     (PG_Bytes    : PG_Wire.Types.Octet_Array;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

   --  Validates and decodes the JSON request for POST /api/db/echo and encodes
   --  the parameterized Extended Query batch ("SELECT $1::text").
   --  When Ready_For_DB is False, Headers/Body_Buf/Body_Len hold the complete
   --  HTTP error response (400/413/415/500).
   procedure Prepare_DB_Echo_Query
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      PG_Output       : in out PG_Wire.Types.Octet_Array;
      PG_Last         : out PG_Wire.Types.Byte_Count;
      Ready_For_DB    : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => PG_Output'Length >= Max_DB_Query_Bytes
                  and then Err_Body'Length >= Max_JSON_Resp_Bytes,
          Post => Err_Body_Len <= Err_Body'Length
                  and then
                    (if Ready_For_DB then
                       PG_Last >= 41 and then PG_Last <= PG_Output'Length
                     else
                       PG_Last = 0
                       and then Err_Headers.Count = 4
                       and then (if Head.Method = Method_HEAD then
                                   Err_Body_Len = 0));

   procedure Decode_DB_Echo_Response
     (PG_Bytes    : PG_Wire.Types.Octet_Array;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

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
                  and then (if Head_Only then Body_Len = 0);

   procedure Build_Static_Path_Error_Response
     (Status    : Path_Validation_Status;
      Head_Only : Boolean;
      Headers   : out HTTP2.HPACK.Field_List;
      Body_Buf  : out HTTP2.Types.Octet_Array;
      Body_Len  : out Natural)
     with Pre  => Status /= Path_Valid
                  and then Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

   procedure Build_Static_Desc_Error_Response
     (Status    : Descriptor_Status;
      Head_Only : Boolean;
      Headers   : out HTTP2.HPACK.Field_List;
      Body_Buf  : out HTTP2.Types.Octet_Array;
      Body_Len  : out Natural)
     with Pre  => Status /= Desc_OK
                  and then Body_Buf'Length >= Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

end HTTP2_Webserver.App;
