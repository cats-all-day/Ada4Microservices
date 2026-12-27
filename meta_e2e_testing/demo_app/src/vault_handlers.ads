--  Pure SPARK Gold route definitions, typed JSON DTO codecs, outbound HTTP
--  request builders (Mailpit + internal vault_enrichment), and response
--  writers for vault_api.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP_Client.Types;
with App_Auth.Types;
with App_Session_Management.Types;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;
with HTTP2_Router.Pipeline; use HTTP2_Router.Pipeline;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Config;
with Vault_DTO;
with Vault_Schema;

package Vault_Handlers
  with SPARK_Mode => On
is
   Handler_Schema_Validate : constant Handler_ID := 1;
   Handler_OTP_Request     : constant Handler_ID := 2;
   Handler_OTP_Verify      : constant Handler_ID := 3;
   Handler_Logout          : constant Handler_ID := 4;
   Handler_Me              : constant Handler_ID := 5;
   Handler_Create_Item     : constant Handler_ID := 6;
   Handler_Admin_Audit     : constant Handler_ID := 7;
   Handler_Bookend_Blocked : constant Handler_ID := 8;
   Handler_Get_Item        : constant Handler_ID := 9;
   Handler_List_Items      : constant Handler_ID := 10;
   Handler_Batch_Items     : constant Handler_ID := 11;

   Path_Schema_Validate : constant String := "/api/schema/validate";
   Path_OTP_Request     : constant String := "/api/auth/otp/request";
   Path_OTP_Verify      : constant String := "/api/auth/otp/verify";
   Path_Logout          : constant String := "/api/auth/logout";
   Path_Me              : constant String := "/api/me";
   Path_Items           : constant String := "/api/items";
   Path_Item_By_ID      : constant String := "/api/items/:id";
   Path_Items_Batch     : constant String := "/api/items/batch";
   Path_Admin_Audit     : constant String := "/api/admin/audit";
   Path_Bookend_Blocked : constant String := "/api/blocked-by-bookend";

   Max_Demo_Body_Bytes : constant := 2_048;

   package Email_Strings renames Vault_DTO.Email_Strings;
   package Code_Strings renames Vault_DTO.Code_Strings;
   package Title_Strings renames Vault_DTO.Title_Strings;
   package Body_Strings renames Vault_DTO.Body_Strings;
   package Tag_Strings renames Vault_DTO.Tag_Strings;

   subtype OTP_Request_DTO is Vault_DTO.OTP_Request_DTO;
   Default_OTP_Request : OTP_Request_DTO renames
     Vault_DTO.Default_OTP_Request_DTO;

   subtype OTP_Verify_DTO is Vault_DTO.OTP_Verify_DTO;
   Default_OTP_Verify : OTP_Verify_DTO renames
     Vault_DTO.Default_OTP_Verify_DTO;

   subtype Create_Item_DTO is Vault_DTO.Create_Item_DTO;
   Default_Create_Item : Create_Item_DTO renames
     Vault_DTO.Default_Create_Item_DTO;

   subtype Enrich_Result_DTO is Vault_DTO.Enrich_Result_DTO;
   Default_Enrich_Result : Enrich_Result_DTO renames
     Vault_DTO.Default_Enrich_Result_DTO;

   subtype Batch_Items_DTO is Vault_DTO.Batch_Items_DTO;
   Default_Batch_Items : Batch_Items_DTO renames
     Vault_DTO.Default_Batch_Items_DTO;

   procedure Build_Vault_Routes (Table : out Route_Table);

   procedure Parse_OTP_Request
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out OTP_Request_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Err_Body_Len <= Err_Body'Length;

   procedure Parse_OTP_Verify
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out OTP_Verify_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Err_Body_Len <= Err_Body'Length;

   procedure Parse_Create_Item
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out Create_Item_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Err_Body_Len <= Err_Body'Length;

   procedure Parse_Enrich_Result
     (Body_Bytes : HTTP2.Types.Octet_Array;
      Result     : out Enrich_Result_DTO;
      OK         : out Boolean);

   procedure Build_Mailpit_Request
     (Mailpit_Host : String;
      Mailpit_Port : HTTP_Client.Types.Port_Number;
      Recipient    : Email_Strings.Bounded_String;
      OTP_Code     : String;
      Out_Req      : out HTTP_Client.Types.Request_Spec;
      Out_Body     : in out HTTP2.Types.Octet_Array;
      Out_Body_Len : out Natural;
      OK           : out Boolean)
     with Pre  => Out_Body'Length >=
                    HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
                  and then OTP_Code'Length <= 64,
          Post => Out_Body_Len <= Out_Body'Length;

   procedure Build_Enrichment_Request
     (Enrich_Host  : String;
      Enrich_Port  : HTTP_Client.Types.Port_Number;
      Subject      : App_Auth.Types.Bounded_Subject;
      Item         : Create_Item_DTO;
      Out_Req      : out HTTP_Client.Types.Request_Spec;
      Out_Body     : in out HTTP2.Types.Octet_Array;
      Out_Body_Len : out Natural;
      OK           : out Boolean)
     with Pre  => Out_Body'Length >=
                    HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes,
          Post => Out_Body_Len <= Out_Body'Length;

   procedure Write_Schema_Valid_Response
     (Valid_All   : Boolean;
      Tables_Done : Natural;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_OTP_Sent_Response
     (Email       : Email_Strings.Bounded_String;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Session_Auth_Response
     (Email       : Email_Strings.Bounded_String;
      Set_Cookie  : App_Session_Management.Types.Bounded_Set_Cookie;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Logout_Response
     (Set_Cookie  : App_Session_Management.Types.Bounded_Set_Cookie;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Me_Response
     (Subject     : App_Auth.Types.Bounded_Subject;
      Grants      : App_Auth.Types.Grant_Set;
      Query       : Bounded_Path;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Item_Created_Response
     (Item_ID     : Interfaces.Integer_64;
      Subject     : App_Auth.Types.Bounded_Subject;
      Item        : Create_Item_DTO;
      Enriched    : Enrich_Result_DTO;
      Trace       : Execution_Trace;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Parse_Batch_Items
     (Head            : Request_Head;
      Request_Body    : HTTP2.Types.Octet_Array;
      Body_Overflowed : Boolean;
      DTO             : out Batch_Items_DTO;
      OK              : out Boolean;
      Err_Headers     : out HTTP2.HPACK.Field_List;
      Err_Body        : out HTTP2.Types.Octet_Array;
      Err_Body_Len    : out Natural;
      HTTP_Status     : out HTTP_Status_Code)
     with Pre  => Err_Body'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Err_Body_Len <= Err_Body'Length;

   procedure Write_Item_Found_Response
     (Row         : Vault_Schema.Vault_Item_Row;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Items_Query_Response
     (Min_Risk       : Interfaces.Integer_32;
      Limit_Val      : Interfaces.Integer_64;
      Matching_Count : Interfaces.Integer_64;
      Head_Only      : Boolean;
      Headers        : out HTTP2.HPACK.Field_List;
      Body_Buf       : out HTTP2.Types.Octet_Array;
      Body_Len       : out Natural;
      HTTP_Status    : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Batch_Items_Response
     (Committed   : Boolean;
      First_ID    : Interfaces.Integer_64;
      Second_ID   : Interfaces.Integer_64;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

   procedure Write_Admin_Audit_Response
     (Subject     : App_Auth.Types.Bounded_Subject;
      Total_Items : Interfaces.Integer_64;
      Head_Only   : Boolean;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= HTTP2_Webserver.App.Max_JSON_Resp_Bytes,
          Post => Body_Len <= Body_Buf'Length;

end Vault_Handlers;
