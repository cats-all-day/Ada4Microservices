--  SPARK_Mode => On verification unit instantiating HTTP2_Router.JSON_Endpoint
--  and HTTP2_Router.JSON_Glue.Encode_Typed_Response on realistic typed DTOs.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with JSON_Parser.Types;
with JSON_Binder.Types;   use JSON_Binder.Types;
with JSON_Binder.Decoder; use JSON_Binder.Decoder;
with JSON_Binder.Writer;  use JSON_Binder.Writer;
with JSON_Binder.Bounded_Strings;
with App_Auth.Types;      use App_Auth.Types;
with App_Auth.Principal;  use App_Auth.Principal;
with App_Auth.Principal.Session_Provider;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Auth;     use HTTP2_Router.Auth;
with HTTP2_Router.Pipeline; use HTTP2_Router.Pipeline;
with HTTP2_Router.Pipeline.Runner;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;
with HTTP2_Router.JSON_Glue;
with HTTP2_Router.JSON_Endpoint;

package Spark_Router_Verify
  with SPARK_Mode => On
is
   subtype Item_Quantity is Positive range 1 .. 10_000;
   package Name_Strings is new JSON_Binder.Bounded_Strings (Max_Length => 64);

   type Create_Item_Request is record
      Name     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
      Quantity : Item_Quantity := 1;
   end record;

   Default_Create_Item_Request : constant Create_Item_Request :=
     (Name     => (Length => 0, Data => [others => 0]),
      Quantity => 1);

   type Create_Item_Response is record
      Accepted : Boolean       := False;
      Item_Id  : Item_Quantity := 1;
      Name     : Name_Strings.Bounded_String :=
        (Length => 0, Data => [others => 0]);
   end record;

   Default_Create_Item_Response : constant Create_Item_Response :=
     (Accepted => False,
      Item_Id  => 1,
      Name     => (Length => 0, Data => [others => 0]));

   procedure Decode_Create_Item
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Create_Item_Request;
      Status : out Bind_Status)
     with Pre  => Decoder_Valid (State, Input),
          Post => Decoder_Valid (State, Input);

   procedure Encode_Create_Item_Response
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Create_Item_Response;
      Status : out Bind_Status)
     with Pre  => Writer_Valid (State, Output),
          Post => Writer_Valid (State, Output);

   procedure Handle_Create_Item
     (Request     : Create_Item_Request;
      Response    : out Create_Item_Response;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean);

   package Create_Item_Endpoint is new HTTP2_Router.JSON_Endpoint
     (Request_Type     => Create_Item_Request,
      Default_Request  => Default_Create_Item_Request,
      Response_Type    => Create_Item_Response,
      Default_Response => Default_Create_Item_Response,
      Decode_Request   => Decode_Create_Item,
      Encode_Response  => Encode_Create_Item_Response,
      Handle_Request   => Handle_Create_Item);

   procedure Encode_Item_GET_Response is
     new HTTP2_Router.JSON_Glue.Encode_Typed_Response
       (Response_Type    => Create_Item_Response,
        Default_Response => Default_Create_Item_Response,
        Encode_Response  => Encode_Create_Item_Response);

   --  Generic SPARK proof instantiation covering Lookup_Grants(Subject),
   --  route-level policy evaluation, 401/403 mapping, and method-level
   --  Pre / capability witness checks.
   use type Interfaces.Integer_64;

   subtype Router_Timestamp is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;

   type Router_Session_Record is record
      Subject    : Bounded_Subject  := (Data => [others => 0], Length => 0);
      Expires_At : Router_Timestamp := 0;
      Revoked    : Boolean          := False;
   end record;

   function Is_Router_Session_Active
     (Session : Router_Session_Record;
      Now     : Router_Timestamp) return Boolean
   is (Is_Valid_Subject (Session.Subject)
       and then not Session.Revoked
       and then Now < Session.Expires_At);

   procedure Extract_Router_Subject
     (Session : Router_Session_Record;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
     with Post =>
       (if OK then Is_Valid_Subject (Subject) else Subject.Length = 0);

   procedure Router_Lookup_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
     with Post => (if Found then Is_Valid_Grant_Set (Grants));

   package Router_Session_Auth is new App_Auth.Principal.Session_Provider
     (Session_Type      => Router_Session_Record,
      Timestamp_Type    => Router_Timestamp,
      Is_Session_Active => Is_Router_Session_Active,
      Extract_Subject   => Extract_Router_Subject,
      Lookup_Grants     => Router_Lookup_Grants);

   Grant_Items_Write : constant Bounded_Grant :=
     (Data =>
        [1 => Character'Pos ('i'), 2 => Character'Pos ('t'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('m'),
         5 => Character'Pos ('s'), 6 => Character'Pos (':'),
         7 => Character'Pos ('w'), 8 => Character'Pos ('r'),
         9 => Character'Pos ('i'), 10 => Character'Pos ('t'),
         11 => Character'Pos ('e'), others => 0],
      Length => 11);

   Grant_Items_Admin : constant Bounded_Grant :=
     (Data =>
        [1 => Character'Pos ('i'), 2 => Character'Pos ('t'),
         3 => Character'Pos ('e'), 4 => Character'Pos ('m'),
         5 => Character'Pos ('s'), 6 => Character'Pos (':'),
         7 => Character'Pos ('a'), 8 => Character'Pos ('d'),
         9 => Character'Pos ('m'), 10 => Character'Pos ('i'),
         11 => Character'Pos ('n'), others => 0],
      Length => 11);

   --  Internal method protected statically by Pre => Require_Grant.
   procedure Internal_Create_Item_Checked
     (Principal : Authenticated_Principal;
      Witness   : Grant_Witness;
      Accepted  : out Boolean)
     with Pre  => Require_Grant (Principal, Grant_Items_Write)
                  and then Grant_Witness_Matches
                             (Witness, Principal, Grant_Items_Write),
          Post => Accepted;

   --  Verified routed auth pipeline: evaluates Match_Result.Auth_Policy,
   --  emits 401/403 HTTP/2 error responses on denial, or acquires a
   --  Grant_Witness and invokes Internal_Create_Item_Checked on allow.
   procedure Dispatch_Protected_Write
     (Match       : Match_Result;
      Method      : HTTP_Method;
      Principal   : Authenticated_Principal;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code;
      Executed    : out Boolean)
     with Pre  => Match.Outcome = Match_OK
                  and then Body_Buf'Length >= Max_Auth_Error_Body_Size,
          Post => Body_Len <= Body_Buf'Length
                  and then (if Executed then
                              HTTP_Status = Status_200_OK
                              and then Require_Grant
                                         (Principal, Grant_Items_Write)
                            else
                              HTTP_Status = Status_401_Unauthorized
                              or else HTTP_Status = Status_403_Forbidden);

   --  Generic SPARK proof instantiation of HTTP2_Router.Pipeline.Runner
   --  verifying compile-time fixed three-phase ordering
   --  (before_auth -> during_auth -> after_auth -> handler) and fail-closed
   --  short-circuiting.
   Step_Before_Edge_Check  : constant Middleware_Step_ID := 1;
   Step_Before_Header_Gate : constant Middleware_Step_ID := 2;
   Step_After_Tenant_Check : constant Middleware_Step_ID := 10;
   Step_After_Audit_Tag    : constant Middleware_Step_ID := 11;

   Max_Order_Log : constant := 24;
   subtype Order_Log_Count is Natural range 0 .. Max_Order_Log;
   subtype Order_Log_Index is Positive range 1 .. Max_Order_Log;

   type Order_Event_Kind is
     (Evt_None,
      Evt_Before_Step,
      Evt_Auth_Lookup,
      Evt_After_Step,
      Evt_Handler);

   type Order_Event is record
      Kind : Order_Event_Kind := Evt_None;
      ID   : Natural          := 0;
   end record;

   type Order_Event_Array is array (Order_Log_Index) of Order_Event;

   type Pipeline_Test_Context is record
      Session            : Router_Session_Record :=
        (Subject    => (Data => [others => 0], Length => 0),
         Expires_At => 0,
         Revoked    => False);
      Now                : Router_Timestamp := 0;
      Reject_Before_Step : Natural          := 0;
      Before_Reject_Code : HTTP_Status_Code := Status_400_Bad_Request;
      Reject_After_Step  : Natural          := 0;
      After_Reject_Code  : HTTP_Status_Code := Status_403_Forbidden;
      Log                : Order_Event_Array :=
        [others => (Kind => Evt_None, ID => 0)];
      Log_Count          : Order_Log_Count  := 0;
   end record;

   procedure Demo_Before_Auth_Step
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Pipeline_Test_Context;
      Decision : out Step_Decision);

   procedure Demo_Authenticate_Request
     (Ctx       : in out Pipeline_Test_Context;
      Principal : out Authenticated_Principal);

   procedure Demo_After_Auth_Step
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Pipeline_Test_Context;
      Decision  : out Step_Decision);

   procedure Demo_Invoke_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Pipeline_Test_Context;
      HTTP_Status : out HTTP_Status_Code);

   package Demo_Pipeline_Runner is new HTTP2_Router.Pipeline.Runner
     (Request_Context      => Pipeline_Test_Context,
      Run_Before_Auth_Step => Demo_Before_Auth_Step,
      Authenticate_Request => Demo_Authenticate_Request,
      Run_After_Auth_Step  => Demo_After_Auth_Step,
      Invoke_Handler       => Demo_Invoke_Handler);

   procedure Execute_Matched_Pipeline
     (Match     : Match_Result;
      Ctx       : in out Pipeline_Test_Context;
      Principal : out Authenticated_Principal;
      Trace     : out Execution_Trace)
     with Pre  => Match.Outcome = Match_OK,
          Post => Pipeline_Ordering_Valid (Match.Pipeline, Trace, Principal);

end Spark_Router_Verify;
