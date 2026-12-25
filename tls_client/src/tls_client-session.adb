--  SPARK-verified implementation of TLS_Client.Session.

package body TLS_Client.Session
  with SPARK_Mode => On
is

   procedure Init_Session (S : out Client_Session) is
   begin
      S := (Cur_State => State_Closed,
            Conn      => TLS_Client.Shim.Null_Conn);
   end Init_Session;

   procedure Init_Runtime (Status : out Status_Code) is
   begin
      TLS_Client.Shim.Init (Status);
   end Init_Runtime;

   procedure Open
     (S           : in out Client_Session;
      FD          : Valid_Socket_FD;
      Server_Name : String;
      CA_File     : String := "";
      Status      : out Status_Code;
      ALPN        : ALPN_Preference := ALPN_None)
   is
   begin
      TLS_Client.Shim.Client_Open
        (FD          => FD,
         Server_Name => Server_Name,
         CA_File     => CA_File,
         Conn        => S.Conn,
         Status      => Status,
         ALPN        => ALPN);

      if Status = Status_OK then
         S.Cur_State := State_Handshaking;
      else
         S.Cur_State := State_Closed;
      end if;
   end Open;

   procedure Handshake
     (S      : in out Client_Session;
      Status : out Status_Code)
   is
   begin
      TLS_Client.Shim.Handshake (S.Conn, Status);

      if Status = Status_OK then
         S.Cur_State := State_Established;
      elsif Is_Retryable (Status) then
         S.Cur_State := State_Handshaking;
      else
         S.Cur_State := State_Failed;
      end if;
   end Handshake;

   procedure Get_Negotiated_ALPN
     (S      : Client_Session;
      Proto  : out Negotiated_ALPN;
      Status : out Status_Code)
   is
   begin
      TLS_Client.Shim.Get_ALPN (S.Conn, Proto, Status);
   end Get_Negotiated_ALPN;

   procedure Read
     (S          : in out Client_Session;
      Buffer     : out Octet_Array;
      Bytes_Read : out Natural;
      Status     : out Status_Code)
   is
   begin
      TLS_Client.Shim.Read (S.Conn, Buffer, Bytes_Read, Status);

      if Status = Status_OK or else Is_Retryable (Status)
        or else Status = Status_EOF
      then
         S.Cur_State := State_Established;
      else
         S.Cur_State := State_Failed;
      end if;
   end Read;

   procedure Write
     (S             : in out Client_Session;
      Data          : Octet_Array;
      Bytes_Written : out Natural;
      Status        : out Status_Code)
   is
   begin
      TLS_Client.Shim.Write (S.Conn, Data, Bytes_Written, Status);

      if Status = Status_OK or else Is_Retryable (Status) then
         S.Cur_State := State_Established;
      else
         S.Cur_State := State_Failed;
      end if;
   end Write;

   procedure Close
     (S      : in out Client_Session;
      Status : out Status_Code)
   is
   begin
      TLS_Client.Shim.Close (S.Conn, Status);
      S.Cur_State := State_Closed;
   end Close;

end TLS_Client.Session;
