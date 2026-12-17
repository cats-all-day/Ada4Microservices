--  RFC 9113 Sections 3.1, 3.2, 9.2 & Appendix A: TLS version, ALPN,
--  key-exchange, and prohibited TLS 1.2 cipher-suite validation.

with HTTP2.Types; use HTTP2.Types;

package HTTP2.TLS
  with Pure, SPARK_Mode => On
is

   type TLS_Version is (TLS_1_0, TLS_1_1, TLS_1_2, TLS_1_3);

   subtype TLS_Cipher_Suite_ID is UInt16;

   --  RFC 9113 Section 9.2.2: Mandatory-to-implement TLS 1.2 cipher suite.
   TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256 : constant TLS_Cipher_Suite_ID :=
     16#C02F#;
   TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256 : constant TLS_Cipher_Suite_ID :=
     16#C02B#;
   TLS_AES_128_GCM_SHA256 : constant TLS_Cipher_Suite_ID := 16#1301#;

   type ALPN_Mode is (ALPN_None, ALPN_H2, ALPN_H2C, ALPN_Other);

   type Key_Exchange_Kind is (KEX_None, KEX_RSA, KEX_DHE, KEX_ECDHE);

   type TLS_Handshake_Info is record
      Version                    : TLS_Version         := TLS_1_3;
      ALPN                       : ALPN_Mode           := ALPN_H2;
      Cipher_Suite               : TLS_Cipher_Suite_ID :=
        TLS_AES_128_GCM_SHA256;
      Compression_Enabled        : Boolean             := False;
      Renegotiation_After_Start  : Boolean             := False;
      Post_Handshake_Cert_Req    : Boolean             := False;
      Role                       : Endpoint_Role       := Client;
      Key_Exchange               : Key_Exchange_Kind   := KEX_ECDHE;
      Key_Exchange_Bits          : Natural             := 256;
   end record;

   --  RFC 9113 Appendix A: Prohibited TLS 1.2 cipher suites.
   function Is_Prohibited_TLS_1_2_Cipher
     (Suite : TLS_Cipher_Suite_ID) return Boolean;

   --  RFC 9113 Section 3.2 & 9.2: Validate TLS session parameters for HTTP/2.
   function Validate_TLS_Handshake
     (Params : TLS_Handshake_Info) return Protocol_Status;

end HTTP2.TLS;
