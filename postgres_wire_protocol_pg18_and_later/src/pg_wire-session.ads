--  Sans-I/O PostgreSQL Wire Protocol v3.2 (PG 18+) frontend session state
--  machine combining protocol transitions, security checks, and wire codecs.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;
with PG_Wire.Frontend; use PG_Wire.Frontend;
with PG_Wire.Backend; use PG_Wire.Backend;

package PG_Wire.Session
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_32;

   type Session_Phase is
     (Phase_Initial,
      Phase_Awaiting_SSL,
      Phase_Awaiting_GSS,
      Phase_TLS_Handshake,
      Phase_GSS_Handshake,
      Phase_Authenticating,
      Phase_Backend_Starting,
      Phase_Ready,
      Phase_Simple_Query,
      Phase_Extended_Query,
      Phase_Function_Call,
      Phase_Copy_In,
      Phase_Copy_Out,
      Phase_Copy_Both,
      Phase_Cancel_Sent,
      Phase_Terminated,
      Phase_Failed);

   type Auth_Substate is
     (Auth_State_None,
      Auth_State_Need_Cleartext,
      Auth_State_Need_MD5,
      Auth_State_Need_GSS_Initial,
      Auth_State_Need_GSS_Continue,
      Auth_State_Need_SASL_Initial,
      Auth_State_Need_SASL_Continue,
      Auth_State_Expect_Ok_After_Final,
      Auth_State_Complete);

   Param_Value_Max : constant := 128;
   subtype Param_Value_Length is Natural range 0 .. Param_Value_Max;

   type Param_Entry is record
      Is_Set    : Boolean            := False;
      Truncated : Boolean            := False;
      Length    : Param_Value_Length := 0;
      Value     : Octet_Array (1 .. Param_Value_Max) := [others => 0];
   end record;

   function Param_Equals
     (Entry_V : Param_Entry;
      Target  : Octet_Array) return Boolean;

   --  Tracked PG 18 ParameterStatus runtime settings.
   type Session_Parameters is record
      Server_Version              : Param_Entry;
      Client_Encoding             : Param_Entry;
      Server_Encoding             : Param_Entry;
      Time_Zone                   : Param_Entry;
      Date_Style                  : Param_Entry;
      Interval_Style              : Param_Entry;
      Application_Name            : Param_Entry;
      Session_Authorization       : Param_Entry;
      Standard_Conforming_Strings : Param_Entry;
      Integer_Datetimes           : Param_Entry;
      In_Hot_Standby              : Param_Entry;
      Default_Tx_Read_Only        : Param_Entry;
      Is_Superuser                : Param_Entry;
      SCRAM_Iterations            : Param_Entry;
      Search_Path                 : Param_Entry;
   end record;

   Max_Pending_Syncs : constant := 65_535;
   subtype Pending_Sync_Count is Natural range 0 .. Max_Pending_Syncs;

   type Session_State is record
      Phase                 : Session_Phase      := Phase_Initial;
      Pre_Copy_Phase        : Session_Phase      := Phase_Ready;
      Auth_State            : Auth_Substate      := Auth_State_None;
      Requested_Version     : Protocol_Version   := Protocol_Version_3_2;
      Negotiated_Version    : Protocol_Version   := Protocol_Version_3_2;
      Protocol_Downgraded   : Boolean            := False;
      Rejected_Option_Count : Natural            := 0;
      Tx_Status             : Transaction_Status := Tx_Idle;
      Pending_Syncs         : Pending_Sync_Count := 0;
      Has_Backend_Key       : Boolean            := False;
      Backend_Key           : Cancel_Key;
      SSL_Rejected          : Boolean            := False;
      GSS_Rejected          : Boolean            := False;
      TLS_Active            : Boolean            := False;
      GSS_Active            : Boolean            := False;
      Copy_Format           : Format_Code        := Format_Text;
      Copy_Column_Count     : Natural            := 0;
      Params                : Session_Parameters;
   end record;

   function Is_Post_Auth_Phase (P : Session_Phase) return Boolean is
     (P in Phase_Ready | Phase_Simple_Query | Phase_Extended_Query
         | Phase_Function_Call | Phase_Copy_In | Phase_Copy_Out
         | Phase_Copy_Both);

   procedure Initialize (State : out Session_State)
     with Post => State.Phase = Phase_Initial
                  and then State.Pending_Syncs = 0
                  and then not State.Has_Backend_Key;

   --  Pre-startup transport encryption negotiation.
   procedure Begin_SSL_Request
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Awaiting_SSL and then Last = 8
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Begin_GSSENC_Request
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Awaiting_GSS and then Last = 8
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Begin_Direct_TLS
     (State  : in out Session_State;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_TLS_Handshake
        else
          State.Phase = State.Phase'Old);

   procedure On_SSL_Response
     (State    : in out Session_State;
      Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          (if Accepted then
             State.Phase = Phase_TLS_Handshake
           else
             State.Phase = Phase_Initial and then State.SSL_Rejected)
        else
          not Accepted);

   procedure On_GSSENC_Response
     (State    : in out Session_State;
      Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          (if Accepted then
             State.Phase = Phase_GSS_Handshake
           else
             State.Phase = Phase_Initial and then State.GSS_Rejected)
        else
          not Accepted);

   procedure Complete_Transport_Handshake
     (State  : in out Session_State;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Initial
          and then (State.TLS_Active or else State.GSS_Active)
        else
          State.Phase = State.Phase'Old);

   --  Startup & cancellation.
   procedure Send_Startup
     (State     : in out Session_State;
      Params    : Startup_Param_Array;
      Param_Buf : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status;
      Version   : Protocol_Version := Protocol_Version_3_2)
     with Pre  => (for all I in Params'Range =>
                     Span_In_Bounds (Params (I).Name, Param_Buf)
                     and then Span_In_Bounds (Params (I).Value, Param_Buf)),
          Post =>
            (if Is_OK (Status) then
               State.Phase = Phase_Authenticating
               and then State.Requested_Version = Version
               and then State.Negotiated_Version = Version
               and then Last >= 9
               and then Last <= Output'Length
             else
               Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Simple_Startup
     (State            : in out Session_State;
      User             : Octet_Array;
      Database         : Octet_Array;
      Application_Name : Octet_Array;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status;
      Version          : Protocol_Version := Protocol_Version_3_2)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Authenticating
          and then State.Requested_Version = Version
          and then State.Negotiated_Version = Version
          and then Last >= 9
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Cancel_Request
     (State  : Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Has_Backend_Key
          and then Last >= 16
          and then Last <= Output'Length
        else
          Last = 0);

   --  Authentication responses.
   procedure Send_Password
     (State    : in out Session_State;
      Password : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Authenticating
          and then Last >= 6
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Send_SASL_Initial
     (State            : in out Session_State;
      Mechanism        : Octet_Array;
      Initial_Data     : Octet_Array;
      Has_Initial_Data : Boolean;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Authenticating
          and then State.Auth_State = Auth_State_Need_SASL_Continue
          and then Last >= 11
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Send_SASL_Response
     (State  : Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Authenticating
          and then Last >= 5
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Send_GSS_Response
     (State  : in out Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Authenticating
          and then State.Auth_State = Auth_State_Need_GSS_Continue
          and then Last >= 5
          and then Last <= Output'Length
        else
          Last = 0);

   --  Simple Query, Extended Query, Function Call, COPY, and Terminate.
   procedure Send_Simple_Query
     (State  : in out Session_State;
      SQL    : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Simple_Query
          and then Last >= 6
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Parse
     (State           : in out Session_State;
      Statement       : Octet_Array;
      Query           : Octet_Array;
      Param_Type_OIDs : OID_Array;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Extended_Query
          and then Last >= 9
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Bind
     (State          : in out Session_State;
      Portal         : Octet_Array;
      Statement      : Octet_Array;
      Param_Formats  : Format_Code_Array;
      Param_Values   : Nullable_Span_Array;
      Param_Buf      : Octet_Array;
      Result_Formats : Format_Code_Array;
      Output         : in out Octet_Array;
      Last           : out Byte_Count;
      Status         : out Wire_Status)
     with Pre  => (for all I in Param_Values'Range =>
                     Param_Values (I).Is_Null
                     or else Span_In_Bounds (Param_Values (I).Span,
                                             Param_Buf)),
          Post =>
            (if Is_OK (Status) then
               State.Phase = Phase_Extended_Query
               and then Last >= 13
               and then Last <= Output'Length
             else
               Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Describe
     (State  : in out Session_State;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Extended_Query
          and then Last >= 7
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Execute
     (State    : in out Session_State;
      Portal   : Octet_Array;
      Max_Rows : Row_Limit;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Extended_Query
          and then Last >= 10
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Close
     (State  : in out Session_State;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Extended_Query
          and then Last >= 7
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Flush
     (State  : Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5 and then Output'Length >= 5
        else
          Last = 0);

   procedure Send_Sync
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5 and then Output'Length >= 5
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Function_Call
     (State         : in out Session_State;
      Function_OID  : OID;
      Arg_Formats   : Format_Code_Array;
      Arg_Values    : Nullable_Span_Array;
      Arg_Buf       : Octet_Array;
      Result_Format : Format_Code;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Wire_Status)
     with Pre  => (for all I in Arg_Values'Range =>
                     Arg_Values (I).Is_Null
                     or else Span_In_Bounds (Arg_Values (I).Span, Arg_Buf)),
          Post =>
            (if Is_OK (Status) then
               State.Phase = Phase_Function_Call
               and then Last >= 15
               and then Last <= Output'Length
             else
               Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Copy_Data
     (State  : Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase in Phase_Copy_In | Phase_Copy_Both
          and then Last >= 5
          and then Last <= Output'Length
        else
          Last = 0);

   procedure Send_Copy_Done
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then (if State.Phase'Old = Phase_Copy_Both then
                      State.Phase = Phase_Copy_Out
                    else
                      State.Phase = State.Pre_Copy_Phase)
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Copy_Fail
     (State     : in out Session_State;
      Error_Msg : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = State.Pre_Copy_Phase
          and then Last >= 6
          and then Last <= Output'Length
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   procedure Send_Terminate
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = Phase_Terminated
          and then Last = 5
          and then Output'Length >= 5
        else
          Last = 0 and then State.Phase = State.Phase'Old);

   --  Central backend message dispatcher & state transition handler.
   procedure On_Backend_Message
     (State   : in out Session_State;
      Kind    : Backend_Message_Kind;
      Payload : Octet_Array;
      Status  : out Wire_Status);

end PG_Wire.Session;
