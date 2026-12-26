--  Thin Ada/SPARK boundary wrapping the flat client-only C shim
--  (ada4m_tls.h / ada4m_tls.c).
--
--  The visible specification is SPARK_Mode => On so SPARK callers can prove
--  handle-lifecycle and buffer-bounds invariants; the private representation
--  and body are SPARK_Mode => Off to bind directly to the C ABI.

with System;
with TLS_Client.Types; use TLS_Client.Types;

package TLS_Client.Shim
  with SPARK_Mode => On,
       Abstract_State =>
         (TLS_Runtime with
            External => (Async_Readers,
                         Async_Writers,
                         Effective_Reads,
                         Effective_Writes)),
       Initializes => TLS_Runtime
is
   type Raw_Conn is private;

   function Null_Conn return Raw_Conn
     with Global => null,
          Post   => not Is_Open (Null_Conn'Result);

   function Is_Open (Conn : Raw_Conn) return Boolean
     with Global => null;

   procedure Init (Status : out Status_Code)
     with Global => (In_Out => TLS_Runtime),
          Always_Terminates;

   procedure Client_Open
     (FD          : Valid_Socket_FD;
      Server_Name : String;
      CA_File     : String;
      Conn        : out Raw_Conn;
      Status      : out Status_Code;
      ALPN        : ALPN_Preference := ALPN_None)
     with Global => (In_Out => TLS_Runtime),
          Pre    => Is_Valid_Server_Name (Server_Name)
                    and then Is_Valid_CA_Path (CA_File),
          Post   => (if Status = Status_OK then Is_Open (Conn)
                     else not Is_Open (Conn)),
          Always_Terminates;

   procedure Handshake
     (Conn   : in out Raw_Conn;
      Status : out Status_Code)
     with Global => (In_Out => TLS_Runtime),
          Pre    => Is_Open (Conn),
          Post   => Is_Open (Conn),
          Always_Terminates;

   procedure Get_ALPN
     (Conn   : Raw_Conn;
      Proto  : out Negotiated_ALPN;
      Status : out Status_Code)
     with Global => (Input => TLS_Runtime),
          Pre    => Is_Open (Conn),
          Always_Terminates;

   procedure Read
     (Conn       : in out Raw_Conn;
      Buffer     : out Octet_Array;
      Bytes_Read : out Natural;
      Status     : out Status_Code)
     with Global => (In_Out => TLS_Runtime),
          Pre    => Is_Open (Conn) and then Buffer'Length > 0,
          Post   => Is_Open (Conn)
                    and then Bytes_Read <= Buffer'Length
                    and then (if Status = Status_OK then
                                Bytes_Read in 1 .. Buffer'Length
                              else
                                Bytes_Read = 0),
          Always_Terminates;

   procedure Write
     (Conn          : in out Raw_Conn;
      Data          : Octet_Array;
      Bytes_Written : out Natural;
      Status        : out Status_Code)
     with Global => (In_Out => TLS_Runtime),
          Pre    => Is_Open (Conn) and then Data'Length > 0,
          Post   => Is_Open (Conn)
                    and then Bytes_Written <= Data'Length
                    and then (if Status = Status_OK then
                                Bytes_Written in 1 .. Data'Length
                              else
                                Bytes_Written = 0),
          Always_Terminates;

   procedure Close
     (Conn   : in out Raw_Conn;
      Status : out Status_Code)
     with Global => (In_Out => TLS_Runtime),
          Post   => not Is_Open (Conn),
          Always_Terminates;

private
   pragma SPARK_Mode (Off);

   type Raw_Conn is record
      Ptr : System.Address := System.Null_Address;
   end record;

   function Null_Conn return Raw_Conn is
     ((Ptr => System.Null_Address));

   function Is_Open (Conn : Raw_Conn) return Boolean is
     (System."/=" (Conn.Ptr, System.Null_Address));

end TLS_Client.Shim;
