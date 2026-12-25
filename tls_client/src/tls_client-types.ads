--  Core types, status codes, session states, and input validators for the
--  isolated client-only TLS wrapper.

with Interfaces;

package TLS_Client.Types
  with Pure, SPARK_Mode => On
is
   subtype Octet is Interfaces.Unsigned_8;
   type Octet_Array is array (Positive range <>) of Octet;

   subtype Socket_FD is Integer range -1 .. Integer'Last;
   Invalid_FD : constant Socket_FD := -1;
   subtype Valid_Socket_FD is Socket_FD range 0 .. Socket_FD'Last;

   Max_Server_Name_Length : constant := 253;
   Max_CA_Path_Length     : constant := 1_024;

   type Status_Code is
     (Status_OK,
      Status_Want_Read,
      Status_Want_Write,
      Status_EOF,
      Status_Invalid,
      Status_Init_Error,
      Status_Config_Error,
      Status_IO_Error,
      Status_Alert_Error,
      Status_Protocol_Error,
      Status_Internal_Error);

   type Session_State is
     (State_Closed,
      State_Handshaking,
      State_Established,
      State_Failed);

   type ALPN_Preference is
     (ALPN_None,
      ALPN_HTTP1_1,
      ALPN_H2_Or_HTTP1_1,
      ALPN_H2);

   type Negotiated_ALPN is
     (Negotiated_None,
      Negotiated_HTTP1_1,
      Negotiated_H2,
      Negotiated_Other);

   function Is_Retryable (S : Status_Code) return Boolean is
     (S in Status_Want_Read | Status_Want_Write);

   function Is_Error (S : Status_Code) return Boolean is
     (S in Status_Invalid .. Status_Internal_Error);

   function Is_Valid_Server_Name (Name : String) return Boolean
     with Post =>
       (if Is_Valid_Server_Name'Result then
          Name'Length in 1 .. Max_Server_Name_Length
          and then (for all I in Name'Range =>
                      Name (I) > ' ' and then Name (I) < ASCII.DEL));

   function Is_Valid_CA_Path (Path : String) return Boolean
     with Post =>
       (if Is_Valid_CA_Path'Result then
          Path'Length <= Max_CA_Path_Length
          and then (for all I in Path'Range =>
                      Path (I) >= ' ' and then Path (I) < ASCII.DEL));

end TLS_Client.Types;
