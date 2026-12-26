--  SPARK-verified client-only TLS session state machine wrapping
--  TLS_Client.Shim.
--
--  Enforces handle-leak freedom (State = State_Closed <=> not Is_Open),
--  strict handshake-before-I/O ordering, buffer bounds, and validated
--  SNI/CA inputs.

with TLS_Client.Types; use TLS_Client.Types;
with TLS_Client.Shim;

package TLS_Client.Session
  with SPARK_Mode => On
is
   type Client_Session is private;

   function State (S : Client_Session) return Session_State
     with Global => null;

   function Valid_Session (S : Client_Session) return Boolean
     with Global => null;

   procedure Init_Session (S : out Client_Session)
     with Global => null,
          Post   => Valid_Session (S) and then State (S) = State_Closed;

   procedure Init_Runtime (Status : out Status_Code)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Always_Terminates;

   procedure Open
     (S           : in out Client_Session;
      FD          : Valid_Socket_FD;
      Server_Name : String;
      CA_File     : String := "";
      Status      : out Status_Code;
      ALPN        : ALPN_Preference := ALPN_None)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S)
                    and then State (S) = State_Closed
                    and then Is_Valid_Server_Name (Server_Name)
                    and then Is_Valid_CA_Path (CA_File),
          Post   => Valid_Session (S)
                    and then (if Status = Status_OK then
                                State (S) = State_Handshaking
                              else
                                State (S) = State_Closed),
          Always_Terminates;

   procedure Handshake
     (S      : in out Client_Session;
      Status : out Status_Code)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S)
                    and then State (S) = State_Handshaking,
          Post   => Valid_Session (S)
                    and then (if Status = Status_OK then
                                State (S) = State_Established
                              elsif Is_Retryable (Status) then
                                State (S) = State_Handshaking
                              else
                                State (S) = State_Failed),
          Always_Terminates;

   procedure Get_Negotiated_ALPN
     (S      : Client_Session;
      Proto  : out Negotiated_ALPN;
      Status : out Status_Code)
     with Global => (Input => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S)
                    and then State (S) = State_Established,
          Always_Terminates;

   procedure Read
     (S          : in out Client_Session;
      Buffer     : out Octet_Array;
      Bytes_Read : out Natural;
      Status     : out Status_Code)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S)
                    and then State (S) = State_Established
                    and then Buffer'Length > 0,
          Post   => Valid_Session (S)
                    and then Bytes_Read <= Buffer'Length
                    and then (if Status = Status_OK then
                                Bytes_Read in 1 .. Buffer'Length
                                and then State (S) = State_Established
                              elsif Is_Retryable (Status)
                                or else Status = Status_EOF
                              then
                                Bytes_Read = 0
                                and then State (S) = State_Established
                              else
                                Bytes_Read = 0
                                and then State (S) = State_Failed),
          Always_Terminates;

   procedure Write
     (S             : in out Client_Session;
      Data          : Octet_Array;
      Bytes_Written : out Natural;
      Status        : out Status_Code)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S)
                    and then State (S) = State_Established
                    and then Data'Length > 0,
          Post   => Valid_Session (S)
                    and then Bytes_Written <= Data'Length
                    and then (if Status = Status_OK then
                                Bytes_Written in 1 .. Data'Length
                                and then State (S) = State_Established
                              elsif Is_Retryable (Status) then
                                Bytes_Written = 0
                                and then State (S) = State_Established
                              else
                                Bytes_Written = 0
                                and then State (S) = State_Failed),
          Always_Terminates;

   procedure Close
     (S      : in out Client_Session;
      Status : out Status_Code)
     with Global => (In_Out => TLS_Client.Shim.TLS_Runtime),
          Pre    => Valid_Session (S),
          Post   => Valid_Session (S) and then State (S) = State_Closed,
          Always_Terminates;

private
   type Client_Session is record
      Cur_State : Session_State            := State_Closed;
      Conn      : TLS_Client.Shim.Raw_Conn := TLS_Client.Shim.Null_Conn;
   end record;

   function State (S : Client_Session) return Session_State is
     (S.Cur_State);

   function Valid_Session (S : Client_Session) return Boolean is
     ((S.Cur_State = State_Closed) = (not TLS_Client.Shim.Is_Open (S.Conn)));

end TLS_Client.Session;
