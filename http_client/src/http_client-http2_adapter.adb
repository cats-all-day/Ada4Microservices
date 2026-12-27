--  Implementation of HTTP_Client.HTTP2_Adapter.

with Interfaces;
with HTTP2.Frames;
with HTTP2.Settings;
with HTTP2.HPACK;
with HTTP2.Fields;

package body HTTP_Client.HTTP2_Adapter
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Types.UInt24;
   use type HTTP2.Connection.Event_Kind;

   Max_Interim_Responses : constant Positive := 4;

   function To_Lower_Byte (B : Octet) return Octet is
     (if B in 65 .. 90 then B + 32 else B);

   procedure Format_Authority
     (Req     : Request_Spec;
      Out_Str : out String;
      Out_Len : out Natural;
      OK      : out Boolean)
     with Pre  => Is_Valid_Host (Req.Host)
                  and then Out_Str'First = 1
                  and then Out_Str'Length >= Max_Host_Length + 6,
          Post => (if OK then Out_Len in 1 .. Out_Str'Length
                   else Out_Len = 0);

   procedure Shift_Rx
     (Buf   : in out H2_Rx_Buffer;
      Len   : in out H2_Rx_Len_Type;
      Count : Natural)
     with Pre  => Count <= Len,
          Post => Len = Len'Old - Count;

   procedure Fail_Exchange
     (Exch   : in out HTTP2_Exchange;
      Reason : Client_Status)
     with Pre  => Exchange_Valid (Exch),
          Post => Exchange_Valid (Exch)
                  and then Exch.State = H2_Error
                  and then Exch.Error_Status = Reason
                  and then Exch.Rx_Len = Exch.Rx_Len'Old;

   procedure Format_Authority
     (Req     : Request_Spec;
      Out_Str : out String;
      Out_Len : out Natural;
      OK      : out Boolean)
   is
      Digits_Buf : String (1 .. 5) := [others => '0'];
      D_Count    : Natural         := 0;
      Rem_Port   : Natural         := Req.Port;
      Pos        : Natural         := 0;
   begin
      Out_Str := [others => ' '];

      for I in 1 .. Req.Host.Length loop
         pragma Loop_Invariant (Pos = I - 1);
         Pos := Pos + 1;
         Out_Str (Pos) := Req.Host.Data (I);
      end loop;

      if Req.Port /= Default_Port (Req.Scheme) then
         Pos := Pos + 1;
         Out_Str (Pos) := ':';
         while Rem_Port > 0 and then D_Count < 5 loop
            D_Count := D_Count + 1;
            Digits_Buf (D_Count) :=
              Character'Val (Character'Pos ('0') + (Rem_Port mod 10));
            Rem_Port := Rem_Port / 10;
            pragma Loop_Invariant (D_Count in 1 .. 5);
         end loop;
         for I in 1 .. D_Count loop
            pragma Loop_Invariant (Pos = Req.Host.Length + 1 + (I - 1));
            Pos := Pos + 1;
            Out_Str (Pos) := Digits_Buf (D_Count - I + 1);
         end loop;
      end if;

      Out_Len := Pos;
      OK      := True;
   end Format_Authority;

   procedure Shift_Rx
     (Buf   : in out H2_Rx_Buffer;
      Len   : in out H2_Rx_Len_Type;
      Count : Natural)
   is
      New_Len : constant H2_Rx_Len_Type := Len - Count;
   begin
      if Count = 0 then
         return;
      end if;
      for I in 1 .. New_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := New_Len;
   end Shift_Rx;

   procedure Fail_Exchange
     (Exch   : in out HTTP2_Exchange;
      Reason : Client_Status)
   is
   begin
      Exch.State        := H2_Error;
      Exch.Error_Status := Reason;
   end Fail_Exchange;

   procedure Initialize
     (Exch   : out HTTP2_Exchange;
      Status : out Client_Status)
   is
      Entries : constant HTTP2.Settings.Setting_Entry_Array (1 .. 1) :=
        [1 => (ID => HTTP2.Types.Settings_Enable_Push, Value => 0)];
      H2_Stat : HTTP2.Types.Protocol_Status;
   begin
      Exch.State         := H2_Idle;
      Exch.Stream        := 1;
      Exch.Resp          := Empty_Response_Head;
      Exch.Interim_Count := 0;
      Exch.Rx_Buf        := [others => 0];
      Exch.Rx_Len        := 0;
      Exch.Error_Status  := Status_OK;

      HTTP2.Connection.Initialize_With_Settings
        (Conn    => Exch.Conn,
         Role    => HTTP2.Types.Client,
         Entries => Entries,
         Status  => H2_Stat);

      if HTTP2.Types.Is_OK (H2_Stat) then
         Status := Status_OK;
      else
         Exch.State        := H2_Error;
         Exch.Error_Status := Status_Protocol_Error;
         Status            := Status_Protocol_Error;
      end if;
   end Initialize;

   procedure Start_Request
     (Exch     : in out HTTP2_Exchange;
      Req      : Request_Spec;
      Req_Body : Octet_Array;
      Status   : out Client_Status)
   is
      H2_Fields : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Auth_Str  : String (1 .. Max_Host_Length + 6);
      Auth_Len  : Natural;
      Auth_OK   : Boolean;
      H2_Stat   : HTTP2.Types.Protocol_Status;
      End_Hdr   : constant Boolean := (Req_Body'Length = 0);
   begin
      if Exch.State /= H2_Idle then
         Status := Status_Invalid_Request;
         return;
      end if;

      if not Is_Valid_Request (Req)
        or else Req.Body_Len /= Req_Body'Length
      then
         Fail_Exchange (Exch, Status_Invalid_Request);
         Status := Status_Invalid_Request;
         return;
      end if;

      Format_Authority (Req, Auth_Str, Auth_Len, Auth_OK);
      if not Auth_OK or else Auth_Len > HTTP2.HPACK.Max_Field_Value_Len then
         Fail_Exchange (Exch, Status_Invalid_Request);
         Status := Status_Invalid_Request;
         return;
      end if;

      --  RFC 9113 Section 8.3.1: mandatory pseudo-headers first.
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":method", Method_String (Req.Method));
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":scheme", Scheme_String (Req.Scheme));
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":authority", Auth_Str (1 .. Auth_Len));
      HTTP2.HPACK.Append_Field_String
        (H2_Fields, ":path", Req.Target.Data (1 .. Req.Target.Length));

      --  Copy user headers lowercased, skipping Host and rejecting
      --  connection-specific HTTP/1.1 headers per RFC 9113 Section 8.2.2.
      for I in 1 .. Req.Headers.Count loop
         pragma Loop_Invariant
           (H2_Fields.Count <= HTTP2.HPACK.Max_Header_Fields);
         declare
            Src    : constant HTTP2.HPACK.Field_Line :=
              HTTP2.HPACK.Get_Field_Line (Req.Headers, I);
            Dst    : HTTP2.HPACK.Field_Line := HTTP2.HPACK.Empty_Field;
            Add_OK : Boolean;
         begin
            if Src.Name_Len = 0 then
               Fail_Exchange (Exch, Status_Invalid_Header);
               Status := Status_Invalid_Header;
               return;
            end if;

            for K in 1 .. Src.Name_Len loop
               Dst.Name (K) := To_Lower_Byte (Src.Name (K));
            end loop;
            Dst.Name_Len := Src.Name_Len;

            for K in 1 .. Src.Value_Len loop
               Dst.Value (K) := Src.Value (K);
            end loop;
            Dst.Value_Len := Src.Value_Len;

            if not Equal_Ignore_Case
                     (Dst.Name (1 .. Dst.Name_Len), "host")
            then
               if HTTP2.Fields.Is_Forbidden_Connection_Header
                    (Dst.Name (1 .. Dst.Name_Len),
                     Dst.Value (1 .. Dst.Value_Len))
               then
                  Fail_Exchange (Exch, Status_Invalid_Header);
                  Status := Status_Invalid_Header;
                  return;
               end if;

               if H2_Fields.Count = HTTP2.HPACK.Max_Header_Fields then
                  Fail_Exchange (Exch, Status_Too_Many_Headers);
                  Status := Status_Too_Many_Headers;
                  return;
               end if;

               HTTP2.HPACK.Try_Append_Field_Line (H2_Fields, Dst, Add_OK);
               if not Add_OK then
                  Fail_Exchange (Exch, Status_Header_Too_Large);
                  Status := Status_Header_Too_Large;
                  return;
               end if;
            end if;
         end;
      end loop;

      HTTP2.Connection.Queue_Request_Headers
        (Conn        => Exch.Conn,
         Stream      => Exch.Stream,
         Fields      => H2_Fields,
         End_Stream  => End_Hdr,
         Use_Huffman => True,
         Status      => H2_Stat);
      if not HTTP2.Types.Is_OK (H2_Stat) then
         Fail_Exchange (Exch, Status_Protocol_Error);
         Status := Status_Protocol_Error;
         return;
      end if;

      if Req_Body'Length > 0 then
         HTTP2.Connection.Queue_Data
           (Conn       => Exch.Conn,
            Stream     => Exch.Stream,
            Data       => Req_Body,
            End_Stream => True,
            Status     => H2_Stat);
         if not HTTP2.Types.Is_OK (H2_Stat) then
            Fail_Exchange (Exch, Status_Protocol_Error);
            Status := Status_Protocol_Error;
            return;
         end if;
      end if;

      Exch.State := H2_Awaiting_Response;
      Status     := Status_OK;
   end Start_Request;

   procedure Process_One_Frame
     (Exch     : in out HTTP2_Exchange;
      Hdr      : HTTP2.Frames.Frame_Header;
      Payload  : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural)
     with Pre  => Exchange_Valid (Exch)
                  and then Payload'Length <=
                    Natural (HTTP2.Types.Max_Max_Frame_Size)
                  and then Natural (Hdr.Length) = Payload'Length
                  and then Body_Len <= Body_Buf'Length
                  and then Body_Buf'Length <= 1_048_576,
          Post => Exchange_Valid (Exch)
                  and then Body_Len <= Body_Buf'Length
                  and then Exch.Rx_Len = Exch.Rx_Len'Old;

   procedure Process_One_Frame
     (Exch     : in out HTTP2_Exchange;
      Hdr      : HTTP2.Frames.Frame_Header;
      Payload  : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural)
   is
      Evt     : HTTP2.Connection.Inbound_Event;
      WU_Stat : HTTP2.Types.Protocol_Status;
   begin
      HTTP2.Connection.Process_Frame (Exch.Conn, Hdr, Payload, Evt);

      case Evt.Kind is
         when HTTP2.Connection.Event_None
            | HTTP2.Connection.Event_Settings_Received
            | HTTP2.Connection.Event_Settings_Ack
            | HTTP2.Connection.Event_Ping_Received
            | HTTP2.Connection.Event_Ping_Ack
            | HTTP2.Connection.Event_Window_Update_Received =>
            null;

         when HTTP2.Connection.Event_Headers_Received =>
            if Evt.Stream = Exch.Stream then
               if Exch.State = H2_Awaiting_Response then
                  declare
                     Info   : HTTP2.Fields.Validated_Response_Info;
                     Val_St : HTTP2.Types.Protocol_Status;
                  begin
                     HTTP2.Fields.Validate_Response_Headers
                       (Fields     => Evt.Fields,
                        End_Stream => Evt.End_Stream,
                        Stream     => Exch.Stream,
                        Info       => Info,
                        Status     => Val_St);
                     if not HTTP2.Types.Is_OK (Val_St) then
                        Fail_Exchange (Exch, Status_Invalid_Response);
                     elsif Info.Is_Informational then
                        if Exch.Interim_Count >= Max_Interim_Responses then
                           Fail_Exchange (Exch, Status_Too_Many_Interim);
                        else
                           Exch.Interim_Count := Exch.Interim_Count + 1;
                        end if;
                     else
                        Exch.Resp := Empty_Response_Head;
                        Exch.Resp.Status_Code        := Info.Status_Code;
                        Exch.Resp.Has_Content_Length :=
                          Info.Has_Content_Length;
                        Exch.Resp.Content_Length     := Info.Content_Length;

                        for I in 1 .. Evt.Fields.Count loop
                           pragma Loop_Invariant (Exchange_Valid (Exch));
                           pragma Loop_Invariant
                             (Exch.Rx_Len = Exch.Rx_Len'Loop_Entry);
                           pragma Loop_Invariant
                             (Exch.Resp.Headers.Count <=
                                HTTP2.HPACK.Max_Header_Fields);
                           declare
                              Name : constant Octet_Array :=
                                HTTP2.HPACK.Field_Name (Evt.Fields, I);
                              Val  : constant Octet_Array :=
                                HTTP2.HPACK.Field_Value (Evt.Fields, I);
                           begin
                              if Name'Length > 0
                                and then Name (Name'First) /=
                                           Character'Pos (':')
                                and then HTTP2.HPACK.Can_Append
                                           (Exch.Resp.Headers,
                                            Name'Length, Val'Length)
                              then
                                 HTTP2.HPACK.Append_Field
                                   (Exch.Resp.Headers, Name, Val);
                              end if;
                           end;
                        end loop;

                        if Evt.End_Stream then
                           Exch.State := H2_Complete;
                        else
                           Exch.State := H2_Receiving_Body;
                        end if;
                     end if;
                  end;
               elsif Exch.State = H2_Receiving_Body then
                  if Evt.End_Stream then
                     Exch.State := H2_Complete;
                  else
                     Fail_Exchange (Exch, Status_Protocol_Error);
                  end if;
               end if;
            end if;

         when HTTP2.Connection.Event_Data_Received =>
            if Evt.Stream = Exch.Stream then
               declare
                  D_Off : constant Natural := Natural (Evt.Data_Offset);
                  D_Len : constant Natural := Natural (Evt.Data_Length);
               begin
                  if D_Off + D_Len > Payload'Length then
                     Fail_Exchange (Exch, Status_Protocol_Error);
                  elsif D_Len > Body_Buf'Length - Body_Len then
                     Fail_Exchange (Exch, Status_Body_Too_Large);
                  else
                     for I in 0 .. D_Len - 1 loop
                        pragma Loop_Invariant (Body_Len <= Body_Buf'Length);
                        Body_Buf (Body_Buf'First + Body_Len + I) :=
                          Payload (Payload'First + D_Off + I);
                     end loop;
                     Body_Len := Body_Len + D_Len;

                     if Hdr.Length > 0 then
                        HTTP2.Connection.Queue_Window_Update
                          (Conn      => Exch.Conn,
                           Stream    => HTTP2.Types.Connection_Stream_ID,
                           Increment =>
                             HTTP2.Types.Window_Increment (Hdr.Length),
                           Status    => WU_Stat);
                        if not HTTP2.Types.Is_OK (WU_Stat) then
                           Fail_Exchange (Exch, Status_Protocol_Error);
                        elsif not Evt.End_Stream then
                           HTTP2.Connection.Queue_Window_Update
                             (Conn      => Exch.Conn,
                              Stream    => Exch.Stream,
                              Increment =>
                                HTTP2.Types.Window_Increment (Hdr.Length),
                              Status    => WU_Stat);
                           if not HTTP2.Types.Is_OK (WU_Stat) then
                              Fail_Exchange (Exch, Status_Protocol_Error);
                           end if;
                        end if;
                     end if;

                     if Evt.End_Stream then
                        Exch.State := H2_Complete;
                     end if;
                  end if;
               end;
            end if;

         when HTTP2.Connection.Event_RST_Stream_Received =>
            if Evt.Stream = Exch.Stream then
               Fail_Exchange (Exch, Status_Stream_Reset);
            end if;

         when HTTP2.Connection.Event_GoAway_Received =>
            if Evt.Last_Stream < Exch.Stream then
               Fail_Exchange (Exch, Status_GoAway);
            end if;

         when HTTP2.Connection.Event_Push_Promise_Received
            | HTTP2.Connection.Event_Stream_Error
            | HTTP2.Connection.Event_Connection_Error =>
            Fail_Exchange (Exch, Status_Protocol_Error);
      end case;
   end Process_One_Frame;

   procedure Feed_Bytes
     (Exch     : in out HTTP2_Exchange;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Status   : out Client_Status)
   is
      Hdr     : HTTP2.Frames.Frame_Header;
      Frame_N : Natural;
   begin
      if Exch.State = H2_Complete then
         Status := Status_OK;
         return;
      elsif Exch.State = H2_Error then
         Status := Exch.Error_Status;
         return;
      end if;

      if Input'Length > Max_H2_Rx_Buf - Exch.Rx_Len then
         Fail_Exchange (Exch, Status_Buffer_Too_Small);
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      for I in 0 .. Input'Length - 1 loop
         pragma Loop_Invariant (Exchange_Valid (Exch));
         pragma Loop_Invariant (Exch.Rx_Len <= Max_H2_Rx_Buf - Input'Length);
         Exch.Rx_Buf (Exch.Rx_Len + 1 + I) := Input (Input'First + I);
      end loop;
      Exch.Rx_Len := Exch.Rx_Len + Input'Length;

      while Exch.Rx_Len >= HTTP2.Types.Frame_Header_Size
        and then Exch.State /= H2_Complete
        and then Exch.State /= H2_Error
      loop
         pragma Loop_Invariant (Exchange_Valid (Exch));
         pragma Loop_Invariant (Body_Len <= Body_Buf'Length);

         Hdr :=
           HTTP2.Frames.Decode_Header
             (Exch.Rx_Buf (1 .. HTTP2.Types.Frame_Header_Size));

         if Hdr.Length >
              HTTP2.Types.UInt24
                (Max_H2_Rx_Buf - HTTP2.Types.Frame_Header_Size)
         then
            Fail_Exchange (Exch, Status_Protocol_Error);
            exit;
         end if;

         Frame_N := HTTP2.Types.Frame_Header_Size + Natural (Hdr.Length);
         exit when Exch.Rx_Len < Frame_N;

         declare
            Pay_Start : constant Positive := HTTP2.Types.Frame_Header_Size + 1;
            Payload   : constant Octet_Array :=
              Exch.Rx_Buf (Pay_Start .. Frame_N);
         begin
            Process_One_Frame (Exch, Hdr, Payload, Body_Buf, Body_Len);
         end;

         Shift_Rx (Exch.Rx_Buf, Exch.Rx_Len, Frame_N);
      end loop;

      if Exch.State = H2_Complete then
         Status := Status_OK;
      elsif Exch.State = H2_Error then
         Status := Exch.Error_Status;
      else
         Status := Status_Need_More_Data;
      end if;
   end Feed_Bytes;

   procedure Drain_Outbound
     (Exch    : in out HTTP2_Exchange;
      Out_Buf : out Octet_Array;
      Out_Len : out Natural)
   is
   begin
      HTTP2.Connection.Drain_Outbound (Exch.Conn, Out_Buf, Out_Len);
   end Drain_Outbound;

end HTTP_Client.HTTP2_Adapter;
