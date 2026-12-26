--  Unit and runtime smoke tests for the isolated tls_client crate.

with Ada.Command_Line;
with Ada.Text_IO;
with Interfaces.C;
with Interfaces.C.Strings;
with System;
with TLS_Client.Types;   use TLS_Client.Types;
with TLS_Client.Session; use TLS_Client.Session;

procedure Test_TLS_Client is
   use type Interfaces.C.int;
   use type Interfaces.C.long;
   use type Interfaces.C.size_t;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Name : String);
   function Run_Shell (Cmd : String) return Interfaces.C.int;
   procedure Run_Shell_Ignore (Cmd : String);
   function Host_To_Net_16
     (V : Interfaces.C.unsigned_short) return Interfaces.C.unsigned_short;
   function IPv4_Loopback return Interfaces.C.unsigned;
   procedure Test_Types_And_Validators;
   procedure Test_Runtime_And_Session_Errors;
   procedure Test_Loopback_TLS_Handshake;

   procedure Check (Condition : Boolean; Name : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL: " & Name);
         Failures := Failures + 1;
      else
         Ada.Text_IO.Put_Line ("PASS: " & Name);
      end if;
   end Check;

   --  Minimal POSIX socket/process helpers for local smoke tests.
   AF_UNIX     : constant Interfaces.C.int := 1;
   AF_INET     : constant Interfaces.C.int := 2;
   SOCK_STREAM : constant Interfaces.C.int := 1;

   type Int_Pair is array (0 .. 1) of Interfaces.C.int
     with Convention => C;

   type Sockaddr_In is record
      Sin_Family : Interfaces.C.unsigned_short := 0;
      Sin_Port   : Interfaces.C.unsigned_short := 0;
      Sin_Addr   : Interfaces.C.unsigned       := 0;
      Sin_Zero   : Interfaces.C.char_array (0 .. 7) :=
        [others => Interfaces.C.nul];
   end record
     with Convention => C;

   function C_Socketpair
     (Domain   : Interfaces.C.int;
      Socktype : Interfaces.C.int;
      Protocol : Interfaces.C.int;
      SV       : access Int_Pair) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "socketpair";

   function C_Socket
     (Domain   : Interfaces.C.int;
      Socktype : Interfaces.C.int;
      Protocol : Interfaces.C.int) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "socket";

   function C_Connect
     (FD      : Interfaces.C.int;
      Addr    : System.Address;
      Addrlen : Interfaces.C.unsigned) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "connect";

   function C_Write_FD
     (FD  : Interfaces.C.int;
      Buf : System.Address;
      Len : Interfaces.C.size_t) return Interfaces.C.long
     with Import => True, Convention => C, External_Name => "write";

   function C_Close_FD (FD : Interfaces.C.int) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "close";

   function C_System
     (Cmd : Interfaces.C.Strings.chars_ptr) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "system";

   function Run_Shell (Cmd : String) return Interfaces.C.int is
      C_Cmd : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Cmd);
      RC    : Interfaces.C.int;
   begin
      RC := C_System (C_Cmd);
      Interfaces.C.Strings.Free (C_Cmd);
      return RC;
   end Run_Shell;

   procedure Run_Shell_Ignore (Cmd : String) is
      Dummy : constant Interfaces.C.int := Run_Shell (Cmd);
      pragma Unreferenced (Dummy);
   begin
      null;
   end Run_Shell_Ignore;

   function Host_To_Net_16
     (V : Interfaces.C.unsigned_short) return Interfaces.C.unsigned_short
   is
      use type Interfaces.C.unsigned_short;
      Hi : constant Interfaces.C.unsigned_short := V / 256;
      Lo : constant Interfaces.C.unsigned_short := V mod 256;
   begin
      return Lo * 256 + Hi;
   end Host_To_Net_16;

   function IPv4_Loopback return Interfaces.C.unsigned is
   begin
      --  127.0.0.1 in network byte order (big-endian) on little-endian x86_64
      --  is 0x0100007F.
      return 16#0100_007F#;
   end IPv4_Loopback;

   procedure Test_Types_And_Validators is
      Long_Host : constant String (1 .. Max_Server_Name_Length + 1) :=
        [others => 'a'];
      Long_Path : constant String (1 .. Max_CA_Path_Length + 1) :=
        [others => 'a'];
   begin
      Check (Is_Valid_Server_Name ("localhost"),
             "valid server name localhost");
      Check (Is_Valid_Server_Name ("api.example.com"),
             "valid server name fqdn");
      Check (not Is_Valid_Server_Name (""), "reject empty server name");
      Check (not Is_Valid_Server_Name ("bad host"), "reject space in host");
      Check (not Is_Valid_Server_Name ("bad" & ASCII.NUL & "host"),
             "reject NUL in host");
      Check (not Is_Valid_Server_Name (Long_Host), "reject overlong host");

      Check (Is_Valid_CA_Path (""), "allow empty CA path (system trust)");
      Check (Is_Valid_CA_Path ("/etc/ssl/certs/ca-certificates.crt"),
             "valid CA path");
      Check (not Is_Valid_CA_Path ("bad" & ASCII.NUL & "path"),
             "reject NUL in CA path");
      Check (not Is_Valid_CA_Path (Long_Path), "reject overlong CA path");

      Check (Is_Retryable (Status_Want_Read), "want_read retryable");
      Check (Is_Retryable (Status_Want_Write), "want_write retryable");
      Check (not Is_Retryable (Status_OK), "ok not retryable");
      Check (Is_Error (Status_Protocol_Error), "protocol error is error");
      Check (not Is_Error (Status_EOF), "eof not error");
   end Test_Types_And_Validators;

   procedure Test_Runtime_And_Session_Errors is
      S      : Client_Session;
      Status : Status_Code;
      SV     : aliased Int_Pair := [-1, -1];
      RC     : Interfaces.C.int;
      Junk   : constant Octet_Array (1 .. 8) :=
        [16#16#, 16#03#, 16#01#, 16#00#, 16#03#, 16#FF#, 16#FF#, 16#FF#];
      Wrote  : Interfaces.C.long;
   begin
      Init_Runtime (Status);
      Check (Status = Status_OK, "first Init_Runtime succeeds");

      Init_Runtime (Status);
      Check (Status = Status_OK, "second Init_Runtime is idempotent");

      Init_Session (S);
      Check (Valid_Session (S) and then State (S) = State_Closed,
             "Init_Session starts closed and valid");

      Close (S, Status);
      Check (Status = Status_OK and then State (S) = State_Closed,
             "Close on closed session is idempotent");

      --  Open with a missing CA file should fail cleanly without leaking.
      RC := C_Socketpair (AF_UNIX, SOCK_STREAM, 0, SV'Access);
      Check (RC = 0, "socketpair created for bad CA test");
      if RC = 0 then
         Open (S, Valid_Socket_FD (SV (0)), "localhost",
               "/nonexistent/ada4m_missing_ca.pem", Status);
         Check (Status = Status_Config_Error
                  and then State (S) = State_Closed
                  and then Valid_Session (S),
                "Open with missing CA returns Config_Error and stays closed");
         RC := C_Close_FD (SV (0));
         RC := C_Close_FD (SV (1));
      end if;

      --  Handshake against a peer that immediately closes should fail cleanly.
      RC := C_Socketpair (AF_UNIX, SOCK_STREAM, 0, SV'Access);
      Check (RC = 0, "socketpair created for EOF handshake test");
      if RC = 0 then
         Open (S, Valid_Socket_FD (SV (0)), "localhost", "", Status);
         Check (Status = Status_OK and then State (S) = State_Handshaking,
                "Open on valid socket transitions to State_Handshaking");
         RC := C_Close_FD (SV (1));
         Handshake (S, Status);
         Check (Status /= Status_OK and then State (S) = State_Failed,
                "Handshake on closed peer transitions to State_Failed");
         Close (S, Status);
         Check (Status = Status_OK and then State (S) = State_Closed,
                "Close after failed handshake returns to State_Closed");
         RC := C_Close_FD (SV (0));
      end if;

      --  Handshake against non-TLS garbage bytes should fail promptly.
      RC := C_Socketpair (AF_UNIX, SOCK_STREAM, 0, SV'Access);
      Check (RC = 0, "socketpair created for garbage handshake test");
      if RC = 0 then
         Wrote := C_Write_FD (SV (1), Junk (Junk'First)'Address, Junk'Length);
         Check (Wrote = Junk'Length, "wrote garbage bytes to peer");
         RC := C_Close_FD (SV (1));
         Open (S, Valid_Socket_FD (SV (0)), "localhost", "", Status);
         Check (Status = Status_OK, "Open for garbage handshake test");
         Handshake (S, Status);
         Check (Status /= Status_OK and then State (S) = State_Failed,
                "Handshake on garbage bytes fails promptly");
         Close (S, Status);
         Check (Status = Status_OK and then State (S) = State_Closed,
                "Close after garbage handshake succeeds");
         RC := C_Close_FD (SV (0));
      end if;
   end Test_Runtime_And_Session_Errors;

   procedure Test_Loopback_TLS_Handshake is
      Has_OpenSSL : constant Interfaces.C.int :=
        Run_Shell ("command -v openssl >/dev/null 2>&1");
      Cert_Path   : constant String := "/tmp/ada4m_tls_test_cert.pem";
      Key_Path    : constant String := "/tmp/ada4m_tls_test_key.pem";
      PID_Path    : constant String := "/tmp/ada4m_tls_test_srv.pid";
      Port        : constant Interfaces.C.unsigned_short := 18_443;
      RC          : Interfaces.C.int;
      FD          : Interfaces.C.int := -1;
      Addr        : Sockaddr_In;
      Addr_Len    : constant Interfaces.C.unsigned :=
        Interfaces.C.unsigned (Natural'(Addr'Size / 8));
      Connected   : Boolean := False;
      S           : Client_Session;
      Status      : Status_Code;
      Req_Str     : constant String :=
        "GET / HTTP/1.0" & ASCII.CR & ASCII.LF
        & "Host: localhost" & ASCII.CR & ASCII.LF
        & ASCII.CR & ASCII.LF;
      Req_Buf     : Octet_Array (1 .. Req_Str'Length);
      Resp_Buf    : Octet_Array (1 .. 512);
      Written     : Natural := 0;
      Got         : Natural := 0;
      Resp_Prefix : String (1 .. 12) := [others => ' '];
   begin
      if Has_OpenSSL /= 0 then
         Ada.Text_IO.Put_Line
           ("SKIP: openssl not found; skipping loopback TLS 1.3 test");
         return;
      end if;

      RC := Run_Shell
        ("openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 "
         & "-keyout " & Key_Path & " -out " & Cert_Path
         & " -days 1 -nodes -subj '/CN=localhost' "
         & "-addext 'subjectAltName=DNS:localhost' >/dev/null 2>&1");
      Check (RC = 0, "generated temporary localhost test certificate");
      if RC /= 0 then
         return;
      end if;

      RC := Run_Shell
        ("openssl s_server -accept 127.0.0.1:18443 -cert " & Cert_Path
         & " -key " & Key_Path & " -www -quiet >/dev/null 2>&1 & "
         & "echo $! > " & PID_Path);
      Check (RC = 0, "started loopback openssl s_server");

      Addr.Sin_Family := Interfaces.C.unsigned_short (AF_INET);
      Addr.Sin_Port   := Host_To_Net_16 (Port);
      Addr.Sin_Addr   := IPv4_Loopback;

      for Attempt in 1 .. 30 loop
         FD := C_Socket (AF_INET, SOCK_STREAM, 0);
         if FD >= 0 then
            if C_Connect (FD, Addr'Address, Addr_Len) = 0 then
               Connected := True;
               exit;
            end if;
            RC := C_Close_FD (FD);
            FD := -1;
         end if;
         delay 0.05;
      end loop;

      Check (Connected and then FD >= 0, "connected TCP socket to s_server");

      if Connected and then FD >= 0 then
         Init_Session (S);
         Open (S, Valid_Socket_FD (FD), "localhost", Cert_Path, Status);
         Check (Status = Status_OK and then State (S) = State_Handshaking,
                "Open loopback TLS client with test CA");

         if Status = Status_OK then
            Handshake (S, Status);
            Check (Status = Status_OK and then State (S) = State_Established,
                   "TLS handshake completed with verified localhost cert");
         end if;

         if State (S) = State_Established then
            declare
               Neg_Proto : Negotiated_ALPN;
               ALPN_St   : Status_Code;
            begin
               Get_Negotiated_ALPN (S, Neg_Proto, ALPN_St);
               Check (ALPN_St = Status_OK
                      and then Neg_Proto = Negotiated_None,
                      "Get_Negotiated_ALPN returns None when ALPN disabled");
            end;

            for I in Req_Str'Range loop
               Req_Buf (I) := Character'Pos (Req_Str (I));
            end loop;

            Write (S, Req_Buf, Written, Status);
            Check (Status = Status_OK and then Written = Req_Buf'Length,
                   "TLS Write sent HTTP request");

            Read (S, Resp_Buf, Got, Status);
            Check (Status = Status_OK and then Got >= 12,
                   "TLS Read received HTTP response");

            if Status = Status_OK and then Got >= 12 then
               for I in 1 .. 12 loop
                  Resp_Prefix (I) := Character'Val (Resp_Buf (I));
               end loop;
               Check (Resp_Prefix = "HTTP/1.0 200",
                      "Decrypted response starts with HTTP/1.0 200");
            end if;
         end if;

         Close (S, Status);
         Check (Status = Status_OK and then State (S) = State_Closed,
                "TLS Close completed cleanly");
         RC := C_Close_FD (FD);
      end if;

      Run_Shell_Ignore
        ("if [ -f " & PID_Path & " ]; then kill $(cat " & PID_Path
         & ") >/dev/null 2>&1 || true; fi; rm -f "
         & Cert_Path & " " & Key_Path & " " & PID_Path);
   end Test_Loopback_TLS_Handshake;

begin
   Test_Types_And_Validators;
   Test_Runtime_And_Session_Errors;
   Test_Loopback_TLS_Handshake;

   if Failures > 0 then
      Ada.Text_IO.Put_Line ("FAILED:" & Natural'Image (Failures) & " checks");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("ALL TLS_CLIENT TESTS PASSED");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Success);
   end if;
end Test_TLS_Client;
