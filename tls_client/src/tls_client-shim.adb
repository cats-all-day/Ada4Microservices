--  C-binding implementation for TLS_Client.Shim (SPARK_Mode => Off).

with Interfaces.C;
with Interfaces.C.Strings;

package body TLS_Client.Shim
  with SPARK_Mode => Off
is
   use type Interfaces.C.int;
   use type Interfaces.C.size_t;
   use type System.Address;

   function C_Init return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_init";

   function C_Client_Open_ALPN
     (FD          : Interfaces.C.int;
      Server_Name : Interfaces.C.Strings.chars_ptr;
      CA_File     : Interfaces.C.Strings.chars_ptr;
      ALPN_Mode   : Interfaces.C.int;
      Out_Conn    : access System.Address) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_client_open_alpn";

   function C_Get_ALPN
     (Conn     : System.Address;
      Out_ALPN : access Interfaces.C.int) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_get_alpn";

   function C_Handshake
     (Conn : System.Address) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_handshake";

   function C_Read
     (Conn     : System.Address;
      Buf      : System.Address;
      Buf_Len  : Interfaces.C.size_t;
      Out_Read : access Interfaces.C.size_t) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_read";

   function C_Write
     (Conn        : System.Address;
      Buf         : System.Address;
      Buf_Len     : Interfaces.C.size_t;
      Out_Written : access Interfaces.C.size_t) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_write";

   function C_Close
     (Conn : System.Address) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "ada4m_tls_close";

   function Map_Status (Code : Interfaces.C.int) return Status_Code;

   function Map_Status (Code : Interfaces.C.int) return Status_Code is
   begin
      case Code is
         when 0      => return Status_OK;
         when 1      => return Status_Want_Read;
         when 2      => return Status_Want_Write;
         when 3      => return Status_EOF;
         when -1     => return Status_Invalid;
         when -2     => return Status_Init_Error;
         when -3     => return Status_Config_Error;
         when -4     => return Status_IO_Error;
         when -5     => return Status_Alert_Error;
         when -6     => return Status_Protocol_Error;
         when others => return Status_Internal_Error;
      end case;
   end Map_Status;

   function Map_ALPN_Mode (M : ALPN_Preference) return Interfaces.C.int;
   function Map_Negotiated_ALPN
     (Code : Interfaces.C.int) return Negotiated_ALPN;

   function Map_ALPN_Mode (M : ALPN_Preference) return Interfaces.C.int is
   begin
      case M is
         when ALPN_None         => return 0;
         when ALPN_HTTP1_1      => return 1;
         when ALPN_H2_Or_HTTP1_1 => return 2;
         when ALPN_H2           => return 3;
      end case;
   end Map_ALPN_Mode;

   function Map_Negotiated_ALPN
     (Code : Interfaces.C.int) return Negotiated_ALPN is
   begin
      case Code is
         when 0      => return Negotiated_None;
         when 1      => return Negotiated_HTTP1_1;
         when 2      => return Negotiated_H2;
         when others => return Negotiated_Other;
      end case;
   end Map_Negotiated_ALPN;

   procedure Init (Status : out Status_Code) is
   begin
      Status := Map_Status (C_Init);
   end Init;

   procedure Client_Open
     (FD          : Valid_Socket_FD;
      Server_Name : String;
      CA_File     : String;
      Conn        : out Raw_Conn;
      Status      : out Status_Code;
      ALPN        : ALPN_Preference := ALPN_None)
   is
      C_Name  : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Server_Name);
      C_CA    : Interfaces.C.Strings.chars_ptr :=
        (if CA_File'Length > 0 then
           Interfaces.C.Strings.New_String (CA_File)
         else
           Interfaces.C.Strings.Null_Ptr);
      Out_Ptr : aliased System.Address := System.Null_Address;
      RC      : Interfaces.C.int;
   begin
      Conn := (Ptr => System.Null_Address);

      RC := C_Client_Open_ALPN
        (FD          => Interfaces.C.int (FD),
         Server_Name => C_Name,
         CA_File     => C_CA,
         ALPN_Mode   => Map_ALPN_Mode (ALPN),
         Out_Conn    => Out_Ptr'Access);

      Interfaces.C.Strings.Free (C_Name);
      if CA_File'Length > 0 then
         Interfaces.C.Strings.Free (C_CA);
      end if;

      Status := Map_Status (RC);
      if Status = Status_OK and then Out_Ptr /= System.Null_Address then
         Conn := (Ptr => Out_Ptr);
      else
         if Out_Ptr /= System.Null_Address then
            declare
               Dummy : constant Interfaces.C.int := C_Close (Out_Ptr);
               pragma Unreferenced (Dummy);
            begin
               null;
            end;
         end if;
         Conn := (Ptr => System.Null_Address);
         if Status = Status_OK then
            Status := Status_Internal_Error;
         end if;
      end if;
   end Client_Open;

   procedure Handshake
     (Conn   : in out Raw_Conn;
      Status : out Status_Code)
   is
   begin
      Status := Map_Status (C_Handshake (Conn.Ptr));
   end Handshake;

   procedure Get_ALPN
     (Conn   : Raw_Conn;
      Proto  : out Negotiated_ALPN;
      Status : out Status_Code)
   is
      Raw_ALPN : aliased Interfaces.C.int := 0;
      RC       : Interfaces.C.int;
   begin
      Proto := Negotiated_None;
      RC := C_Get_ALPN (Conn.Ptr, Raw_ALPN'Access);
      Status := Map_Status (RC);
      if Status = Status_OK then
         Proto := Map_Negotiated_ALPN (Raw_ALPN);
      end if;
   end Get_ALPN;

   procedure Read
     (Conn       : in out Raw_Conn;
      Buffer     : out Octet_Array;
      Bytes_Read : out Natural;
      Status     : out Status_Code)
   is
      N_Read : aliased Interfaces.C.size_t := 0;
      RC     : Interfaces.C.int;
   begin
      Buffer := [others => 0];
      Bytes_Read := 0;

      RC := C_Read
        (Conn     => Conn.Ptr,
         Buf      => Buffer (Buffer'First)'Address,
         Buf_Len  => Interfaces.C.size_t (Buffer'Length),
         Out_Read => N_Read'Access);

      Status := Map_Status (RC);
      if Status = Status_OK then
         if N_Read = 0 or else N_Read > Interfaces.C.size_t (Buffer'Length)
         then
            Bytes_Read := 0;
            Status := Status_Internal_Error;
         else
            Bytes_Read := Natural (N_Read);
         end if;
      else
         Bytes_Read := 0;
      end if;
   end Read;

   procedure Write
     (Conn          : in out Raw_Conn;
      Data          : Octet_Array;
      Bytes_Written : out Natural;
      Status        : out Status_Code)
   is
      N_Written : aliased Interfaces.C.size_t := 0;
      RC        : Interfaces.C.int;
   begin
      Bytes_Written := 0;

      RC := C_Write
        (Conn        => Conn.Ptr,
         Buf         => Data (Data'First)'Address,
         Buf_Len     => Interfaces.C.size_t (Data'Length),
         Out_Written => N_Written'Access);

      Status := Map_Status (RC);
      if Status = Status_OK then
         if N_Written = 0
           or else N_Written > Interfaces.C.size_t (Data'Length)
         then
            Bytes_Written := 0;
            Status := Status_Internal_Error;
         else
            Bytes_Written := Natural (N_Written);
         end if;
      else
         Bytes_Written := 0;
      end if;
   end Write;

   procedure Close
     (Conn   : in out Raw_Conn;
      Status : out Status_Code)
   is
      RC : Interfaces.C.int;
   begin
      if Conn.Ptr = System.Null_Address then
         Status := Status_OK;
         return;
      end if;

      RC := C_Close (Conn.Ptr);
      Conn.Ptr := System.Null_Address;
      Status := Map_Status (RC);
   end Close;

end TLS_Client.Shim;
