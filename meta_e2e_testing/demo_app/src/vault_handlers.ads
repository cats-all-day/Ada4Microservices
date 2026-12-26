--  Pure SPARK Gold route definitions, typed JSON DTO codecs, outbound HTTP
--  request builders (Mailpit + internal vault_enrichment), and response
--  writers for vault_api.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP_Client.Types;
with JSON_Binder.Bounded_Strings;
with App_Auth.Types;
with App_Session_Management.Types;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;
with HTTP2_Router.Pipeline; use HTTP2_Router.Pipeline;
with HTTP2_Webserver.App;
with HTTP2_Webserver.Config;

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

   Path_Schema_Validate : constant String := "/api/schema/validate";
   Path_OTP_Request     : constant String := "/api/auth/otp/request";
   Path_OTP_Verify      : constant String := "/api/auth/otp/verify";
   Path_Logout          : constant String := "/api/auth/logout";
   Path_Me              : constant String := "/api/me";
   Path_Items           : constant String := "/api/items";
   Path_Admin_Audit     : constant String := "/api/admin/audit";
   Path_Bookend_Blocked : constant String := "/api/blocked-by-bookend";

   Max_Demo_Body_Bytes : constant := 2_048;
   Max_Email_Len       : constant := 128;
   Max_Code_Len        : constant := 64;
   Max_Title_Len       : constant := 128;
   Max_Item_Body_Len   : constant := 512;
   Max_Tag_Len         : constant := 32;

   package Email_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Email_Len);

   package Code_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Code_Len);

   package Title_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Title_Len);

   package Body_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Item_Body_Len);

   package Tag_Strings is new JSON_Binder.Bounded_Strings
     (Max_Length => Max_Tag_Len);

   type OTP_Request_DTO is record
      Email : Email_Strings.Bounded_String := Email_Strings.Empty_String;
   end record;

   Default_OTP_Request : constant OTP_Request_DTO :=
     (Email => Email_Strings.Empty_String);

   type OTP_Verify_DTO is record
      Email : Email_Strings.Bounded_String := Email_Strings.Empty_String;
      Code  : Code_Strings.Bounded_String  := Code_Strings.Empty_String;
   end record;

   Default_OTP_Verify : constant OTP_Verify_DTO :=
     (Email => Email_Strings.Empty_String,
      Code  => Code_Strings.Empty_String);

   type Create_Item_DTO is record
      Title                   : Title_Strings.Bounded_String :=
        Title_Strings.Empty_String;
      Body_Text               : Body_Strings.Bounded_String  :=
        Body_Strings.Empty_String;
      Priority                : Interfaces.Integer_64        := 3;
      Simulate_Upstream_Error : Boolean                      := False;
   end record;

   Default_Create_Item : constant Create_Item_DTO :=
     (Title                   => Title_Strings.Empty_String,
      Body_Text               => Body_Strings.Empty_String,
      Priority                => 3,
      Simulate_Upstream_Error => False);

   type Enrich_Result_DTO is record
      Served_By      : Tag_Strings.Bounded_String   :=
        Tag_Strings.Empty_String;
      Subject        : Email_Strings.Bounded_String :=
        Email_Strings.Empty_String;
      Title          : Title_Strings.Bounded_String :=
        Title_Strings.Empty_String;
      Enrichment_Tag : Tag_Strings.Bounded_String   :=
        Tag_Strings.Empty_String;
      Risk_Score     : Interfaces.Integer_64        := 0;
      Word_Count     : Interfaces.Integer_64        := 0;
   end record;

   Default_Enrich_Result : constant Enrich_Result_DTO :=
     (Served_By      => Tag_Strings.Empty_String,
      Subject        => Email_Strings.Empty_String,
      Title          => Title_Strings.Empty_String,
      Enrichment_Tag => Tag_Strings.Empty_String,
      Risk_Score     => 0,
      Word_Count     => 0);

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
