--  Pure SPARK Gold Sans-I/O state-transition logic extracted from
--  HTTP2_Webserver.PG_Driver: backend/cancel slot states, poll-interest
--  mapping, query/transaction timeout classification, out-of-band PostgreSQL
--  CancelRequest packet encoding, SCRAM/MD5/Cleartext auth-handshake stepping,
--  and bounded PG byte-buffer helpers.

with Interfaces;
with PG_Wire.Types;
with PG_Wire.Auth;
with PG_Wire.Backend;
with PG_Wire.Session;
with HTTP2_Webserver.HTTP_Client_Logic;
with HTTP2_Webserver.Server_Logic;

package HTTP2_Webserver.PG_Logic
  with SPARK_Mode => On
is
   use type Interfaces.Unsigned_64;

   type Backend_Slot_State is
     (Slot_Disconnected,
      Slot_Resolving_DNS,
      Slot_Connecting,
      Slot_Authenticating,
      Slot_Ready);

   type Cancel_Slot_State is
     (Cancel_Unused,
      Cancel_Connecting,
      Cancel_Sending);

   type Query_Timeout_Kind is
     (Timeout_None,
      Timeout_Query,
      Timeout_Tx);

   Max_Cancel_Packet_Bytes : constant Positive :=
     12 + PG_Wire.Types.Max_Cancel_Key_Length;

   Max_Auth_Response_Bytes : constant Positive := 2_048;

   subtype Auth_Response_Buffer is
     PG_Wire.Types.Octet_Array (1 .. Max_Auth_Response_Bytes);
   subtype Cancel_Packet_Buffer is
     PG_Wire.Types.Octet_Array (1 .. Max_Cancel_Packet_Bytes);
   subtype SCRAM_Nonce_Bytes is PG_Wire.Types.Octet_Array (1 .. 18);

   function Effective_Step_Timeout
     (Requested_Ms : Natural;
      Config_Cap   : Positive) return Positive
   is (if Requested_Ms = 0 then Config_Cap
       else Server_Logic.Clamp_Step_Timeout_Ms (Requested_Ms, Config_Cap))
     with Post => Effective_Step_Timeout'Result <= Config_Cap;

   function Classify_Query_Timeout
     (Active            : Boolean;
      Waiting_Reply     : Boolean;
      In_Tx             : Boolean;
      Now_Ms            : Interfaces.Unsigned_64;
      Query_Deadline_Ms : Interfaces.Unsigned_64;
      Tx_Deadline_Ms    : Interfaces.Unsigned_64) return Query_Timeout_Kind;

   function Timeout_Error_Code (Kind : Query_Timeout_Kind) return String
     with Pre  => Kind /= Timeout_None,
          Post => Timeout_Error_Code'Result'Length <= 32;

   function Backend_Poll_Interest
     (State      : Backend_Slot_State;
      Tx_Pending : Boolean) return HTTP_Client_Logic.Poll_Interest
   is (case State is
         when Slot_Disconnected | Slot_Resolving_DNS =>
            HTTP_Client_Logic.Poll_None,
         when Slot_Connecting =>
            HTTP_Client_Logic.Poll_Write,
         when Slot_Authenticating | Slot_Ready =>
            (if Tx_Pending then HTTP_Client_Logic.Poll_Read_Write
             else HTTP_Client_Logic.Poll_Read));

   function Cancel_Poll_Interest
     (State : Cancel_Slot_State) return HTTP_Client_Logic.Poll_Interest
   is (case State is
         when Cancel_Unused => HTTP_Client_Logic.Poll_None,
         when Cancel_Connecting | Cancel_Sending =>
            HTTP_Client_Logic.Poll_Write);

   --  Builds a fallback v3.0 Cancel_Key when a backend does not send
   --  BackendKeyData during startup.
   function Fallback_Backend_Key
     (Slot_Idx : Positive) return PG_Wire.Types.Cancel_Key
     with Pre  => Slot_Idx <= 255,
          Post => PG_Wire.Types.Is_Valid_Cancel_Key
                    (Fallback_Backend_Key'Result,
                     PG_Wire.Types.Protocol_Version_3_0);

   --  Builds a synthetic v3.0 client Cancel_Key for pool registration.
   function Make_Client_Cancel_Key
     (Q_Idx    : Positive;
      Tag_Byte : PG_Wire.Types.Octet) return PG_Wire.Types.Cancel_Key
     with Pre  => Q_Idx <= 255,
          Post => PG_Wire.Types.Is_Valid_Cancel_Key
                    (Make_Client_Cancel_Key'Result,
                     PG_Wire.Types.Protocol_Version_3_0);

   function Is_Tx_Failed_Ready_Byte
     (Has_Byte : Boolean;
      B        : PG_Wire.Types.Octet) return Boolean
   is (Has_Byte and then Interfaces."=" (B, Character'Pos ('E')));

   --  Encodes an out-of-band PostgreSQL CancelRequest packet when the backend
   --  provided a valid BackendKeyData.
   procedure Prepare_Cancel_Packet
     (Has_Key    : Boolean;
      Key        : PG_Wire.Types.Cancel_Key;
      Version    : PG_Wire.Types.Protocol_Version;
      Packet     : out Cancel_Packet_Buffer;
      Packet_Len : out Natural;
      OK         : out Boolean)
     with Post =>
       (if OK then Packet_Len in 16 .. Max_Cancel_Packet_Bytes
        else Packet_Len = 0);

   --  Pure SPARK Gold PostgreSQL startup authentication state-machine step.
   --  Advances Wire_Sess and SCRAM for Trust/Cleartext/MD5/SCRAM-SHA-256 and
   --  writes any frontend auth response packet into Out_Buf (1 .. Out_Len).
   procedure Step_Auth_Message
     (Wire_Sess : in out PG_Wire.Session.Session_State;
      SCRAM     : in out PG_Wire.Auth.SCRAM_Client_State;
      Kind      : PG_Wire.Backend.Backend_Message_Kind;
      Payload   : PG_Wire.Types.Octet_Array;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Out_Buf   : out Auth_Response_Buffer;
      Out_Len   : out Natural;
      Ready_Now : out Boolean;
      OK        : out Boolean)
     with Pre  => User'Length <= 256 and then Pass'Length <= 256,
          Post => Out_Len <= Max_Auth_Response_Bytes
                  and then (if not OK then not Ready_Now and then Out_Len = 0);

   --  Shifts the remaining tail of Buf (1 .. Len) left by Count bytes.
   procedure Shift_PG_Bytes
     (Buf   : in out PG_Wire.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
     with Pre  => Buf'First = 1 and then Len <= Buf'Length,
          Post => Len = (if Count >= Len'Old then 0 else Len'Old - Count);

   --  Appends Data (Data'First .. Data'First + Data_Len - 1) into Buf.
   procedure Append_PG_Bytes
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Len      : in out Natural;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
     with Pre  => Buf'First = 1
                  and then Len <= Buf'Length
                  and then Data_Len <= Data'Length,
          Post => (if OK then
                     Len = Len'Old + Data_Len and then Len <= Buf'Length
                   else Len = Len'Old);

end HTTP2_Webserver.PG_Logic;
