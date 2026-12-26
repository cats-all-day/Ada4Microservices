--  Loopback integration tests for HTTP_Client_Sync (standalone sync driver):
--    1. Plain TCP HTTP/1.1 GET (Content-Length) + DNS TTL cache hit
--    2. Plain TCP HTTP/1.1 POST + chunked response
--    3. Timeout enforcement against a stalled TCP server
--    4. HTTPS (TLS 1.3 + custom CA + ALPN http/1.1) over loopback

with Ada.Command_Line;
with Ada.Text_IO;
with Interfaces.C;
with Interfaces.C.Strings;
with HTTP_Client.Types;      use HTTP_Client.Types;
with HTTP_Client_Sync.Types; use HTTP_Client_Sync.Types;
with HTTP_Client_Sync.POSIX;
with HTTP_Client_Sync.Client;

procedure Test_HTTP_Client_Sync is
   use Ada.Text_IO;
   use type Interfaces.C.int;

   Passed : Natural := 0;
   Failed : Natural := 0;

   function C_System
     (Cmd : Interfaces.C.Strings.chars_ptr) return Interfaces.C.int
     with Import => True, Convention => C, External_Name => "system";

   procedure Check (Name : String; Cond : Boolean);
   function Run_Shell (Cmd : String) return Interfaces.C.int;
   procedure Run_Shell_Ignore (Cmd : String);
   function To_Octets (S : String) return Octet_Array;
   function To_Str (B : Octet_Array) return String;
   procedure Test_HTTP1_Loopback_And_Timeout;
   procedure Test_IPv6_And_Monotonic_Clock;
   procedure Test_HTTPS_Loopback;

   procedure Check (Name : String; Cond : Boolean) is
   begin
      if Cond then
         Passed := Passed + 1;
      else
         Failed := Failed + 1;
         Put_Line ("FAIL: " & Name);
      end if;
   end Check;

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

   function To_Octets (S : String) return Octet_Array is
      Res : Octet_Array (1 .. S'Length);
   begin
      for I in 0 .. S'Length - 1 loop
         Res (1 + I) := Octet (Character'Pos (S (S'First + I)));
      end loop;
      return Res;
   end To_Octets;

   function To_Str (B : Octet_Array) return String is
      Res : String (1 .. B'Length);
   begin
      for I in 0 .. B'Length - 1 loop
         Res (1 + I) := Character'Val (Natural (B (B'First + I)));
      end loop;
      return Res;
   end To_Str;

   procedure Test_HTTP1_Loopback_And_Timeout is
      PID_Path : constant String := "/tmp/ada4m_sync_http1.pid";
      Py_Cmd   : constant String :=
        "python3 tests/loopback_server.py 18181 >/dev/null 2>&1 & "
        & "echo $! > " & PID_Path;

      Cli      : HTTP_Client_Sync.Client.Sync_Client;
      Cfg      : Client_Config := Default_Client_Config;
      Req      : Request_Spec := Empty_Request;
      Head     : Response_Head;
      Body_Buf : Octet_Array (1 .. 4_096);
      Body_Len : Natural;
      Net_St   : Transport_Status;
      Proto_St : Client_Status;
      St       : Client_Status;
      RC       : Interfaces.C.int;
   begin
      RC := Run_Shell (Py_Cmd);
      Check ("started loopback python HTTP/1.1 server", RC = 0);
      delay 0.25;

      HTTP_Client_Sync.Client.Initialize (Cli);
      Cfg.Timeout_Ms := 3_000;

      --  1. GET /ok via localhost (populates DNS TTL cache)
      Make_Host ("localhost", Req.Host, St);
      Make_Target ("/ok", Req.Target, St);
      Req.Port := 18_181;
      HTTP_Client_Sync.Client.Execute
        (Cli, Req, To_Octets (""), Cfg, Head, Body_Buf, Body_Len,
         Net_St, Proto_St);
      Check ("sync GET /ok succeeds",
             Net_St = Transport_OK and then Proto_St = Status_OK
             and then Head.Status_Code = 200
             and then To_Str (Body_Buf (1 .. Body_Len)) = "hello");
      Check ("DNS TTL cache populated",
             DNS_Cache_Table.Active_Count (Cli.DNS_Cache) = 1);

      --  2. POST /chunk via localhost (reuses cached DNS entry)
      Req := Empty_Request;
      Make_Host ("localhost", Req.Host, St);
      Make_Target ("/chunk", Req.Target, St);
      Req.Method   := Method_POST;
      Req.Port     := 18_181;
      Req.Body_Len := 4;
      HTTP_Client_Sync.Client.Execute
        (Cli, Req, To_Octets ("body"), Cfg, Head, Body_Buf, Body_Len,
         Net_St, Proto_St);
      Check ("sync POST /chunk succeeds",
             Net_St = Transport_OK and then Proto_St = Status_OK
             and then Head.Status_Code = 200
             and then To_Str (Body_Buf (1 .. Body_Len)) = "abcdef");

      --  3. GET /slow with 250ms timeout -> Transport_Timeout
      Req := Empty_Request;
      Make_Host ("127.0.0.1", Req.Host, St);
      Make_Target ("/slow", Req.Target, St);
      Req.Port       := 18_181;
      Cfg.Timeout_Ms := 250;
      HTTP_Client_Sync.Client.Execute
        (Cli, Req, To_Octets (""), Cfg, Head, Body_Buf, Body_Len,
         Net_St, Proto_St);
      Check ("sync GET /slow times out cleanly", Net_St = Transport_Timeout);

      Run_Shell_Ignore
        ("if [ -f " & PID_Path & " ]; then kill $(cat " & PID_Path
         & ") >/dev/null 2>&1 || true; fi; rm -f " & PID_Path);
   end Test_HTTP1_Loopback_And_Timeout;

   procedure Test_IPv6_And_Monotonic_Clock is
      use type Interfaces.Integer_64;
      PID_Path : constant String := "/tmp/ada4m_sync_ipv6.pid";
      T1, T2   : Interfaces.Integer_64;
      Cli      : HTTP_Client_Sync.Client.Sync_Client;
      Cfg      : Client_Config := Default_Client_Config;
      Req      : Request_Spec := Empty_Request;
      Head     : Response_Head;
      Body_Buf : Octet_Array (1 .. 4_096);
      Body_Len : Natural;
      Net_St   : Transport_Status;
      Proto_St : Client_Status;
      St       : Client_Status;
      RC       : Interfaces.C.int;
   begin
      T1 := HTTP_Client_Sync.POSIX.Current_Monotonic_Seconds;
      T2 := HTTP_Client_Sync.POSIX.Current_Monotonic_Seconds;
      Check ("monotonic clock non-negative and non-decreasing",
             T1 >= 0 and then T2 >= T1);

      RC := Run_Shell
        ("python3 tests/loopback_server.py 18183 ::1 >/dev/null 2>&1 & "
         & "echo $! > " & PID_Path);
      Check ("started IPv6 loopback server", RC = 0);
      delay 0.25;

      HTTP_Client_Sync.Client.Initialize (Cli);
      Cfg.Timeout_Ms := 3_000;
      Make_Host ("[::1]", Req.Host, St);
      Check ("make [::1] host", St = Status_OK);
      Make_Target ("/ok", Req.Target, St);
      Req.Port := 18_183;

      HTTP_Client_Sync.Client.Execute
        (Cli, Req, To_Octets (""), Cfg, Head, Body_Buf, Body_Len,
         Net_St, Proto_St);
      Check ("sync IPv6 GET http://[::1]:18183/ok succeeds",
             Net_St = Transport_OK and then Proto_St = Status_OK
             and then Head.Status_Code = 200
             and then To_Str (Body_Buf (1 .. Body_Len)) = "hello");

      Run_Shell_Ignore
        ("if [ -f " & PID_Path & " ]; then kill $(cat " & PID_Path
         & ") >/dev/null 2>&1 || true; fi; rm -f " & PID_Path);
   end Test_IPv6_And_Monotonic_Clock;

   procedure Test_HTTPS_Loopback is
      Cert_Path : constant String := "/tmp/ada4m_sync_tls.crt";
      Key_Path  : constant String := "/tmp/ada4m_sync_tls.key";
      PID_Path  : constant String := "/tmp/ada4m_sync_tls.pid";
      Cli       : HTTP_Client_Sync.Client.Sync_Client;
      Cfg       : Client_Config := Default_Client_Config;
      Req       : Request_Spec := Empty_Request;
      Head      : Response_Head;
      Body_Buf  : Octet_Array (1 .. 16_384);
      Body_Len  : Natural;
      Net_St    : Transport_Status;
      Proto_St  : Client_Status;
      St        : Client_Status;
      CA_OK     : Boolean;
      RC        : Interfaces.C.int;
   begin
      if Run_Shell ("command -v openssl >/dev/null 2>&1") /= 0 then
         Put_Line ("SKIP: openssl not found; skipping HTTPS loopback test");
         return;
      end if;

      RC := Run_Shell
        ("openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 "
         & "-keyout " & Key_Path & " -out " & Cert_Path
         & " -days 1 -nodes -subj '/CN=localhost' "
         & "-addext 'subjectAltName=DNS:localhost' >/dev/null 2>&1");
      Check ("generated TLS cert for sync client", RC = 0);
      if RC /= 0 then
         return;
      end if;

      RC := Run_Shell
        ("openssl s_server -accept 127.0.0.1:18444 -cert " & Cert_Path
         & " -key " & Key_Path
         & " -alpn http/1.1 -www -quiet >/dev/null 2>&1 & "
         & "echo $! > " & PID_Path);
      Check ("started openssl s_server with ALPN http/1.1", RC = 0);
      delay 0.25;

      HTTP_Client_Sync.Client.Initialize (Cli);
      Cfg.Timeout_Ms := 4_000;
      Cfg.Protocol   := Prefer_Auto_ALPN;
      Set_CA_File (Cfg, Cert_Path, CA_OK);
      Check ("set CA file", CA_OK);

      Make_Host ("localhost", Req.Host, St);
      Make_Target ("/", Req.Target, St);
      Req.Scheme := Scheme_HTTPS;
      Req.Port   := 18_444;

      HTTP_Client_Sync.Client.Execute
        (Cli, Req, To_Octets (""), Cfg, Head, Body_Buf, Body_Len,
         Net_St, Proto_St);
      Check ("sync HTTPS GET over TLS+ALPN succeeds",
             Net_St = Transport_OK and then Proto_St = Status_OK
             and then Head.Status_Code = 200 and then Body_Len > 0);

      Run_Shell_Ignore
        ("if [ -f " & PID_Path & " ]; then kill $(cat " & PID_Path
         & ") >/dev/null 2>&1 || true; fi; rm -f "
         & Cert_Path & " " & Key_Path & " " & PID_Path);
   end Test_HTTPS_Loopback;

begin
   Test_HTTP1_Loopback_And_Timeout;
   Test_IPv6_And_Monotonic_Clock;
   Test_HTTPS_Loopback;

   Put_Line ("http_client_sync tests: " & Passed'Image & " passed," &
               Failed'Image & " failed.");
   if Failed > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Test_HTTP_Client_Sync;
