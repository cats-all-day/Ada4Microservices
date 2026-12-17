package body HTTP2.TLS
  with SPARK_Mode => On
is
   function Is_Prohibited_TLS_1_2_Cipher
     (Suite : TLS_Cipher_Suite_ID) return Boolean
   is
   begin
      case Suite is
         --  All non-ephemeral RSA/DH/PSK/SRP/KRB5/NULL/RC4/DES/CBC suites
         --  (RFC 9113 Appendix A, 0x0000 .. 0x00BD excluding DHE GCM/CCM)
         when 16#0000# .. 16#009D# =>
            return True;
         when 16#00A0# .. 16#00A1# =>
            return True;
         when 16#00A4# .. 16#00A5# =>
            return True;
         when 16#00A8# .. 16#00BD# =>
            return True;
         when 16#00C0# .. 16#00C5# =>
            return True;
         when 16#00FF# =>
            return True;
         --  ECC CBC/NULL/RC4/DES/non-ephemeral ECDH & Camellia/ARIA CBC
         when 16#C001# .. 16#C02A# =>
            return True;
         when 16#C02D# .. 16#C02E# =>
            return True;
         when 16#C031# .. 16#C09D# =>
            return True;
         when 16#C0A0# .. 16#C0A1# =>
            return True;
         when 16#C0A4# .. 16#C0AB# =>
            return True;
         when others =>
            return False;
      end case;
   end Is_Prohibited_TLS_1_2_Cipher;

   function Validate_TLS_Handshake
     (Params : TLS_Handshake_Info) return Protocol_Status
   is
   begin
      --  RFC 9113 Section 3.2: "h2c" MUST NOT be sent or selected over TLS.
      if Params.ALPN = ALPN_H2C then
         return Make_Connection_Error (Err_Protocol_Error);
      elsif Params.ALPN /= ALPN_H2 then
         return Make_Connection_Error (Err_Inadequate_Security);
      end if;

      --  RFC 9113 Section 9.2: Minimum TLS 1.2 required.
      if Params.Version < TLS_1_2 then
         return Make_Connection_Error (Err_Inadequate_Security);
      end if;

      if Params.Version = TLS_1_2 then
         --  Section 9.2.1: Compression & post-preface renegotiation disabled.
         if Params.Compression_Enabled then
            return Make_Connection_Error (Err_Inadequate_Security);
         end if;
         if Params.Renegotiation_After_Start then
            return Make_Connection_Error (Err_Protocol_Error);
         end if;

         --  Section 9.2.1: Minimum ephemeral key sizes (2048 DHE / 224 ECDHE).
         if Params.Key_Exchange = KEX_DHE
           and then (Params.Key_Exchange_Bits < 2_048
                     or else Params.Key_Exchange_Bits > 4_096)
         then
            return Make_Connection_Error (Err_Inadequate_Security);
         elsif Params.Key_Exchange = KEX_ECDHE
           and then Params.Key_Exchange_Bits < 224
         then
            return Make_Connection_Error (Err_Inadequate_Security);
         end if;

         --  Section 9.2.2 & Appendix A: Prohibited TLS 1.2 cipher suites.
         if Is_Prohibited_TLS_1_2_Cipher (Params.Cipher_Suite) then
            return Make_Connection_Error (Err_Inadequate_Security);
         end if;
      else
         --  Section 9.2.3: TLS 1.3 post-handshake CertificateRequest banned.
         if Params.Role = Client and then Params.Post_Handshake_Cert_Req then
            return Make_Connection_Error (Err_Protocol_Error);
         end if;
      end if;

      return Status_OK;
   end Validate_TLS_Handshake;

end HTTP2.TLS;
