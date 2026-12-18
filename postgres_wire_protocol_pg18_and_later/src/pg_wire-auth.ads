--  Pure Ada/SPARK authentication protocol logic for PostgreSQL Wire Protocol
--  v3.2: SCRAM-SHA-256 & SCRAM-SHA-256-PLUS (RFC 5802 / RFC 7677), OAUTHBEARER
--  (RFC 7628, PG 18), and legacy MD5 password calculation.

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;
with PG_Wire.Crypto; use PG_Wire.Crypto;

package PG_Wire.Auth
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;

   type SASL_Mechanism is
     (Mech_None,
      Mech_SCRAM_SHA_256,
      Mech_SCRAM_SHA_256_PLUS,
      Mech_OAUTHBEARER);

   function Mechanism_Name (Mech : SASL_Mechanism) return Octet_Array
     with Pre  => Mech /= Mech_None,
          Post => Mechanism_Name'Result'First = 1
                  and then Mechanism_Name'Result'Length > 0;

   --  Scan an AuthenticationSASL mechanism list and choose the strongest
   --  supported mechanism.
   function Select_SASL_Mechanism
     (Payload               : Octet_Array;
      Mechs_Offset          : Cursor_Index;
      Allow_Channel_Binding : Boolean;
      Allow_OAUTHBEARER     : Boolean) return SASL_Mechanism
     with Pre => Payload'Length = 0
                 or else
                   (Mechs_Offset >= Payload'First
                    and then Mechs_Offset <= Payload'Last + 1);

   --  SCRAM channel binding mode (RFC 5802 / PG 18 tls-server-end-point).
   type Channel_Binding_Mode is
     (CB_None,
      CB_Supported_Not_Used,
      CB_TLS_Server_End_Point);

   type SCRAM_Phase is
     (SCRAM_Init,
      SCRAM_First_Sent,
      SCRAM_Final_Sent,
      SCRAM_Verified,
      SCRAM_Failed);

   Max_SCRAM_Nonce_Len      : constant := 128;
   Max_SCRAM_First_Bare_Len : constant := 256;
   Max_Channel_Binding_Len  : constant := 256;

   subtype SCRAM_Nonce_Count is Natural range 0 .. Max_SCRAM_Nonce_Len;
   subtype SCRAM_Bare_Count is Natural range 0 .. Max_SCRAM_First_Bare_Len;

   type SCRAM_Client_State is record
      Phase               : SCRAM_Phase       := SCRAM_Init;
      CB_Mode             : Channel_Binding_Mode := CB_None;
      Client_Nonce_Len    : SCRAM_Nonce_Count := 0;
      Client_Nonce        : Octet_Array (1 .. Max_SCRAM_Nonce_Len) :=
        [others => 0];
      First_Bare_Len      : SCRAM_Bare_Count  := 0;
      First_Bare          : Octet_Array (1 .. Max_SCRAM_First_Bare_Len) :=
        [others => 0];
      Expected_Server_Sig : SHA256_Digest     := [others => 0];
   end record;

   --  Build SCRAM client-first-message from raw entropy bytes (Base64-encoded
   --  into the client nonce, empty username per PostgreSQL convention).
   procedure SCRAM_Client_First
     (State     : out SCRAM_Client_State;
      CB_Mode   : Channel_Binding_Mode;
      Raw_Nonce : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = SCRAM_First_Sent
          and then State.CB_Mode = CB_Mode
          and then State.Client_Nonce_Len > 0
          and then State.First_Bare_Len > 0
          and then Last > 0
          and then Last <= Output'Length
        else
          Last = 0);

   --  Build SCRAM client-first-message using an already-encoded printable
   --  ASCII nonce and optional username (supports RFC 7677 test vectors).
   procedure SCRAM_Client_First_With_Encoded_Nonce
     (State         : out SCRAM_Client_State;
      CB_Mode       : Channel_Binding_Mode;
      Username      : Octet_Array;
      Encoded_Nonce : Octet_Array;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          State.Phase = SCRAM_First_Sent
          and then State.CB_Mode = CB_Mode
          and then State.Client_Nonce_Len = Encoded_Nonce'Length
          and then State.Client_Nonce_Len > 0
          and then State.First_Bare_Len > 0
          and then Last > 0
          and then Last <= Output'Length
        else
          Last = 0);

   --  Process SCRAM server-first-message and produce client-final-message.
   procedure SCRAM_Process_Server_First
     (State                : in out SCRAM_Client_State;
      Server_First         : Octet_Array;
      Password             : Octet_Array;
      Channel_Binding_Data : Octet_Array;
      Output               : in out Octet_Array;
      Last                 : out Byte_Count;
      Status               : out Wire_Status)
     with Pre  => State.Phase = SCRAM_First_Sent
                  and then State.Client_Nonce_Len > 0
                  and then State.First_Bare_Len > 0,
          Post =>
            (if Is_OK (Status) then
               State.Phase = SCRAM_Final_Sent
               and then Last > 0
               and then Last <= Output'Length
             else
               Last = 0);

   --  Verify SCRAM server-final-message signature in constant time.
   procedure SCRAM_Verify_Server_Final
     (State        : in out SCRAM_Client_State;
      Server_Final : Octet_Array;
      Status       : out Wire_Status)
     with Pre  => State.Phase = SCRAM_Final_Sent,
          Post =>
            (if Is_OK (Status) then
               State.Phase = SCRAM_Verified
             else
               State.Phase = SCRAM_Failed);

   --  OAUTHBEARER (RFC 7628, PG 18).
   OAUTHBEARER_Discovery_Ack : constant Octet_Array (1 .. 1) := [1 => 16#01#];

   procedure Encode_OAUTHBEARER_Initial
     (Bearer_Token : Octet_Array;
      Has_Token    : Boolean;
      Output       : in out Octet_Array;
      Last         : out Byte_Count;
      Status       : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 5
          and then Last <= Output'Length
        else
          Last = 0);

   --  Legacy PostgreSQL MD5 password response:
   --  "md5" || hex(md5(hex(md5(password || user)) || salt)) (35 ASCII bytes).
   procedure Compute_MD5_Password
     (User     : Octet_Array;
      Password : Octet_Array;
      Salt     : Octet_Array;
      Output   : out Octet_Array)
     with Pre => Salt'Length = 4
                 and then Output'Length = 35
                 and then UInt64 (User'Length) + UInt64 (Password'Length) <=
                          Max_Hash_Bytes - 64;

end PG_Wire.Auth;
