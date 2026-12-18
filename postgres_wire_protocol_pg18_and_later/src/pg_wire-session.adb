--  Implementation of PG_Wire.Session Sans-I/O state machine.

package body PG_Wire.Session
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;

   procedure Store_Param
     (Target  : out Param_Entry;
      Buf     : Octet_Array;
      Span    : Byte_Span)
     with Pre => Span_In_Bounds (Span, Buf);

   procedure Apply_Parameter_Status
     (Params  : in out Session_Parameters;
      Payload : Octet_Array;
      Info    : Parameter_Status_Info)
     with Pre => Span_In_Bounds (Info.Name, Payload)
                 and then Span_In_Bounds (Info.Value, Payload);

   procedure Handle_Authentication
     (State   : in out Session_State;
      Payload : Octet_Array;
      Status  : out Wire_Status)
     with Pre => State.Phase = Phase_Authenticating;

   procedure Handle_Negotiate_Version
     (State   : in out Session_State;
      Payload : Octet_Array;
      Status  : out Wire_Status)
     with Pre => State.Phase in Phase_Authenticating | Phase_Backend_Starting;

   procedure Store_Param
     (Target  : out Param_Entry;
      Buf     : Octet_Array;
      Span    : Byte_Span)
   is
      Copy_Len : constant Param_Value_Length :=
        (if Span.Length > Param_Value_Max then Param_Value_Max
         else Span.Length);
   begin
      Target := (Is_Set    => True,
                 Truncated => Span.Length > Param_Value_Max,
                 Length    => Copy_Len,
                 Value     => [others => 0]);
      if Copy_Len > 0 then
         for I in 1 .. Copy_Len loop
            Target.Value (I) := Buf (Span.First + I - 1);
         end loop;
      end if;
   end Store_Param;

   procedure Apply_Parameter_Status
     (Params  : in out Session_Parameters;
      Payload : Octet_Array;
      Info    : Parameter_Status_Info)
   is
   begin
      if Span_Equals (Payload, Info.Name, From_String ("server_version"))
      then
         Store_Param (Params.Server_Version, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("client_encoding"))
      then
         Store_Param (Params.Client_Encoding, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("server_encoding"))
      then
         Store_Param (Params.Server_Encoding, Payload, Info.Value);
      elsif Span_Equals (Payload, Info.Name, From_String ("TimeZone")) then
         Store_Param (Params.Time_Zone, Payload, Info.Value);
      elsif Span_Equals (Payload, Info.Name, From_String ("DateStyle")) then
         Store_Param (Params.Date_Style, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("IntervalStyle"))
      then
         Store_Param (Params.Interval_Style, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("application_name"))
      then
         Store_Param (Params.Application_Name, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("session_authorization"))
      then
         Store_Param (Params.Session_Authorization, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name,
               From_String ("standard_conforming_strings"))
      then
         Store_Param
           (Params.Standard_Conforming_Strings, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("integer_datetimes"))
      then
         Store_Param (Params.Integer_Datetimes, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("in_hot_standby"))
      then
         Store_Param (Params.In_Hot_Standby, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name,
               From_String ("default_transaction_read_only"))
      then
         Store_Param (Params.Default_Tx_Read_Only, Payload, Info.Value);
      elsif Span_Equals (Payload, Info.Name, From_String ("is_superuser"))
      then
         Store_Param (Params.Is_Superuser, Payload, Info.Value);
      elsif Span_Equals
              (Payload, Info.Name, From_String ("scram_iterations"))
      then
         Store_Param (Params.SCRAM_Iterations, Payload, Info.Value);
      elsif Span_Equals (Payload, Info.Name, From_String ("search_path"))
      then
         Store_Param (Params.Search_Path, Payload, Info.Value);
      end if;
   end Apply_Parameter_Status;

   procedure Handle_Authentication
     (State   : in out Session_State;
      Payload : Octet_Array;
      Status  : out Wire_Status)
   is
      Auth_M : Auth_Message;
   begin
      Decode_Authentication (Payload, Auth_M, Status);
      if not Is_OK (Status) then
         State.Phase := Phase_Failed;
         return;
      end if;

      case Auth_M.Kind is
         when Auth_Ok =>
            State.Auth_State := Auth_State_Complete;
            State.Phase      := Phase_Backend_Starting;
         when Auth_Cleartext_Password =>
            State.Auth_State := Auth_State_Need_Cleartext;
         when Auth_MD5_Password =>
            State.Auth_State := Auth_State_Need_MD5;
         when Auth_Kerberos_V5 =>
            State.Phase := Phase_Failed;
            Status      := Make_Error (Protocol_State_Violation);
            return;
         when Auth_GSS | Auth_SSPI =>
            State.Auth_State := Auth_State_Need_GSS_Initial;
         when Auth_GSS_Continue =>
            if State.Auth_State /= Auth_State_Need_GSS_Continue then
               State.Phase := Phase_Failed;
               Status      := Make_Error (Protocol_State_Violation);
               return;
            end if;
         when Auth_SASL =>
            State.Auth_State := Auth_State_Need_SASL_Initial;
         when Auth_SASL_Continue =>
            if State.Auth_State /= Auth_State_Need_SASL_Continue then
               State.Phase := Phase_Failed;
               Status      := Make_Error (Protocol_State_Violation);
               return;
            end if;
         when Auth_SASL_Final =>
            if State.Auth_State /= Auth_State_Need_SASL_Continue then
               State.Phase := Phase_Failed;
               Status      := Make_Error (Protocol_State_Violation);
               return;
            end if;
            State.Auth_State := Auth_State_Expect_Ok_After_Final;
      end case;

      Status := Status_OK;
   end Handle_Authentication;

   procedure Handle_Negotiate_Version
     (State   : in out Session_State;
      Payload : Octet_Array;
      Status  : out Wire_Status)
   is
      Info : Negotiate_Version_Info;
   begin
      Decode_Negotiate_Protocol_Version (Payload, Info, Status);
      if not Is_OK (Status) then
         State.Phase := Phase_Failed;
         return;
      end if;

      if Info.Newest_Version.Major /= State.Requested_Version.Major
        or else not Is_Supported_Version (Info.Newest_Version)
        or else Info.Newest_Version.Minor > State.Requested_Version.Minor
      then
         State.Phase := Phase_Failed;
         Status      := Make_Error (Unsupported_Version);
         return;
      end if;

      State.Negotiated_Version    := Info.Newest_Version;
      State.Protocol_Downgraded   :=
        (Info.Newest_Version /= State.Requested_Version);
      State.Rejected_Option_Count := Info.Unrecognized_Count;
      Status                      := Status_OK;
   end Handle_Negotiate_Version;

   function Param_Equals
     (Entry_V : Param_Entry;
      Target  : Octet_Array) return Boolean
   is
   begin
      if not Entry_V.Is_Set or else Entry_V.Length /= Target'Length then
         return False;
      end if;

      if Entry_V.Length = 0 then
         return True;
      end if;

      for I in 1 .. Entry_V.Length loop
         if Entry_V.Value (I) /= Target (Target'First + I - 1) then
            return False;
         end if;
      end loop;
      return True;
   end Param_Equals;

   procedure Initialize (State : out Session_State) is
   begin
      State := (others => <>);
   end Initialize;

   procedure Begin_SSL_Request
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Initial
        or else State.SSL_Rejected
        or else State.TLS_Active
        or else State.GSS_Active
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_SSL_Request (Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Awaiting_SSL;
      end if;
   end Begin_SSL_Request;

   procedure Begin_GSSENC_Request
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Initial
        or else State.GSS_Rejected
        or else State.TLS_Active
        or else State.GSS_Active
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_GSSENC_Request (Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Awaiting_GSS;
      end if;
   end Begin_GSSENC_Request;

   procedure Begin_Direct_TLS
     (State  : in out Session_State;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Initial
        or else State.TLS_Active
        or else State.GSS_Active
      then
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      State.Phase := Phase_TLS_Handshake;
      Status      := Status_OK;
   end Begin_Direct_TLS;

   procedure On_SSL_Response
     (State    : in out Session_State;
      Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Awaiting_SSL then
         Accepted := False;
         Status   := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Decode_SSL_Response (Data, Accepted, Status);
      if not Is_OK (Status) then
         if Status.Error /= Need_More_Data then
            State.Phase := Phase_Failed;
         end if;
         return;
      end if;

      if Accepted then
         State.Phase := Phase_TLS_Handshake;
      else
         State.SSL_Rejected := True;
         State.Phase        := Phase_Initial;
      end if;
   end On_SSL_Response;

   procedure On_GSSENC_Response
     (State    : in out Session_State;
      Data     : Octet_Array;
      Accepted : out Boolean;
      Status   : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Awaiting_GSS then
         Accepted := False;
         Status   := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Decode_GSSENC_Response (Data, Accepted, Status);
      if not Is_OK (Status) then
         if Status.Error /= Need_More_Data then
            State.Phase := Phase_Failed;
         end if;
         return;
      end if;

      if Accepted then
         State.Phase := Phase_GSS_Handshake;
      else
         State.GSS_Rejected := True;
         State.Phase        := Phase_Initial;
      end if;
   end On_GSSENC_Response;

   procedure Complete_Transport_Handshake
     (State  : in out Session_State;
      Status : out Wire_Status)
   is
   begin
      if State.Phase = Phase_TLS_Handshake then
         State.TLS_Active := True;
         State.Phase      := Phase_Initial;
         Status           := Status_OK;
      elsif State.Phase = Phase_GSS_Handshake then
         State.GSS_Active := True;
         State.Phase      := Phase_Initial;
         Status           := Status_OK;
      else
         Status := Make_Error (Protocol_State_Violation);
      end if;
   end Complete_Transport_Handshake;

   procedure Send_Startup
     (State     : in out Session_State;
      Params    : Startup_Param_Array;
      Param_Buf : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status;
      Version   : Protocol_Version := Protocol_Version_3_2)
   is
   begin
      if State.Phase /= Phase_Initial then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Startup_Message
        (Version, Params, Param_Buf, Output, Last, Status);
      if Is_OK (Status) then
         State.Requested_Version     := Version;
         State.Negotiated_Version    := Version;
         State.Protocol_Downgraded   := False;
         State.Rejected_Option_Count := 0;
         State.Auth_State            := Auth_State_None;
         State.Phase                 := Phase_Authenticating;
      end if;
   end Send_Startup;

   procedure Send_Simple_Startup
     (State            : in out Session_State;
      User             : Octet_Array;
      Database         : Octet_Array;
      Application_Name : Octet_Array;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status;
      Version          : Protocol_Version := Protocol_Version_3_2)
   is
   begin
      if State.Phase /= Phase_Initial then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Simple_Startup
        (User, Database, Application_Name, Output, Last, Status, Version);
      if Is_OK (Status) then
         State.Requested_Version     := Version;
         State.Negotiated_Version    := Version;
         State.Protocol_Downgraded   := False;
         State.Rejected_Option_Count := 0;
         State.Auth_State            := Auth_State_None;
         State.Phase                 := Phase_Authenticating;
      end if;
   end Send_Simple_Startup;

   procedure Send_Cancel_Request
     (State  : Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if not State.Has_Backend_Key
        or else State.Phase in Phase_Initial | Phase_Awaiting_SSL
                             | Phase_Awaiting_GSS | Phase_TLS_Handshake
                             | Phase_GSS_Handshake | Phase_Terminated
                             | Phase_Failed
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Cancel_Request
        (State.Backend_Key, State.Negotiated_Version, Output, Last, Status);
   end Send_Cancel_Request;

   procedure Send_Password
     (State    : in out Session_State;
      Password : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Authenticating
        or else State.Auth_State not in
                  Auth_State_Need_Cleartext | Auth_State_Need_MD5
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Password_Message (Password, Output, Last, Status);
      if Is_OK (Status) then
         State.Auth_State := Auth_State_Expect_Ok_After_Final;
      end if;
   end Send_Password;

   procedure Send_SASL_Initial
     (State            : in out Session_State;
      Mechanism        : Octet_Array;
      Initial_Data     : Octet_Array;
      Has_Initial_Data : Boolean;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Authenticating
        or else State.Auth_State /= Auth_State_Need_SASL_Initial
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_SASL_Initial_Response
        (Mechanism, Initial_Data, Has_Initial_Data, Output, Last, Status);
      if Is_OK (Status) then
         State.Auth_State := Auth_State_Need_SASL_Continue;
      end if;
   end Send_SASL_Initial;

   procedure Send_SASL_Response
     (State  : Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Authenticating
        or else State.Auth_State /= Auth_State_Need_SASL_Continue
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_SASL_Response (Data, Output, Last, Status);
   end Send_SASL_Response;

   procedure Send_GSS_Response
     (State  : in out Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Authenticating
        or else State.Auth_State not in
                  Auth_State_Need_GSS_Initial | Auth_State_Need_GSS_Continue
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_GSS_Response (Data, Output, Last, Status);
      if Is_OK (Status) then
         State.Auth_State := Auth_State_Need_GSS_Continue;
      end if;
   end Send_GSS_Response;

   procedure Send_Simple_Query
     (State  : in out Session_State;
      SQL    : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Ready then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Query (SQL, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Simple_Query;
      end if;
   end Send_Simple_Query;

   procedure Send_Parse
     (State           : in out Session_State;
      Statement       : Octet_Array;
      Query           : Octet_Array;
      Param_Type_OIDs : OID_Array;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Parse (Statement, Query, Param_Type_OIDs, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Extended_Query;
      end if;
   end Send_Parse;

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
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Bind
        (Portal, Statement, Param_Formats, Param_Values, Param_Buf,
         Result_Formats, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Extended_Query;
      end if;
   end Send_Bind;

   procedure Send_Describe
     (State  : in out Session_State;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Describe (Target, Name, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Extended_Query;
      end if;
   end Send_Describe;

   procedure Send_Execute
     (State    : in out Session_State;
      Portal   : Octet_Array;
      Max_Rows : Row_Limit;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Execute (Portal, Max_Rows, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Extended_Query;
      end if;
   end Send_Execute;

   procedure Send_Close
     (State  : in out Session_State;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Close (Target, Name, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Extended_Query;
      end if;
   end Send_Close;

   procedure Send_Flush
     (State  : Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Ready | Phase_Extended_Query
                          | Phase_Copy_In | Phase_Copy_Both
      then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Flush (Output, Last, Status);
   end Send_Flush;

   procedure Send_Sync
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase in Phase_Ready | Phase_Extended_Query then
         if State.Pending_Syncs = Max_Pending_Syncs then
            Last   := 0;
            Status := Make_Error (Sync_Counter_Overflow);
            return;
         end if;

         Encode_Sync (Output, Last, Status);
         if Is_OK (Status) then
            State.Pending_Syncs := State.Pending_Syncs + 1;
            State.Phase         := Phase_Extended_Query;
         end if;
      elsif State.Phase in Phase_Copy_In | Phase_Copy_Both then
         Encode_Sync (Output, Last, Status);
      else
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
      end if;
   end Send_Sync;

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
   is
   begin
      if State.Phase /= Phase_Ready then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Function_Call
        (Function_OID, Arg_Formats, Arg_Values, Arg_Buf, Result_Format,
         Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Function_Call;
      end if;
   end Send_Function_Call;

   procedure Send_Copy_Data
     (State  : Session_State;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Copy_In | Phase_Copy_Both then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Copy_Data (Data, Output, Last, Status);
   end Send_Copy_Data;

   procedure Send_Copy_Done
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase not in Phase_Copy_In | Phase_Copy_Both then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Copy_Done (Output, Last, Status);
      if Is_OK (Status) then
         if State.Phase = Phase_Copy_Both then
            State.Phase := Phase_Copy_Out;
         else
            State.Phase := State.Pre_Copy_Phase;
         end if;
      end if;
   end Send_Copy_Done;

   procedure Send_Copy_Fail
     (State     : in out Session_State;
      Error_Msg : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
   is
   begin
      if State.Phase /= Phase_Copy_In then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Copy_Fail (Error_Msg, Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := State.Pre_Copy_Phase;
      end if;
   end Send_Copy_Fail;

   procedure Send_Terminate
     (State  : in out Session_State;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if State.Phase in Phase_Terminated | Phase_Failed then
         Last   := 0;
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      Encode_Terminate (Output, Last, Status);
      if Is_OK (Status) then
         State.Phase := Phase_Terminated;
      end if;
   end Send_Terminate;

   procedure On_Backend_Message
     (State   : in out Session_State;
      Kind    : Backend_Message_Kind;
      Payload : Octet_Array;
      Status  : out Wire_Status)
   is
   begin
      if State.Phase in Phase_Initial | Phase_Awaiting_SSL
                      | Phase_Awaiting_GSS | Phase_TLS_Handshake
                      | Phase_GSS_Handshake | Phase_Cancel_Sent
                      | Phase_Terminated | Phase_Failed
      then
         Status := Make_Error (Protocol_State_Violation);
         return;
      end if;

      case Kind is
         when Msg_Unknown =>
            Status := Make_Error (Invalid_Tag);

         when Msg_Authentication =>
            if State.Phase /= Phase_Authenticating then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            Handle_Authentication (State, Payload, Status);

         when Msg_Negotiate_Protocol_Version =>
            if State.Phase not in
                 Phase_Authenticating | Phase_Backend_Starting
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            Handle_Negotiate_Version (State, Payload, Status);

         when Msg_Backend_Key_Data =>
            if State.Phase /= Phase_Backend_Starting then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Key : Cancel_Key;
            begin
               Decode_Backend_Key_Data
                 (Payload, State.Negotiated_Version, Key, Status);
               if Is_OK (Status) then
                  State.Has_Backend_Key := True;
                  State.Backend_Key     := Key;
               end if;
            end;

         when Msg_Parameter_Status =>
            if State.Phase = Phase_Authenticating then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Parameter_Status_Info;
            begin
               Decode_Parameter_Status (Payload, Info, Status);
               if Is_OK (Status) then
                  Apply_Parameter_Status (State.Params, Payload, Info);
               end if;
            end;

         when Msg_Notice_Response =>
            declare
               Fields : Error_Notice_Fields;
            begin
               Decode_Error_Or_Notice (Payload, Fields, Status);
               if Is_OK (Status) and then Fields.Field_Count > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Notification_Response =>
            if not Is_Post_Auth_Phase (State.Phase) then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Notification_Info;
            begin
               Decode_Notification_Response (Payload, Info, Status);
               if Is_OK (Status) and then Info.Channel.Length > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Error_Response =>
            declare
               Fields : Error_Notice_Fields;
            begin
               Decode_Error_Or_Notice (Payload, Fields, Status);
               if not Is_OK (Status) then
                  return;
               end if;
               if Fields.Field_Count > 0 then
                  Status := Status_OK;
               end if;
               if State.Phase in
                    Phase_Authenticating | Phase_Backend_Starting
               then
                  State.Phase := Phase_Failed;
               elsif State.Phase in
                       Phase_Copy_In | Phase_Copy_Out | Phase_Copy_Both
               then
                  State.Phase := State.Pre_Copy_Phase;
               end if;
            end;

         when Msg_Ready_For_Query =>
            declare
               Tx : Transaction_Status;
            begin
               Decode_Ready_For_Query (Payload, Tx, Status);
               if not Is_OK (Status) then
                  return;
               end if;

               if State.Phase in
                    Phase_Backend_Starting | Phase_Simple_Query
                    | Phase_Function_Call
               then
                  State.Tx_Status := Tx;
                  State.Phase     := Phase_Ready;
               elsif State.Phase = Phase_Extended_Query then
                  if State.Pending_Syncs = 0 then
                     Status := Make_Error (Protocol_State_Violation);
                     return;
                  end if;
                  State.Tx_Status     := Tx;
                  State.Pending_Syncs := State.Pending_Syncs - 1;
                  if State.Pending_Syncs = 0 then
                     State.Phase := Phase_Ready;
                  end if;
               else
                  Status := Make_Error (Protocol_State_Violation);
               end if;
            end;

         when Msg_Row_Description =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Row_Description_Info;
            begin
               Decode_Row_Description (Payload, Info, Status);
               if Is_OK (Status) and then Info.Column_Count > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Data_Row =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Data_Row_Info;
            begin
               Decode_Data_Row (Payload, Info, Status);
               if Is_OK (Status) and then Info.Column_Count > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Command_Complete =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Command_Tag_Info;
            begin
               Decode_Command_Complete (Payload, Info, Status);
               if Is_OK (Status) and then Info.Raw_Tag.Length > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Empty_Query_Response =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            Decode_Empty_Frame (Payload, Status);

         when Msg_Parse_Complete | Msg_Bind_Complete | Msg_Close_Complete
            | Msg_No_Data | Msg_Portal_Suspended =>
            if State.Phase /= Phase_Extended_Query then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            Decode_Empty_Frame (Payload, Status);

         when Msg_Parameter_Description =>
            if State.Phase /= Phase_Extended_Query then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Parameter_Description_Info;
            begin
               Decode_Parameter_Description (Payload, Info, Status);
               if Is_OK (Status) and then Info.Param_Count > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Function_Call_Response =>
            if State.Phase /= Phase_Function_Call then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Val : Nullable_Span;
            begin
               Decode_Function_Call_Response (Payload, Val, Status);
               if Is_OK (Status) and then not Val.Is_Null then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Copy_In_Response =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Copy_Response_Info;
            begin
               Decode_Copy_Response (Payload, Info, Status);
               if Is_OK (Status) then
                  State.Pre_Copy_Phase    := State.Phase;
                  State.Copy_Format       := Info.Overall_Format;
                  State.Copy_Column_Count := Info.Column_Count;
                  State.Phase             := Phase_Copy_In;
               end if;
            end;

         when Msg_Copy_Out_Response =>
            if State.Phase not in
                 Phase_Simple_Query | Phase_Extended_Query
            then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Copy_Response_Info;
            begin
               Decode_Copy_Response (Payload, Info, Status);
               if Is_OK (Status) then
                  State.Pre_Copy_Phase    := State.Phase;
                  State.Copy_Format       := Info.Overall_Format;
                  State.Copy_Column_Count := Info.Column_Count;
                  State.Phase             := Phase_Copy_Out;
               end if;
            end;

         when Msg_Copy_Both_Response =>
            if State.Phase /= Phase_Simple_Query then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Info : Copy_Response_Info;
            begin
               Decode_Copy_Response (Payload, Info, Status);
               if Is_OK (Status) then
                  State.Pre_Copy_Phase    := State.Phase;
                  State.Copy_Format       := Info.Overall_Format;
                  State.Copy_Column_Count := Info.Column_Count;
                  State.Phase             := Phase_Copy_Both;
               end if;
            end;

         when Msg_Copy_Data =>
            if State.Phase not in Phase_Copy_Out | Phase_Copy_Both then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            declare
               Data_S : Byte_Span;
            begin
               Decode_Copy_Data (Payload, Data_S, Status);
               if Is_OK (Status) and then Data_S.Length > 0 then
                  Status := Status_OK;
               end if;
            end;

         when Msg_Copy_Done =>
            if State.Phase not in Phase_Copy_Out | Phase_Copy_Both then
               Status := Make_Error (Protocol_State_Violation);
               return;
            end if;
            Decode_Empty_Frame (Payload, Status);
            if Is_OK (Status) then
               if State.Phase = Phase_Copy_Both then
                  State.Phase := Phase_Copy_In;
               else
                  State.Phase := State.Pre_Copy_Phase;
               end if;
            end if;
      end case;
   end On_Backend_Message;

end PG_Wire.Session;
