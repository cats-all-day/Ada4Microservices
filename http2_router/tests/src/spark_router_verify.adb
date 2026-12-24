--  Implementation of Spark_Router_Verify typed DTO codecs and handler.

package body Spark_Router_Verify
  with SPARK_Mode => On
is
   procedure Decode_Quantity is new Decode_Bounded_Int
     (Target_Int => Item_Quantity);

   procedure Decode_Create_Item
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Create_Item_Request;
      Status : out Bind_Status)
   is
      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
      Qty      : Item_Quantity;
   begin
      Value := Default_Create_Item_Request;
      Init_Tracker (Tracker, Field_Count => 2, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 2);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "name") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Name_Strings.Decode (Input, State, Value.Name, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "quantity") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Quantity (Input, State, Qty, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Value.Quantity := Qty;
         else
            Handle_Unknown_Field (Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
         end if;
      end loop;

      Validate_Required_Fields (Tracker, Input, State, Status);
   end Decode_Create_Item;

   procedure Encode_Create_Item_Response
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Create_Item_Response;
      Status : out Bind_Status)
   is
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Bool_Field (State, Output, "accepted", Value.Accepted, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Int64_Field
        (State, Output, "item_id", Interfaces.Integer_64 (Value.Item_Id),
         Status);
      if not Is_OK (Status) then
         return;
      end if;

      Name_Strings.Encode_Field (State, Output, "name", Value.Name, Status);
      if not Is_OK (Status) then
         return;
      end if;

      End_Object (State, Output, Status);
   end Encode_Create_Item_Response;

   procedure Handle_Create_Item
     (Request     : Create_Item_Request;
      Response    : out Create_Item_Response;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean)
   is
   begin
      Response :=
        (Accepted => True,
         Item_Id  => Request.Quantity,
         Name     => Request.Name);
      HTTP_Status := Status_201_Created;
      OK          := True;
   end Handle_Create_Item;

   procedure Extract_Router_Subject
     (Session : Router_Session_Record;
      Subject : out Bounded_Subject;
      OK      : out Boolean)
   is
   begin
      if Is_Valid_Subject (Session.Subject) then
         Subject := Session.Subject;
         OK      := True;
      else
         Subject := Empty_Subject;
         OK      := False;
      end if;
   end Extract_Router_Subject;

   procedure Router_Lookup_Grants
     (Subject : Bounded_Subject;
      Grants  : out Grant_Set;
      Found   : out Boolean)
   is
      Writer : constant Bounded_Subject := Make_Subject ("writer");
      Admin  : constant Bounded_Subject := Make_Subject ("admin");
      Viewer : constant Bounded_Subject := Make_Subject ("viewer");
      Status : Auth_Status;
   begin
      Grants := Empty_Grant_Set;
      Found  := False;

      if Subjects_Equal (Subject, Writer) then
         Add_Grant (Grants, Grant_Items_Write, Status);
         if not App_Auth.Types.Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Found := True;
      elsif Subjects_Equal (Subject, Admin) then
         Add_Grant (Grants, Grant_Items_Write, Status);
         if not App_Auth.Types.Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Add_Grant (Grants, Grant_Items_Admin, Status);
         if not App_Auth.Types.Is_OK (Status) then
            Grants := Empty_Grant_Set;
            return;
         end if;
         Found := True;
      elsif Subjects_Equal (Subject, Viewer) then
         Found := True;
      end if;
   end Router_Lookup_Grants;

   procedure Internal_Create_Item_Checked
     (Principal : Authenticated_Principal;
      Witness   : Grant_Witness;
      Accepted  : out Boolean)
   is
      pragma Unreferenced (Principal, Witness);
   begin
      Accepted := True;
   end Internal_Create_Item_Checked;

   procedure Dispatch_Protected_Write
     (Match       : Match_Result;
      Method      : HTTP_Method;
      Principal   : Authenticated_Principal;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code;
      Executed    : out Boolean)
   is
      Decision : Auth_Decision;
      Witness  : Grant_Witness;
      W_Status : Auth_Status;
   begin
      Body_Buf := [others => 0];
      Body_Len := 0;
      Executed := False;

      Authorize_Match (Match, Principal, Decision);
      if Decision.Kind /= Decision_Allow then
         Build_Auth_Error_Response
           (Decision, Method, Headers, Body_Buf, Body_Len);
         HTTP_Status := Decision.HTTP_Status;
         return;
      end if;

      Acquire_Grant_Witness (Principal, Grant_Items_Write, Witness, W_Status);
      if not App_Auth.Types.Is_OK (W_Status) then
         if W_Status = Auth_Unauthenticated then
            Decision :=
              (Kind        => Decision_Unauthorized,
               HTTP_Status => Status_401_Unauthorized,
               Status      => Auth_Unauthenticated);
         else
            Decision :=
              (Kind        => Decision_Forbidden,
               HTTP_Status => Status_403_Forbidden,
               Status      => Auth_Forbidden);
         end if;
         Build_Auth_Error_Response
           (Decision, Method, Headers, Body_Buf, Body_Len);
         HTTP_Status := Decision.HTTP_Status;
         return;
      end if;

      Internal_Create_Item_Checked (Principal, Witness, Executed);
      Build_Basic_Response_Headers
        (Status_200_OK, Content_Type_JSON, 0, Headers);
      HTTP_Status := Status_200_OK;
   end Dispatch_Protected_Write;

   procedure Append_Order_Event
     (Ctx  : in out Pipeline_Test_Context;
      Kind : Order_Event_Kind;
      ID   : Natural);

   procedure Append_Order_Event
     (Ctx  : in out Pipeline_Test_Context;
      Kind : Order_Event_Kind;
      ID   : Natural)
   is
   begin
      if Ctx.Log_Count < Max_Order_Log then
         Ctx.Log_Count := Ctx.Log_Count + 1;
         Ctx.Log (Ctx.Log_Count) := (Kind => Kind, ID => ID);
      end if;
   end Append_Order_Event;

   procedure Demo_Before_Auth_Step
     (Step_ID  : Middleware_Step_ID;
      Ctx      : in out Pipeline_Test_Context;
      Decision : out Step_Decision)
   is
   begin
      Append_Order_Event (Ctx, Evt_Before_Step, Natural (Step_ID));
      if Ctx.Reject_Before_Step = Natural (Step_ID) then
         Decision := Reject_Decision (Ctx.Before_Reject_Code);
      else
         Decision := Continue_Decision;
      end if;
   end Demo_Before_Auth_Step;

   procedure Demo_Authenticate_Request
     (Ctx       : in out Pipeline_Test_Context;
      Principal : out Authenticated_Principal)
   is
      A_Status : Auth_Status;
   begin
      Append_Order_Event (Ctx, Evt_Auth_Lookup, 0);
      Router_Session_Auth.Authenticate_Session
        (Ctx.Session, Ctx.Now, Principal, A_Status);
      if not App_Auth.Types.Is_OK (A_Status) then
         Principal := Unauthenticated_Principal;
      end if;
   end Demo_Authenticate_Request;

   procedure Demo_After_Auth_Step
     (Step_ID   : Middleware_Step_ID;
      Principal : Authenticated_Principal;
      Ctx       : in out Pipeline_Test_Context;
      Decision  : out Step_Decision)
   is
      pragma Unreferenced (Principal);
   begin
      Append_Order_Event (Ctx, Evt_After_Step, Natural (Step_ID));
      if Ctx.Reject_After_Step = Natural (Step_ID) then
         Decision := Reject_Decision (Ctx.After_Reject_Code);
      else
         Decision := Continue_Decision;
      end if;
   end Demo_After_Auth_Step;

   procedure Demo_Invoke_Handler
     (Handler     : Natural;
      Principal   : Authenticated_Principal;
      Ctx         : in out Pipeline_Test_Context;
      HTTP_Status : out HTTP_Status_Code)
   is
      pragma Unreferenced (Principal);
   begin
      Append_Order_Event (Ctx, Evt_Handler, Handler);
      HTTP_Status := Status_200_OK;
   end Demo_Invoke_Handler;

   procedure Execute_Matched_Pipeline
     (Match     : Match_Result;
      Ctx       : in out Pipeline_Test_Context;
      Principal : out Authenticated_Principal;
      Trace     : out Execution_Trace)
   is
   begin
      Demo_Pipeline_Runner.Execute
        (Pipeline  => Match.Pipeline,
         Handler   => Natural (Match.Handler),
         Ctx       => Ctx,
         Principal => Principal,
         Trace     => Trace);
   end Execute_Matched_Pipeline;

end Spark_Router_Verify;
