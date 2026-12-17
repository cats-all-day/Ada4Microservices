with Ada.Text_IO;
with Interfaces;
with HTTP2.Types;             use HTTP2.Types;
with HTTP2.Frames;            use HTTP2.Frames;
with HTTP2.HPACK;             use HTTP2.HPACK;
with HTTP2.Fields;            use HTTP2.Fields;
with HTTP2.Connection;        use HTTP2.Connection;
with HTTP2_Webserver.Router;  use HTTP2_Webserver.Router;
with HTTP2_Webserver.Session; use HTTP2_Webserver.Session;

procedure Test_HTTP2_Webserver is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_32;

   procedure Assert (Cond : Boolean; Msg : String);
   procedure Test_Router;
   procedure Test_Session;

   procedure Assert (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Assert;

   procedure Test_Router is
      Req     : Field_List := Empty_Field_List;
      Rsp     : Field_List;
      Summary : Request_Summary;
      Buf     : Octet_Array (1 .. 64);
      Len     : Natural;
   begin
      Req.Count := 4;
      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (2) := Make_Field_From_String (":scheme", "http");
      Req.Items (3) := Make_Field_From_String (":authority", "localhost");
      Req.Items (4) := Make_Field_From_String (":path", "/");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Index and then not Summary.Is_Head
              and then not Summary.Is_Connect,
              "GET / routes to Route_Index");

      Req.Items (1) := Make_Field_From_String (":method", "HEAD");
      Req.Items (4) := Make_Field_From_String (":path", "/health");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Health and then Summary.Is_Head,
              "HEAD /health routes to Route_Health with Is_Head");

      Req.Items (1) := Make_Field_From_String (":method", "POST");
      Req.Items (4) := Make_Field_From_String (":path", "/echo");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Echo and then not Summary.Is_Head,
              "POST /echo routes to Route_Echo");

      Req.Items (1) := Make_Field_From_String (":method", "OPTIONS");
      Req.Items (4) := Make_Field_From_String (":path", "*");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Options,
              "OPTIONS * routes to Route_Options");

      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (4) := Make_Field_From_String (":path", "/missing");
      Classify_Request (Req, Summary);
      Assert (Summary.Route = Route_Not_Found,
              "GET /missing routes to Route_Not_Found");

      Format_Decimal (0, Buf, Len);
      Assert (Len = 1 and then Octets_Equal_String (Buf (1 .. 1), "0"),
              "Format_Decimal(0) = '0'");
      Format_Decimal (12345, Buf, Len);
      Assert (Len = 5 and then Octets_Equal_String (Buf (1 .. 5), "12345"),
              "Format_Decimal(12345) = '12345'");

      Build_Response_Headers
        (Route_Index, Static_Body_Length (Route_Index), Rsp);
      Assert (Rsp.Count = 4
              and then Octets_Equal_String
                         (Rsp.Items (1).Value (1 .. Rsp.Items (1).Value_Len),
                          "200")
              and then Octets_Equal_String
                         (Rsp.Items (3).Value (1 .. Rsp.Items (3).Value_Len),
                          "31"),
              "200 OK headers for Route_Index with content-length 31");

      Copy_Static_Body_Chunk
        (Route_Index, 0, Static_Body_Length (Route_Index), Buf);
      Assert (Octets_Equal_String
                (Buf (1 .. Static_Body_Length (Route_Index)),
                 "Hello from SPARK HTTP/2 Server" & ASCII.LF),
              "Copy_Static_Body_Chunk copies Route_Index body");

      Build_Response_Headers
        (Route_Not_Found, Static_Body_Length (Route_Not_Found), Rsp);
      Assert (Octets_Equal_String
                (Rsp.Items (1).Value (1 .. Rsp.Items (1).Value_Len), "404")
              and then Octets_Equal_String
                         (Rsp.Items (3).Value (1 .. Rsp.Items (3).Value_Len),
                          "10"),
              "404 headers for Route_Not_Found");
   end Test_Router;

   procedure Test_Session is
      Sess     : Server_Session;
      Cli      : Connection;
      Wire     : Octet_Array (0 .. Max_Outbound_Buffer_Size - 1);
      Wire_Len : Natural;
      Consumed : Natural;
      Stat     : Protocol_Status;
      Evt      : Inbound_Event;
      Req      : Field_List := Empty_Field_List;
      Body_Acc : Octet_Array (1 .. 128) := [others => 0];
      Body_Len : Natural := 0;

      procedure Feed_Client_To_Server;
      procedure Pump_Server_To_Client (Saw_Last : out Event_Kind);
      procedure Do_Handshake;

      procedure Feed_Client_To_Server is
         Used : Natural;
      begin
         Drain_Outbound (Cli, Wire, Wire_Len);
         if Wire_Len > 0 then
            Feed_Bytes (Sess, Wire (0 .. Wire_Len - 1), Used);
            Assert (Used = Wire_Len, "Session consumed all client bytes");
         end if;
      end Feed_Client_To_Server;

      procedure Pump_Server_To_Client (Saw_Last : out Event_Kind) is
         Pos : Natural := 0;
         Hdr : Frame_Header;
         Len : Natural;
      begin
         Saw_Last := Event_None;
         Take_Outbound (Sess, Wire, Wire_Len);
         while Pos + Frame_Header_Size <= Wire_Len loop
            Hdr := Decode_Header (Wire (Pos .. Pos + Frame_Header_Size - 1));
            Pos := Pos + Frame_Header_Size;
            Len := Natural (Hdr.Length);
            Process_Frame (Cli, Hdr, Wire (Pos .. Pos + Len - 1), Evt);
            Pos := Pos + Len;
            if Evt.Kind = Event_Data_Received then
               for I in 0 .. Natural (Evt.Data_Length) - 1 loop
                  Body_Len := Body_Len + 1;
                  Body_Acc (Body_Len) :=
                    Wire (Pos - Len + Natural (Evt.Data_Offset) + I);
               end loop;
            end if;
            if Evt.Kind /= Event_None then
               Saw_Last := Evt.Kind;
            end if;
         end loop;
         Assert (Pos = Wire_Len, "All server frames decoded cleanly");
      end Pump_Server_To_Client;

      procedure Do_Handshake is
         Saw : Event_Kind;
      begin
         Initialize_Session (Sess);
         Initialize (Cli, Client);

         --  Split client preface across two chunks
         Drain_Outbound (Cli, Wire, Wire_Len);
         Assert (Wire_Len >= 24, "Client outbound contains preface");
         Feed_Bytes (Sess, Wire (0 .. 9), Consumed);
         Assert (Consumed = 10 and then not Sess.Preface_Done
                 and then not Should_Close_Session (Sess),
                 "Partial valid preface waits cleanly");
         Feed_Bytes (Sess, Wire (10 .. Wire_Len - 1), Consumed);
         Assert (Consumed = Wire_Len - 10 and then Sess.Preface_Done,
                 "Full preface + client SETTINGS accepted");

         Pump_Server_To_Client (Saw);
         Assert (Cli.State = Open, "Client opened after server SETTINGS");
         Feed_Client_To_Server;
      end Do_Handshake;

      Saw : Event_Kind;
   begin
      --  1. Short invalid preface immediately yields GOAWAY(PROTOCOL_ERROR)
      Initialize_Session (Sess);
      Take_Outbound (Sess, Wire, Wire_Len);
      Feed_Bytes
        (Sess,
         [Octet (Character'Pos ('G')), Octet (Character'Pos ('E')),
          Octet (Character'Pos ('T'))],
         Consumed);
      Assert (Should_Close_Session (Sess) and then Has_Pending_Outbound (Sess),
              "Short invalid preface flags Should_Close + queues GOAWAY");
      Take_Outbound (Sess, Wire, Wire_Len);
      Assert (Wire_Len >= Frame_Header_Size + GoAway_Min_Size
              and then Decode_Header
                         (Wire (0 .. Frame_Header_Size - 1)).Frame_Type
                       = Frame_GoAway,
              "Short invalid preface emits GOAWAY");

      --  2. Handshake + GET / + HEAD / + POST /echo
      Do_Handshake;
      Req.Count := 4;
      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (2) := Make_Field_From_String (":scheme", "http");
      Req.Items (3) := Make_Field_From_String (":authority", "localhost");
      Req.Items (4) := Make_Field_From_String (":path", "/");
      Queue_Request_Headers (Cli, 1, Req, True, True, Stat);
      Assert (Is_OK (Stat), "Client queued GET / on stream 1");
      Feed_Client_To_Server;
      Body_Len := 0;
      Pump_Server_To_Client (Saw);
      Assert (Saw = Event_Data_Received and then Evt.End_Stream
              and then Body_Len = 31
              and then Octets_Equal_String
                         (Body_Acc (1 .. 31),
                          "Hello from SPARK HTTP/2 Server" & ASCII.LF),
              "GET / returned 31-byte body");

      Req.Items (1) := Make_Field_From_String (":method", "HEAD");
      Queue_Request_Headers (Cli, 3, Req, True, True, Stat);
      Assert (Is_OK (Stat), "Client queued HEAD / on stream 3");
      Feed_Client_To_Server;
      Pump_Server_To_Client (Saw);
      Assert (Saw = Event_Headers_Received and then Evt.End_Stream,
              "HEAD / ended stream on HEADERS");

      Req.Items (1) := Make_Field_From_String (":method", "POST");
      Req.Items (4) := Make_Field_From_String (":path", "/echo");
      Queue_Request_Headers (Cli, 5, Req, False, True, Stat);
      Assert (Is_OK (Stat), "Client queued POST /echo headers");
      Queue_Data
        (Cli, 5,
         [Octet (Character'Pos ('s')), Octet (Character'Pos ('p')),
          Octet (Character'Pos ('a')), Octet (Character'Pos ('r')),
          Octet (Character'Pos ('k'))],
         True, Stat);
      Assert (Is_OK (Stat), "Client queued POST /echo data");
      Feed_Client_To_Server;
      Body_Len := 0;
      Pump_Server_To_Client (Saw);
      Assert (Saw = Event_Data_Received and then Body_Len = 5
              and then Octets_Equal_String (Body_Acc (1 .. 5), "spark"),
              "POST /echo echoed 'spark'");

      --  3. Flow-control blocking at INITIAL_WINDOW_SIZE = 0 then resume
      Do_Handshake;
      Queue_Settings
        (Cli, [(ID => Settings_Initial_Window_Size, Value => 0)], Stat);
      Assert (Is_OK (Stat), "Client queued INITIAL_WINDOW_SIZE=0");
      Feed_Client_To_Server;
      Pump_Server_To_Client (Saw);

      Req.Items (1) := Make_Field_From_String (":method", "GET");
      Req.Items (4) := Make_Field_From_String (":path", "/");
      Queue_Request_Headers (Cli, 1, Req, True, True, Stat);
      Feed_Client_To_Server;
      Body_Len := 0;
      Pump_Server_To_Client (Saw);
      Assert (Saw = Event_Headers_Received and then not Evt.End_Stream
              and then Body_Len = 0,
              "Blocked response sends HEADERS without DATA when window=0");

      Queue_Settings
        (Cli, [(ID => Settings_Initial_Window_Size, Value => 5)], Stat);
      Feed_Client_To_Server;
      Take_Outbound (Sess, Wire, Wire_Len);
      declare
         Pos        : Natural := 0;
         Hdr        : Frame_Header;
         Saw_Ack    : Boolean := False;
         Data_Bytes : Natural := 0;
         Last_End   : Boolean := False;
      begin
         while Pos + Frame_Header_Size <= Wire_Len loop
            Hdr := Decode_Header (Wire (Pos .. Pos + Frame_Header_Size - 1));
            Pos := Pos + Frame_Header_Size;
            if Hdr.Frame_Type = Frame_Settings
              and then Has_Flag (Hdr.Flags, Flag_Ack)
            then
               Saw_Ack := True;
            elsif Hdr.Frame_Type = Frame_Data then
               Data_Bytes := Data_Bytes + Natural (Hdr.Length);
               Last_End   := Has_Flag (Hdr.Flags, Flag_End_Stream);
               Assert (Octets_Equal_String
                         (Wire (Pos .. Pos + Natural (Hdr.Length) - 1),
                          "Hello"),
                       "First DATA chunk is 'Hello'");
            end if;
            Pos := Pos + Natural (Hdr.Length);
         end loop;
         Assert (Pos = Wire_Len and then Saw_Ack and then Data_Bytes = 5
                 and then not Last_End,
                 "Increasing INITIAL_WINDOW_SIZE to 5 releases 5 DATA bytes");
      end;

      Queue_Window_Update (Cli, 1, 100, Stat);
      Feed_Client_To_Server;
      Take_Outbound (Sess, Wire, Wire_Len);
      declare
         Pos        : Natural := 0;
         Hdr        : Frame_Header;
         Data_Bytes : Natural := 0;
         Last_End   : Boolean := False;
      begin
         while Pos + Frame_Header_Size <= Wire_Len loop
            Hdr := Decode_Header (Wire (Pos .. Pos + Frame_Header_Size - 1));
            Pos := Pos + Frame_Header_Size;
            if Hdr.Frame_Type = Frame_Data then
               Data_Bytes := Data_Bytes + Natural (Hdr.Length);
               Last_End   := Has_Flag (Hdr.Flags, Flag_End_Stream);
            end if;
            Pos := Pos + Natural (Hdr.Length);
         end loop;
         Assert (Pos = Wire_Len and then Data_Bytes = 26 and then Last_End,
                 "WINDOW_UPDATE releases remaining 26 bytes with END_STREAM");
      end;

      --  4. Concurrency cap (> 100 open streams -> RST_STREAM REFUSED_STREAM)
      Do_Handshake;
      Req.Items (1) := Make_Field_From_String (":method", "POST");
      Req.Items (4) := Make_Field_From_String (":path", "/echo");
      for K in 1 .. 100 loop
         declare
            SID : constant Non_Zero_Stream_ID :=
              Non_Zero_Stream_ID (2 * K - 1);
         begin
            Queue_Request_Headers (Cli, SID, Req, False, True, Stat);
            Assert (Is_OK (Stat), "Queued concurrent stream");
            Feed_Client_To_Server;
         end;
      end loop;
      Cli.Peer_Settings.Has_Max_Concurrent_Streams := False;
      Queue_Request_Headers (Cli, 201, Req, False, True, Stat);
      Assert (Is_OK (Stat), "Client queued 101st stream 201");
      Feed_Client_To_Server;
      Pump_Server_To_Client (Saw);
      Assert (Saw = Event_RST_Stream_Received and then Evt.Stream = 201
              and then Evt.Error = Err_Refused_Stream,
              "101st concurrent stream rejected with REFUSED_STREAM");

      --  5. Oversized frame header (> Max_Rx_Payload_Size) -> GOAWAY
      Do_Handshake;
      declare
         Big_Hdr : Octet_Array (0 .. Frame_Header_Size - 1);
      begin
         Encode_Header
           ((Length     => 100_000,
             Frame_Type => Frame_Data,
             Flags      => Flag_None,
             Stream     => 1),
            Big_Hdr);
         Feed_Bytes (Sess, Big_Hdr, Consumed);
         Assert (Should_Close_Session (Sess),
                 "Oversized frame triggers Should_Close");
         Take_Outbound (Sess, Wire, Wire_Len);
         Assert (Wire_Len >= Frame_Header_Size + GoAway_Min_Size
                 and then Decode_Header
                            (Wire (0 .. Frame_Header_Size - 1)).Frame_Type
                          = Frame_GoAway,
                 "Oversized frame emits GOAWAY");
      end;
   end Test_Session;

begin
   Test_Router;
   Test_Session;
   Ada.Text_IO.Put_Line ("PASS: All HTTP2_Webserver tests passed.");
end Test_HTTP2_Webserver;
