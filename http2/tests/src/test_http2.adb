with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;

procedure Test_HTTP2 is
   use type Interfaces.Unsigned_8;
   use HTTP2.Types;

   procedure Assert (Condition : Boolean; Label : String);
   procedure Test_Types;

   procedure Assert (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
         raise Program_Error with "Assertion failed: " & Label;
      end if;
   end Assert;

   procedure Test_Types is
      Short_Preface : constant Octet_Array (0 .. 10) := [others => 16#50#];
      Bad_Preface   : Octet_Array (0 .. 23) := Client_Connection_Preface;
      Extra_Preface : Octet_Array (10 .. 35) := [others => 16#00#];
   begin
      --  Stream ID parity & ownership (RFC 9113 Section 5.1.1)
      Assert (not Is_Client_Stream_ID (0), "Stream 0 not client");
      Assert (not Is_Server_Stream_ID (0), "Stream 0 not server");
      Assert (Is_Client_Stream_ID (1), "Stream 1 is client");
      Assert (Is_Server_Stream_ID (2), "Stream 2 is server");
      Assert (Is_Local_Initiated (Client, 1), "Client owns odd");
      Assert (Is_Peer_Initiated (Client, 2), "Client peer owns even");
      Assert (Is_Local_Initiated (Server, 2), "Server owns even");
      Assert (Is_Peer_Initiated (Server, 1), "Server peer owns odd");

      --  Client connection preface (RFC 9113 Section 3.4)
      Assert (Matches_Client_Preface (Client_Connection_Preface),
              "Exact client preface matches");
      Assert (not Matches_Client_Preface (Short_Preface),
              "Short buffer does not match preface");
      Bad_Preface (23) := 16#00#;
      Assert (not Matches_Client_Preface (Bad_Preface),
              "Corrupted final octet rejected");
      Extra_Preface (10 .. 33) := Client_Connection_Preface;
      Assert (Matches_Client_Preface (Extra_Preface),
              "Non-zero First buffer with trailing bytes matches");

      --  Flag masks & sanitization (RFC 9113 Section 4.1)
      Assert (Sanitize_Flags (Frame_Data, 16#FF#) = 16#09#,
              "DATA flags masked to END_STREAM | PADDED");
      Assert (Sanitize_Flags (Frame_Headers, 16#FF#) = 16#2D#,
              "HEADERS flags masked to 0x2D");
      Assert (Sanitize_Flags (Frame_Settings, 16#FF#) = 16#01#,
              "SETTINGS flags masked to ACK");
      Assert (Sanitize_Flags (Frame_Ping, 16#FF#) = 16#01#,
              "PING flags masked to ACK");
      Assert (Sanitize_Flags (Frame_Priority, 16#FF#) = 16#00#,
              "PRIORITY has no defined flags");
      Assert (Sanitize_Flags (16#FE#, 16#FF#) = 16#00#,
              "Unknown frame type has no defined flags");

      --  Protocol status constructors (RFC 9113 Section 5.4)
      Assert (Is_OK (Status_OK), "Status_OK is OK");
      Assert (not Is_OK (Make_Connection_Error (Err_Protocol_Error)),
              "Connection error is not OK");
      Assert (not Is_OK (Make_Stream_Error (1, Err_Stream_Closed)),
              "Stream error is not OK");
   end Test_Types;

begin
   Test_Types;
   Ada.Text_IO.Put_Line ("PASS: All HTTP2 tests passed.");
end Test_HTTP2;
