--  Pure SPARK Gold handlers for the internal/upstream vault_enrichment
--  Ada4Microservices HTTP/2 server.

with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;
with HTTP2_Webserver.App;

package Enrichment_Handlers
  with SPARK_Mode => On
is
   Handler_Internal_Enrich : constant Handler_ID := 1;

   Internal_Enrich_Path : constant String := "/internal/enrich";

   Max_Enrich_Body_Bytes : constant := 4_096;
   Max_Subject_Len       : constant := 128;
   Max_Title_Len         : constant := 128;
   Max_Body_Text_Len     : constant := 512;
   Max_Tag_Len           : constant := 32;

   procedure Build_Enrichment_Routes (Table : out Route_Table);

   procedure Handle_Enrich_Request
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      Headers         : out HTTP2.HPACK.Field_List;
      Body_Buf        : out HTTP2.Types.Octet_Array;
      Body_Len        : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length
                  and then Headers.Count = 4
                  and then (if Head.Method = Method_HEAD then Body_Len = 0);

end Enrichment_Handlers;
