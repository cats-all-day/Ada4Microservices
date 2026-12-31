package body DNS_Resolver.Codec with
  SPARK_Mode => On
is

   procedure Write_U16
     (Buf    : in out Octet_Array;
      Offset : Natural;
      Value  : Unsigned_16)
   is
   begin
      Buf (Buf'First + Offset)     := Octet (Shift_Right (Value, 8));
      Buf (Buf'First + Offset + 1) := Octet (Value and 16#00FF#);
   end Write_U16;

   procedure Encode_Name
     (Hostname : String;
      Buffer   : out Octet_Array;
      Written  : out Natural;
      Status   : out Decode_Status)
   is
      Eff_Last  : Natural;
      Out_Pos   : Natural := 0;
      Lbl_Start : Natural;
      Lbl_Len   : Natural;
   begin
      Buffer  := [others => 0];
      Written := 0;

      if Hostname'Length = 0 or else Hostname'Length > Max_Hostname_Length then
         Status := Status_Invalid_Hostname;
         return;
      end if;

      if not Is_Valid_Hostname (Hostname) then
         Status := Status_Invalid_Hostname;
         return;
      end if;

      if Hostname (Hostname'Last) = '.' then
         if Hostname'Length = 1 then
            Status := Status_Invalid_Hostname;
            return;
         end if;
         Eff_Last := Hostname'Last - 1;
      else
         Eff_Last := Hostname'Last;
      end if;

      if Eff_Last < Hostname'First then
         Status := Status_Invalid_Hostname;
         return;
      end if;

      --  Exact wire size is (Eff_Last - Hostname'First + 1) + 2
      if (Eff_Last - Hostname'First + 1) > Max_Name_Wire_Length - 2 then
         Status := Status_Invalid_Hostname;
         return;
      end if;

      if Buffer'Length < (Eff_Last - Hostname'First + 1) + 2 then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Lbl_Start := Hostname'First;
      while Lbl_Start <= Eff_Last loop
         pragma Loop_Invariant (Lbl_Start in Hostname'First .. Eff_Last);
         pragma Loop_Invariant (Hostname (Lbl_Start) /= '.');
         pragma Loop_Invariant (Out_Pos = Lbl_Start - Hostname'First);
         pragma Loop_Invariant (Out_Pos <= Max_Name_Wire_Length - 2);
         pragma Loop_Invariant (Out_Pos <= Buffer'Length - 2);
         pragma Loop_Variant (Increases => Lbl_Start);

         Lbl_Len := 0;
         while Lbl_Len <= Eff_Last - Lbl_Start
           and then Hostname (Lbl_Start + Lbl_Len) /= '.'
         loop
            pragma Loop_Invariant (Lbl_Len <= Eff_Last - Lbl_Start);
            pragma Loop_Invariant
              (for all M in Lbl_Start .. Lbl_Start + Lbl_Len =>
                 (if M < Lbl_Start + Lbl_Len then Hostname (M) /= '.'));
            pragma Loop_Variant (Increases => Lbl_Len);
            Lbl_Len := Lbl_Len + 1;
         end loop;

         if Lbl_Len = 0 or else Lbl_Len > Max_Label_Length then
            Written := 0;
            Status  := Status_Invalid_Hostname;
            return;
         end if;

         if Out_Pos + 1 + Lbl_Len >= Buffer'Length
           or else Out_Pos + 1 + Lbl_Len >= Max_Name_Wire_Length
         then
            Written := 0;
            Status  := Status_Buffer_Too_Small;
            return;
         end if;

         Buffer (Buffer'First + Out_Pos) := Octet (Lbl_Len);
         Out_Pos := Out_Pos + 1;

         for K in 0 .. Lbl_Len - 1 loop
            pragma Loop_Invariant
              (Out_Pos + K < Buffer'Length
               and then Out_Pos + K < Max_Name_Wire_Length
               and then Lbl_Start + K <= Eff_Last);
            Buffer (Buffer'First + Out_Pos + K) :=
              Octet (Character'Pos (Hostname (Lbl_Start + K)));
         end loop;

         Out_Pos := Out_Pos + Lbl_Len;

         if Lbl_Len <= Eff_Last - Lbl_Start then
            --  Skip the '.' separator
            if Lbl_Len = Eff_Last - Lbl_Start then
               Written := 0;
               Status  := Status_Invalid_Hostname;
               return;
            end if;
            Lbl_Start := Lbl_Start + Lbl_Len + 1;
         else
            exit;
         end if;
      end loop;

      if Out_Pos < 2 or else Out_Pos >= Buffer'Length
        or else Out_Pos >= Max_Name_Wire_Length
      then
         Written := 0;
         Status  := Status_Invalid_Hostname;
         return;
      end if;

      Buffer (Buffer'First + Out_Pos) := 0;
      Written := Out_Pos + 1;
      Status  := Status_OK;
   end Encode_Name;

   procedure Encode_Query
     (ID                : Unsigned_16;
      Hostname          : String;
      QType             : Query_Type;
      Recursion_Desired : Boolean;
      Buffer            : out Octet_Array;
      Written           : out Natural;
      Status            : out Decode_Status)
   is
      Name_Buf    : Octet_Array (1 .. Max_Name_Wire_Length);
      Name_Len    : Natural;
      Name_Status : Decode_Status;
      Total_Len   : Natural;
      Flags_Hi    : Octet;
   begin
      Buffer  := [others => 0];
      Written := 0;

      Encode_Name (Hostname, Name_Buf, Name_Len, Name_Status);
      if Name_Status /= Status_OK then
         Status := Name_Status;
         return;
      end if;

      Total_Len := Header_Size + Name_Len + 4;
      if Buffer'Length < Total_Len then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      --  Header: ID, Flags (QR=0, OPCODE=0, RD=Recursion_Desired), QDCOUNT=1
      Write_U16 (Buffer, 0, ID);
      Flags_Hi := (if Recursion_Desired then 16#01# else 16#00#);
      Buffer (Buffer'First + 2) := Flags_Hi;
      Buffer (Buffer'First + 3) := 16#00#;
      Write_U16 (Buffer, 4, 1);
      Write_U16 (Buffer, 6, 0);
      Write_U16 (Buffer, 8, 0);
      Write_U16 (Buffer, 10, 0);

      --  QNAME
      for I in 0 .. Name_Len - 1 loop
         pragma Loop_Invariant (Read_U16 (Buffer, 0) = ID);
         pragma Loop_Invariant (Read_U16 (Buffer, 4) = 1);
         pragma Loop_Invariant (Buffer (Buffer'First + 2) = Flags_Hi);
         Buffer (Buffer'First + Header_Size + I) := Name_Buf (1 + I);
      end loop;

      --  QTYPE and QCLASS (IN = 1)
      Write_U16 (Buffer, Header_Size + Name_Len, Query_Type_Code (QType));
      Write_U16 (Buffer, Header_Size + Name_Len + 2, Class_IN);

      Written := Total_Len;
      Status  := Status_OK;
   end Encode_Query;

   procedure Decode_Header
     (Packet : Octet_Array;
      Header : out DNS_Header;
      Status : out Decode_Status)
   is
      B2 : Octet;
      B3 : Octet;
   begin
      Header := Empty_Header;

      if Packet'Length < Header_Size then
         Status := Status_Truncated_Packet;
         return;
      end if;

      B2 := Packet (Packet'First + 2);
      B3 := Packet (Packet'First + 3);

      Header :=
        (ID                  => Read_U16 (Packet, 0),
         Is_Response         => (B2 and 16#80#) /= 0,
         Opcode              => Shift_Right (B2, 3) and 16#0F#,
         Authoritative       => (B2 and 16#04#) /= 0,
         Truncated           => (B2 and 16#02#) /= 0,
         Recursion_Desired   => (B2 and 16#01#) /= 0,
         Recursion_Available => (B3 and 16#80#) /= 0,
         RCode               => B3 and 16#0F#,
         QD_Count            => Read_U16 (Packet, 4),
         AN_Count            => Read_U16 (Packet, 6),
         NS_Count            => Read_U16 (Packet, 8),
         AR_Count            => Read_U16 (Packet, 10));
      Status := Status_OK;
   end Decode_Header;

   procedure Skip_Name
     (Packet       : Octet_Array;
      Start_Offset : Natural;
      Next_Offset  : out Natural;
      Status       : out Decode_Status)
   is
      Cur        : Natural := Start_Offset;
      Jumped     : Boolean := False;
      Return_Pos : Natural := Start_Offset;
      Hops       : Natural := 0;
      Name_Bytes : Natural := 0;
      Steps      : Natural := 0;
      Max_Steps  : constant Natural :=
        Max_Name_Wire_Length + Max_Compression_Hops + 1;
      Tag        : Octet;
      Tag_Type   : Octet;
      Ptr_Low    : Octet;
      Target     : Natural;
      Lbl_Len    : Natural;
   begin
      Next_Offset := Start_Offset;

      if Start_Offset >= Packet'Length then
         Status := Status_Truncated_Packet;
         return;
      end if;

      loop
         pragma Loop_Invariant (Cur <= Packet'Length);
         pragma Loop_Invariant (Hops <= Max_Compression_Hops);
         pragma Loop_Invariant (Name_Bytes <= Max_Name_Wire_Length);
         pragma Loop_Invariant (Steps <= Max_Steps);
         pragma Loop_Invariant
           (if Jumped then
              Return_Pos > Start_Offset and then Return_Pos <= Packet'Length
            else
              Cur >= Start_Offset);
         pragma Loop_Variant (Increases => Steps);

         if Steps = Max_Steps then
            Status := Status_Compression_Loop;
            return;
         end if;
         Steps := Steps + 1;

         if Cur >= Packet'Length then
            Status := Status_Truncated_Packet;
            return;
         end if;

         Tag      := Packet (Packet'First + Cur);
         Tag_Type := Tag and 16#C0#;

         if Tag = 0 then
            --  Root null label
            if Name_Bytes >= Max_Name_Wire_Length then
               Status := Status_Invalid_Label;
               return;
            end if;
            if not Jumped then
               Return_Pos := Cur + 1;
            end if;
            Next_Offset := Return_Pos;
            Status      := Status_OK;
            return;

         elsif Tag_Type = 16#C0# then
            --  Compression pointer (2 octets: 11xxxxxx xxxxxxxx)
            if Cur > Packet'Length - 2 then
               Status := Status_Truncated_Packet;
               return;
            end if;

            if Hops >= Max_Compression_Hops then
               Status := Status_Compression_Loop;
               return;
            end if;

            Ptr_Low := Packet (Packet'First + Cur + 1);
            Target  :=
              Natural (Shift_Left (Unsigned_16 (Tag and 16#3F#), 8)
                       or Unsigned_16 (Ptr_Low));

            --  Reject out-of-bounds pointers and direct self-loops
            if Target >= Packet'Length or else Target = Cur then
               Status := Status_Compression_Loop;
               return;
            end if;

            if not Jumped then
               Return_Pos := Cur + 2;
               Jumped     := True;
            end if;

            Hops := Hops + 1;
            Cur  := Target;

         elsif Tag_Type = 16#00# then
            --  Standard label of length 1..63
            Lbl_Len := Natural (Tag);
            if Lbl_Len = 0 or else Lbl_Len > Max_Label_Length then
               Status := Status_Invalid_Label;
               return;
            end if;

            if Cur > Packet'Length - (1 + Lbl_Len) then
               Status := Status_Truncated_Packet;
               return;
            end if;

            if Name_Bytes > Max_Name_Wire_Length - (1 + Lbl_Len) then
               Status := Status_Invalid_Label;
               return;
            end if;

            Name_Bytes := Name_Bytes + 1 + Lbl_Len;
            Cur        := Cur + 1 + Lbl_Len;

         else
            --  Reserved label tag bits (01 or 10)
            Status := Status_Invalid_Label;
            return;
         end if;
      end loop;
   end Skip_Name;

   procedure Decode_Response
     (Packet      : Octet_Array;
      Expected_ID : Unsigned_16;
      Check_ID    : Boolean;
      Response    : out Decoded_Response;
      Status      : out Decode_Status)
   is
      Hdr        : DNS_Header;
      Hdr_Status : Decode_Status;
      Offset     : Natural := Header_Size;
      Next_Off   : Natural;
      Skip_Stat  : Decode_Status;
      RR_Type    : Unsigned_16;
      RR_Class   : Unsigned_16;
      RR_TTL     : Unsigned_32;
      RD_Len     : Unsigned_16;
      RD_Len_Nat : Natural;
      Rec        : Answer_Record;
   begin
      Response := Empty_Response;

      Decode_Header (Packet, Hdr, Hdr_Status);
      if Hdr_Status /= Status_OK then
         Status := Hdr_Status;
         return;
      end if;

      if not Hdr.Is_Response then
         Status := Status_Not_Response;
         return;
      end if;

      if Check_ID and then Hdr.ID /= Expected_ID then
         Status := Status_ID_Mismatch;
         return;
      end if;

      Response.Header := Hdr;

      --  Skip Question section (QDCOUNT entries)
      if Hdr.QD_Count > 0 then
         for Q in Unsigned_16 range 1 .. Hdr.QD_Count loop
            pragma Loop_Invariant (Offset <= Packet'Length);
            pragma Loop_Invariant (Response.Header = Hdr);
            pragma Loop_Invariant (Response.Answer_Count = 0);
            pragma Loop_Invariant (not Response.Has_Min_TTL);

            Skip_Name (Packet, Offset, Next_Off, Skip_Stat);
            if Skip_Stat /= Status_OK then
               if Hdr.Truncated and then Skip_Stat = Status_Truncated_Packet
               then
                  Status := Status_OK;
                  return;
               end if;
               Response := Empty_Response;
               Status   := Skip_Stat;
               return;
            end if;

            if Next_Off > Packet'Length - 4 then
               if Hdr.Truncated then
                  Status := Status_OK;
                  return;
               end if;
               Response := Empty_Response;
               Status   := Status_Truncated_Packet;
               return;
            end if;

            Offset := Next_Off + 4;
         end loop;
      end if;

      --  Parse Answer section (ANCOUNT entries)
      if Hdr.AN_Count > 0 then
         for A in Unsigned_16 range 1 .. Hdr.AN_Count loop
            pragma Loop_Invariant (Offset <= Packet'Length);
            pragma Loop_Invariant (Response.Header = Hdr);
            pragma Loop_Invariant
              ((Response.Answer_Count > 0) = Response.Has_Min_TTL);

            Skip_Name (Packet, Offset, Next_Off, Skip_Stat);
            if Skip_Stat /= Status_OK then
               if Hdr.Truncated and then Skip_Stat = Status_Truncated_Packet
               then
                  Status := Status_OK;
                  return;
               end if;
               Response := Empty_Response;
               Status   := Skip_Stat;
               return;
            end if;

            --  Need 10 bytes for TYPE (2) + CLASS (2) + TTL (4) + RDLENGTH (2)
            if Next_Off > Packet'Length - 10 then
               if Hdr.Truncated then
                  Status := Status_OK;
                  return;
               end if;
               Response := Empty_Response;
               Status   := Status_Truncated_Packet;
               return;
            end if;

            RR_Type    := Read_U16 (Packet, Next_Off);
            RR_Class   := Read_U16 (Packet, Next_Off + 2);
            RR_TTL     := Read_U32 (Packet, Next_Off + 4);
            RD_Len     := Read_U16 (Packet, Next_Off + 8);
            RD_Len_Nat := Natural (RD_Len);
            Offset     := Next_Off + 10;

            if RD_Len_Nat > Packet'Length - Offset then
               if Hdr.Truncated then
                  Status := Status_OK;
                  return;
               end if;
               Response := Empty_Response;
               Status   := Status_Truncated_Packet;
               return;
            end if;

            if RR_Class = Class_IN and then RR_Type = Type_A then
               if RD_Len_Nat /= 4 then
                  Response := Empty_Response;
                  Status   := Status_Invalid_RData;
                  return;
               end if;

               if Response.Answer_Count < Max_Answers then
                  Rec :=
                    (Kind => Addr_IPv4,
                     TTL  => RR_TTL,
                     IPv4 =>
                       [1 => Packet (Packet'First + Offset),
                        2 => Packet (Packet'First + Offset + 1),
                        3 => Packet (Packet'First + Offset + 2),
                        4 => Packet (Packet'First + Offset + 3)],
                     IPv6 => Zero_IPv6);
                  Response.Answer_Count := Response.Answer_Count + 1;
                  Response.Answers (Response.Answer_Count) := Rec;
                  if not Response.Has_Min_TTL
                    or else RR_TTL < Response.Min_TTL
                  then
                     Response.Min_TTL     := RR_TTL;
                     Response.Has_Min_TTL := True;
                  end if;
               else
                  Response.Answers_Overflowed := True;
               end if;

            elsif RR_Class = Class_IN and then RR_Type = Type_AAAA then
               if RD_Len_Nat /= 16 then
                  Response := Empty_Response;
                  Status   := Status_Invalid_RData;
                  return;
               end if;

               if Response.Answer_Count < Max_Answers then
                  Rec := Empty_Answer;
                  Rec.Kind := Addr_IPv6;
                  Rec.TTL  := RR_TTL;
                  for K in 1 .. 16 loop
                     Rec.IPv6 (K) :=
                       Packet (Packet'First + Offset + (K - 1));
                  end loop;
                  Response.Answer_Count := Response.Answer_Count + 1;
                  Response.Answers (Response.Answer_Count) := Rec;
                  if not Response.Has_Min_TTL
                    or else RR_TTL < Response.Min_TTL
                  then
                     Response.Min_TTL     := RR_TTL;
                     Response.Has_Min_TTL := True;
                  end if;
               else
                  Response.Answers_Overflowed := True;
               end if;
            end if;

            Offset := Offset + RD_Len_Nat;
         end loop;
      end if;

      Status := Status_OK;
   end Decode_Response;

end DNS_Resolver.Codec;
