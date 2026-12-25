--  Pure SPARK Gold application routes and PostgreSQL query codecs for the
--  meta_e2e_testing runner linking http2_webserver.

with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;
with PG_Wire.Types;
with PG_Data.Types;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.App;

package E2E_Handlers
  with SPARK_Mode => On
is
   use type PG_Data.Types.Data_Status;

   Handler_DB_Ping : constant Handler_ID := 1;
   Handler_DB_Echo : constant Handler_ID := 2;

   DB_Ping_Path : constant String := "/api/db/ping";
   DB_Echo_Path : constant String := "/api/db/echo";

   Max_Echo_Body_Bytes  : constant := 4_096;
   Max_Echo_Message_Len : constant := 256;

   procedure Build_E2E_Routes (Table : out Route_Table);

   procedure Encode_DB_Ping_Query
     (Output : in out PG_Wire.Types.Octet_Array;
      Last   : out PG_Wire.Types.Byte_Count;
      Status : out PG_Data.Types.Data_Status)
     with Pre  => Output'Length >= HTTP2_Webserver.Config.Max_DB_Query_Bytes,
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
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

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
     with Pre  => PG_Output'Length >= HTTP2_Webserver.Config.Max_DB_Query_Bytes
                  and then Err_Body'Length >=
                             HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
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
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head_Only then Body_Len = 0);

end E2E_Handlers;
