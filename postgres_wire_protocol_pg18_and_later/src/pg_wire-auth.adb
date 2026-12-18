--  Implementation of pure Ada/SPARK PostgreSQL authentication protocols.

with PG_Wire.Backend; use PG_Wire.Backend;

package body PG_Wire.Auth
  with SPARK_Mode => On
is
   GS2_N   : constant Octet_Array (1 .. 3) :=
     [Character'Pos ('n'), Character'Pos (','), Character'Pos (',')];
   GS2_Y   : constant Octet_Array (1 .. 3) :=
     [Character'Pos ('y'), Character'Pos (','), Character'Pos (',')];
   GS2_CB  : constant Octet_Array (1 .. 24) :=
     [Character'Pos ('p'), Character'Pos ('='), Character'Pos ('t'),
      Character'Pos ('l'), Character'Pos ('s'), Character'Pos ('-'),
      Character'Pos ('s'), Character'Pos ('e'), Character'Pos ('r'),
      Character'Pos ('v'), Character'Pos ('e'), Character'Pos ('r'),
      Character'Pos ('-'), Character'Pos ('e'), Character'Pos ('n'),
      Character'Pos ('d'), Character'Pos ('-'), Character'Pos ('p'),
      Character'Pos ('o'), Character'Pos ('i'), Character'Pos ('n'),
      Character'Pos ('t'), Character'Pos (','), Character'Pos (',')];

   function Is_Valid_SCRAM_Nonce (Nonce : Octet_Array) return Boolean
     with Post =>
       (if Is_Valid_SCRAM_Nonce'Result then
          Nonce'Length > 0 and then Nonce'Length <= Max_SCRAM_Nonce_Len);

   function Is_Valid_Bearertoken (Tok : Octet_Array) return Boolean
     with Post => (if Is_Valid_Bearertoken'Result then Tok'Length > 0);

   procedure Append_Slice
     (Src    : Octet_Array;
      Output : in out Octet_Array;
      Pos    : in out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Pos >= Output'First
                  and then Pos <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               Pos = Pos'Old + Src'Length
               and then Pos <= Output'Last + 1);

   procedure Append_Escaped_Username
     (Username : Octet_Array;
      Output   : in out Octet_Array;
      Pos      : in out Cursor_Index;
      Status   : out Wire_Status)
     with Pre  => Pos >= Output'First
                  and then Pos <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               Pos >= Pos'Old and then Pos <= Output'Last + 1);

   function Is_Valid_SCRAM_Nonce (Nonce : Octet_Array) return Boolean is
   begin
      if Nonce'Length = 0 or else Nonce'Length > Max_SCRAM_Nonce_Len then
         return False;
      end if;

      for I in Nonce'Range loop
         declare
            B : constant Octet := Nonce (I);
         begin
            --  RFC 5802 printable = %x21-2B / %x2D-7E (excludes comma 0x2C).
            if B < 16#21# or else B > 16#7E# or else B = 16#2C# then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_SCRAM_Nonce;

   function Is_Valid_Bearertoken (Tok : Octet_Array) return Boolean is
   begin
      if Tok'Length = 0 then
         return False;
      end if;

      for I in Tok'Range loop
         declare
            B : constant Octet := Tok (I);
         begin
            if B = 0 or else B = 1 or else B = 10 or else B = 13 then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Is_Valid_Bearertoken;

   procedure Append_Slice
     (Src    : Octet_Array;
      Output : in out Octet_Array;
      Pos    : in out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Src'Length = 0 then
         Status := Status_OK;
         return;
      end if;

      if Pos > Output'Last or else Output'Last - Pos < Src'Length - 1 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      for I in 0 .. Src'Length - 1 loop
         Output (Pos + I) := Src (Src'First + I);
      end loop;
      Pos    := Pos + Src'Length;
      Status := Status_OK;
   end Append_Slice;

   procedure Append_Escaped_Username
     (Username : Octet_Array;
      Output   : in out Octet_Array;
      Pos      : in out Cursor_Index;
      Status   : out Wire_Status)
   is
      B : Octet;
   begin
      for I in Username'Range loop
         pragma Loop_Invariant
           (Pos >= Pos'Loop_Entry and then Pos <= Output'Last + 1);
         B := Username (I);
         if B = 0 then
            Status := Make_Error (Embedded_Null_Byte);
            return;
         elsif B = Character'Pos (',') then
            Append_Slice (From_String ("=2C"), Output, Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif B = Character'Pos ('=') then
            Append_Slice (From_String ("=3D"), Output, Pos, Status);
            if not Is_OK (Status) then
               return;
            end if;
         else
            if Pos > Output'Last then
               Status := Make_Error (Buffer_Too_Small);
               return;
            end if;
            Output (Pos) := B;
            Pos          := Pos + 1;
         end if;
      end loop;
      Status := Status_OK;
   end Append_Escaped_Username;

   function Mechanism_Name (Mech : SASL_Mechanism) return Octet_Array is
   begin
      case Mech is
         when Mech_SCRAM_SHA_256 =>
            return From_String ("SCRAM-SHA-256");
         when Mech_SCRAM_SHA_256_PLUS =>
            return From_String ("SCRAM-SHA-256-PLUS");
         when Mech_OAUTHBEARER =>
            return From_String ("OAUTHBEARER");
         when Mech_None =>
            return From_String ("");
      end case;
   end Mechanism_Name;

   function Select_SASL_Mechanism
     (Payload               : Octet_Array;
      Mechs_Offset          : Cursor_Index;
      Allow_Channel_Binding : Boolean;
      Allow_OAUTHBEARER     : Boolean) return SASL_Mechanism
   is
      Cur      : Cursor_Index := Mechs_Offset;
      Mech_S   : Byte_Span;
      Has_More : Boolean;
      Status   : Wire_Status;
      Best     : SASL_Mechanism := Mech_None;
      Name_Plus  : constant Octet_Array :=
        From_String ("SCRAM-SHA-256-PLUS");
      Name_Scram : constant Octet_Array := From_String ("SCRAM-SHA-256");
      Name_OAuth : constant Octet_Array := From_String ("OAUTHBEARER");
   begin
      if Payload'Length = 0 or else Mechs_Offset > Payload'Last then
         return Mech_None;
      end if;

      loop
         pragma Loop_Invariant
           (Cur >= Payload'First and then Cur <= Payload'Last + 1);
         pragma Loop_Variant (Increases => Cur);
         Next_SASL_Mechanism (Payload, Cur, Mech_S, Has_More, Status);
         exit when not Is_OK (Status) or else not Has_More;

         if Allow_Channel_Binding
           and then Span_Equals (Payload, Mech_S, Name_Plus)
         then
            return Mech_SCRAM_SHA_256_PLUS;
         elsif Span_Equals (Payload, Mech_S, Name_Scram) then
            Best := Mech_SCRAM_SHA_256;
         elsif Allow_OAUTHBEARER
           and then Best = Mech_None
           and then Span_Equals (Payload, Mech_S, Name_OAuth)
         then
            Best := Mech_OAUTHBEARER;
         end if;
      end loop;

      return Best;
   end Select_SASL_Mechanism;

   procedure SCRAM_Client_First
     (State     : out SCRAM_Client_State;
      CB_Mode   : Channel_Binding_Mode;
      Raw_Nonce : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
   is
      Enc_Buf : Octet_Array (1 .. Max_SCRAM_Nonce_Len) := [others => 0];
      Enc_Len : Byte_Count;
   begin
      State := (others => <>);
      Last  := 0;

      if Raw_Nonce'Length < 12 or else Raw_Nonce'Length > 64 then
         Status := Make_Error (SCRAM_Invalid_Nonce);
         return;
      end if;

      Base64_Encode (Raw_Nonce, Enc_Buf, Enc_Len, Status);
      if not Is_OK (Status) or else Enc_Len = 0 then
         Status := Make_Error (SCRAM_Invalid_Nonce);
         return;
      end if;

      SCRAM_Client_First_With_Encoded_Nonce
        (State, CB_Mode, From_String (""),
         Enc_Buf (1 .. Enc_Len), Output, Last, Status);
   end SCRAM_Client_First;

   procedure SCRAM_Client_First_With_Encoded_Nonce
     (State         : out SCRAM_Client_State;
      CB_Mode       : Channel_Binding_Mode;
      Username      : Octet_Array;
      Encoded_Nonce : Octet_Array;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Wire_Status)
   is
      Bare_Buf : Octet_Array (1 .. Max_SCRAM_First_Bare_Len) := [others => 0];
      Bare_Pos : Cursor_Index := 1;
      Bare_Len : Byte_Count;
      Out_Pos  : Cursor_Index;
   begin
      State := (others => <>);
      Last  := 0;

      if not Is_Valid_SCRAM_Nonce (Encoded_Nonce) then
         Status := Make_Error (SCRAM_Invalid_Nonce);
         return;
      end if;

      Append_Slice (From_String ("n="), Bare_Buf, Bare_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Append_Escaped_Username (Username, Bare_Buf, Bare_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Append_Slice (From_String (",r="), Bare_Buf, Bare_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Append_Slice (Encoded_Nonce, Bare_Buf, Bare_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Bare_Len := Bare_Pos - 1;
      if Bare_Len = 0 or else Output'Length = 0 then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Out_Pos := Output'First;
      case CB_Mode is
         when CB_None =>
            Append_Slice (GS2_N, Output, Out_Pos, Status);
         when CB_Supported_Not_Used =>
            Append_Slice (GS2_Y, Output, Out_Pos, Status);
         when CB_TLS_Server_End_Point =>
            Append_Slice (GS2_CB, Output, Out_Pos, Status);
      end case;
      if not Is_OK (Status) then
         return;
      end if;

      Append_Slice (Bare_Buf (1 .. Bare_Len), Output, Out_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      State.Phase            := SCRAM_First_Sent;
      State.CB_Mode          := CB_Mode;
      State.Client_Nonce_Len := Encoded_Nonce'Length;
      for I in 1 .. Encoded_Nonce'Length loop
         State.Client_Nonce (I) :=
           Encoded_Nonce (Encoded_Nonce'First + I - 1);
      end loop;
      State.First_Bare_Len := Bare_Len;
      for I in 1 .. Bare_Len loop
         State.First_Bare (I) := Bare_Buf (I);
      end loop;

      Last   := Out_Pos - Output'First;
      Status := Status_OK;
   end SCRAM_Client_First_With_Encoded_Nonce;

   procedure SCRAM_Process_Server_First
     (State                : in out SCRAM_Client_State;
      Server_First         : Octet_Array;
      Password             : Octet_Array;
      Channel_Binding_Data : Octet_Array;
      Output               : in out Octet_Array;
      Last                 : out Byte_Count;
      Status               : out Wire_Status)
   is
      Empty_S : constant Byte_Span := (First => 1, Length => 0);

      Has_R      : Boolean   := False;
      R_Span     : Byte_Span := Empty_S;
      Has_S      : Boolean   := False;
      S_Span     : Byte_Span := Empty_S;
      Has_I      : Boolean   := False;
      Iter_Val   : PBKDF2_Iterations := 1;

      Pos        : Cursor_Index;
      End_Tok    : Cursor_Index;
      Attr_Key   : Octet;
      Val_First  : Cursor_Index;
      Val_Len    : Byte_Count;

      Salt_Buf   : Octet_Array (1 .. 256) := [others => 0];
      Salt_Len   : Byte_Count;

      GS2_CB_Raw : Octet_Array (1 .. 24 + Max_Channel_Binding_Len) :=
        [others => 0];
      GS2_CB_Len : Byte_Count;
      GS2_Pos    : Cursor_Index := 1;
      C_B64      : Octet_Array (1 .. 400) := [others => 0];
      C_B64_Len  : Byte_Count;

      Final_Pre  : Octet_Array (1 .. 768) := [others => 0];
      Final_Pos  : Cursor_Index := 1;
      Final_Len  : Byte_Count;

      Salted_Pw  : SHA256_Digest;
      Client_Key : SHA256_Digest;
      Stored_Key : SHA256_Digest;
      Client_Sig : SHA256_Digest;
      Client_Prf : SHA256_Digest;
      Server_Key : SHA256_Digest;
      Prf_B64    : Octet_Array (1 .. 44) := [others => 0];
      Prf_Len    : Byte_Count;

      Out_Pos    : Cursor_Index;
      Comma_Arr  : constant Octet_Array (1 .. 1) := [Character'Pos (',')];
   begin
      Last := 0;

      if Server_First'Length = 0 then
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      if State.CB_Mode = CB_TLS_Server_End_Point
        and then (Channel_Binding_Data'Length = 0
                  or else Channel_Binding_Data'Length >
                          Max_Channel_Binding_Len)
      then
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      Pos := Server_First'First;
      while Pos <= Server_First'Last loop
         pragma Loop_Invariant
           (Pos >= Server_First'First and then Pos <= Server_First'Last
            and then Span_In_Bounds (R_Span, Server_First)
            and then Span_In_Bounds (S_Span, Server_First));

         if Server_First'Last - Pos < 2 then
            Status := Make_Error (Malformed_Payload);
            return;
         end if;

         Attr_Key := Server_First (Pos);
         if Server_First (Pos + 1) /= Character'Pos ('=') then
            Status := Make_Error
              (Malformed_Payload, Pos - Server_First'First);
            return;
         end if;

         Val_First := Pos + 2;
         End_Tok   := Val_First;
         while End_Tok <= Server_First'Last
           and then Server_First (End_Tok) /= Character'Pos (',')
         loop
            pragma Loop_Invariant
              (End_Tok >= Val_First and then End_Tok <= Server_First'Last);
            End_Tok := End_Tok + 1;
         end loop;

         Val_Len := End_Tok - Val_First;
         if Val_Len = 0 then
            Status := Make_Error
              (Malformed_Payload, Pos - Server_First'First);
            return;
         end if;

         if Attr_Key = Character'Pos ('m') then
            --  RFC 5802: mandatory extension not supported by client.
            Status := Make_Error
              (Malformed_Payload, Pos - Server_First'First);
            return;
         elsif Attr_Key = Character'Pos ('r') then
            if Has_R then
               Status := Make_Error (Malformed_Payload);
               return;
            end if;
            Has_R  := True;
            R_Span := (First => Val_First, Length => Val_Len);
         elsif Attr_Key = Character'Pos ('s') then
            if Has_S then
               Status := Make_Error (Malformed_Payload);
               return;
            end if;
            Has_S  := True;
            S_Span := (First => Val_First, Length => Val_Len);
         elsif Attr_Key = Character'Pos ('i') then
            if Has_I then
               Status := Make_Error (SCRAM_Invalid_Iterations);
               return;
            end if;
            declare
               Acc : Natural := 0;
               B   : Octet;
            begin
               for K in Val_First .. End_Tok - 1 loop
                  B := Server_First (K);
                  if B < 16#30# or else B > 16#39# then
                     Status := Make_Error (SCRAM_Invalid_Iterations);
                     return;
                  end if;
                  if Acc > (Max_PBKDF2_Iterations - Natural (B - 16#30#)) / 10
                  then
                     Status := Make_Error (SCRAM_Invalid_Iterations);
                     return;
                  end if;
                  Acc := Acc * 10 + Natural (B - 16#30#);
               end loop;
               if Acc = 0 then
                  Status := Make_Error (SCRAM_Invalid_Iterations);
                  return;
               end if;
               Iter_Val := Acc;
               Has_I    := True;
            end;
         end if;

         if End_Tok <= Server_First'Last then
            if End_Tok = Server_First'Last then
               Status := Make_Error (Malformed_Payload);
               return;
            end if;
            Pos := End_Tok + 1;
         else
            Pos := End_Tok;
         end if;
      end loop;

      if not Has_R or else not Has_S or else not Has_I then
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      if R_Span.Length <= State.Client_Nonce_Len
        or else R_Span.Length > 256
        or else not Span_Starts_With
                      (Server_First, R_Span,
                       State.Client_Nonce (1 .. State.Client_Nonce_Len))
      then
         Status := Make_Error (SCRAM_Invalid_Nonce);
         return;
      end if;

      for K in R_Span.First .. R_Span.First + R_Span.Length - 1 loop
         declare
            B : constant Octet := Server_First (K);
         begin
            if B < 16#21# or else B > 16#7E# or else B = 16#2C# then
               Status := Make_Error (SCRAM_Invalid_Nonce);
               return;
            end if;
         end;
      end loop;

      if S_Span.Length > 344 then
         Status := Make_Error (SCRAM_Invalid_Salt);
         return;
      end if;

      Base64_Decode
        (Server_First (S_Span.First .. S_Span.First + S_Span.Length - 1),
         Salt_Buf, Salt_Len, Status);
      if not Is_OK (Status) or else Salt_Len = 0 then
         Status := Make_Error (SCRAM_Invalid_Salt);
         return;
      end if;

      case State.CB_Mode is
         when CB_None =>
            Append_Slice (GS2_N, GS2_CB_Raw, GS2_Pos, Status);
         when CB_Supported_Not_Used =>
            Append_Slice (GS2_Y, GS2_CB_Raw, GS2_Pos, Status);
         when CB_TLS_Server_End_Point =>
            Append_Slice (GS2_CB, GS2_CB_Raw, GS2_Pos, Status);
            if Is_OK (Status) then
               Append_Slice
                 (Channel_Binding_Data, GS2_CB_Raw, GS2_Pos, Status);
            end if;
      end case;
      if not Is_OK (Status) then
         return;
      end if;
      GS2_CB_Len := GS2_Pos - 1;

      Base64_Encode
        (GS2_CB_Raw (1 .. GS2_CB_Len), C_B64, C_B64_Len, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Append_Slice (From_String ("c="), Final_Pre, Final_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Append_Slice (C_B64 (1 .. C_B64_Len), Final_Pre, Final_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Append_Slice (From_String (",r="), Final_Pre, Final_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Append_Slice
        (Server_First (R_Span.First .. R_Span.First + R_Span.Length - 1),
         Final_Pre, Final_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Final_Len := Final_Pos - 1;

      Salted_Pw  := PBKDF2_HMAC_SHA256
        (Password, Salt_Buf (1 .. Salt_Len), Iter_Val);
      Client_Key := HMAC_SHA256 (Salted_Pw, From_String ("Client Key"));
      Stored_Key := SHA256 (Client_Key);
      Client_Sig := HMAC_SHA256_5
        (Stored_Key,
         State.First_Bare (1 .. State.First_Bare_Len),
         Comma_Arr,
         Server_First,
         Comma_Arr,
         Final_Pre (1 .. Final_Len));

      for K in 1 .. 32 loop
         Client_Prf (K) := Client_Key (K) xor Client_Sig (K);
      end loop;

      Server_Key := HMAC_SHA256 (Salted_Pw, From_String ("Server Key"));
      State.Expected_Server_Sig := HMAC_SHA256_5
        (Server_Key,
         State.First_Bare (1 .. State.First_Bare_Len),
         Comma_Arr,
         Server_First,
         Comma_Arr,
         Final_Pre (1 .. Final_Len));

      Base64_Encode (Client_Prf, Prf_B64, Prf_Len, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Output'Length < Final_Len + 3 + Prf_Len then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Out_Pos := Output'First;
      Append_Slice (Final_Pre (1 .. Final_Len), Output, Out_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Append_Slice (From_String (",p="), Output, Out_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Append_Slice (Prf_B64 (1 .. Prf_Len), Output, Out_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;

      State.Phase := SCRAM_Final_Sent;
      Last        := Out_Pos - Output'First;
      Status      := Status_OK;
   end SCRAM_Process_Server_First;

   procedure SCRAM_Verify_Server_Final
     (State        : in out SCRAM_Client_State;
      Server_Final : Octet_Array;
      Status       : out Wire_Status)
   is
      V_Pfx   : constant Octet_Array (1 .. 2) := From_String ("v=");
      E_Pfx   : constant Octet_Array (1 .. 2) := From_String ("e=");
      Dec_Buf : Octet_Array (1 .. 64) := [others => 0];
      Dec_Len : Byte_Count;
   begin
      if Server_Final'Length < 2 then
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (Malformed_Payload);
         return;
      end if;

      if Server_Final (Server_Final'First) = E_Pfx (1)
        and then Server_Final (Server_Final'First + 1) = E_Pfx (2)
      then
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (SCRAM_Auth_Failed);
         return;
      end if;

      if Server_Final (Server_Final'First) /= V_Pfx (1)
        or else Server_Final (Server_Final'First + 1) /= V_Pfx (2)
      then
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (Malformed_Payload);
         return;
      end if;

      if Server_Final'Length - 2 > 88 then
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (Invalid_Base64);
         return;
      end if;

      Base64_Decode
        (Server_Final (Server_Final'First + 2 .. Server_Final'Last),
         Dec_Buf, Dec_Len, Status);
      if not Is_OK (Status) or else Dec_Len /= 32 then
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (SCRAM_Auth_Failed);
         return;
      end if;

      if Constant_Time_Equal
           (Dec_Buf (1 .. 32), State.Expected_Server_Sig)
      then
         State.Phase := SCRAM_Verified;
         Status      := Status_OK;
      else
         State.Phase := SCRAM_Failed;
         Status      := Make_Error (SCRAM_Auth_Failed);
      end if;
   end SCRAM_Verify_Server_Final;

   procedure Encode_OAUTHBEARER_Initial
     (Bearer_Token : Octet_Array;
      Has_Token    : Boolean;
      Output       : in out Octet_Array;
      Last         : out Byte_Count;
      Status       : out Wire_Status)
   is
      Auth_Pfx : constant Octet_Array := From_String ("auth=Bearer ");
      Out_Pos  : Cursor_Index;
   begin
      Last := 0;

      if Has_Token and then not Is_Valid_Bearertoken (Bearer_Token) then
         Status := Make_Error (Invalid_Token);
         return;
      end if;

      if not Has_Token then
         if Output'Length < 5 then
            Status := Make_Error (Buffer_Too_Small);
            return;
         end if;
         Out_Pos := Output'First;
         Append_Slice (GS2_N, Output, Out_Pos, Status);
         if not Is_OK (Status) then
            return;
         end if;
         Output (Out_Pos)     := 16#01#;
         Output (Out_Pos + 1) := 16#01#;
         Last   := 5;
         Status := Status_OK;
         return;
      end if;

      if Bearer_Token'Length > Max_Buffer_Length - (5 + Auth_Pfx'Length) then
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 5 + Auth_Pfx'Length + Bearer_Token'Length then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Out_Pos := Output'First;
      Append_Slice (GS2_N, Output, Out_Pos, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Out_Pos > Output'Last then
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;
      Output (Out_Pos) := 16#01#;
      Out_Pos := Out_Pos + 1;

      Append_Slice (Auth_Pfx, Output, Out_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;

      Append_Slice (Bearer_Token, Output, Out_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;

      if Out_Pos > Output'Last or else Output'Last - Out_Pos < 1 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;
      Output (Out_Pos)     := 16#01#;
      Output (Out_Pos + 1) := 16#01#;
      Last   := Out_Pos + 2 - Output'First;
      Status := Status_OK;
   end Encode_OAUTHBEARER_Initial;

   procedure Compute_MD5_Password
     (User     : Octet_Array;
      Password : Octet_Array;
      Salt     : Octet_Array;
      Output   : out Octet_Array)
   is
      Ctx     : MD5_Context;
      D1      : MD5_Digest;
      Hex1    : Octet_Array (1 .. 32) := [others => 0];
      D2      : MD5_Digest;
      Hex2    : Octet_Array (1 .. 32) := [others => 0];
      Len     : Byte_Count;
      St      : Wire_Status;
      Pfx     : constant Octet_Array (1 .. 3) := From_String ("md5");
   begin
      Output := [others => 0];

      MD5_Init (Ctx);
      MD5_Update (Ctx, Password);
      MD5_Update (Ctx, User);
      MD5_Final (Ctx, D1);
      To_Hex_Lower (D1, Hex1, Len, St);
      if not Is_OK (St) or else Len /= 32 then
         return;
      end if;

      MD5_Init (Ctx);
      MD5_Update (Ctx, Hex1);
      MD5_Update (Ctx, Salt);
      MD5_Final (Ctx, D2);
      To_Hex_Lower (D2, Hex2, Len, St);

      if Is_OK (St) and then Len = 32 then
         for I in 0 .. 2 loop
            Output (Output'First + I) := Pfx (1 + I);
         end loop;
         for I in 0 .. 31 loop
            Output (Output'First + 3 + I) := Hex2 (1 + I);
         end loop;
      end if;
   end Compute_MD5_Password;

end PG_Wire.Auth;
