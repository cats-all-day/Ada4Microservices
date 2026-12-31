with Interfaces; use Interfaces;

package DNS_Resolver.Types with
  Pure,
  SPARK_Mode => On
is

   subtype Octet is Unsigned_8;
   type Octet_Array is array (Positive range <>) of Octet;

   --  RFC 1035 Section 2.3.4 & Section 4.1.1 / 4.2 size limits
   Header_Size            : constant := 12;
   Max_Label_Length       : constant := 63;
   Max_Name_Wire_Length   : constant := 255;
   Max_Hostname_Length    : constant := 254;
   Max_UDP_Message_Size   : constant := 512;
   TCP_Length_Prefix_Size : constant := 2;
   Max_TCP_Message_Size   : constant := 4096;
   Max_TCP_Frame_Size     : constant :=
     TCP_Length_Prefix_Size + Max_TCP_Message_Size;

   --  Static bounds for zero-allocation storage and DoS protection
   Max_Compression_Hops   : constant := 16;
   Max_Answers            : constant := 32;
   Max_Inflight_Queries   : constant := 16;
   Max_Retries_Limit      : constant := 10;

   --  RFC 1035 Section 3.2.2 / 3.2.4 & RFC 3596 wire codes
   Type_A     : constant Unsigned_16 := 1;
   Type_CNAME : constant Unsigned_16 := 5;
   Type_AAAA  : constant Unsigned_16 := 28;
   Class_IN   : constant Unsigned_16 := 1;

   type Query_Type is (Query_A, Query_AAAA);

   function Query_Type_Code (QType : Query_Type) return Unsigned_16 is
     (case QType is
        when Query_A    => Type_A,
        when Query_AAAA => Type_AAAA);

   subtype Opcode_Value is Unsigned_8 range 0 .. 15;
   subtype RCode_Value  is Unsigned_8 range 0 .. 15;

   type Response_Code is
     (RCODE_No_Error,
      RCODE_Format_Error,
      RCODE_Server_Failure,
      RCODE_Name_Error,
      RCODE_Not_Implemented,
      RCODE_Refused,
      RCODE_Other);

   function To_Response_Code (Raw : RCode_Value) return Response_Code is
     (case Raw is
        when 0      => RCODE_No_Error,
        when 1      => RCODE_Format_Error,
        when 2      => RCODE_Server_Failure,
        when 3      => RCODE_Name_Error,
        when 4      => RCODE_Not_Implemented,
        when 5      => RCODE_Refused,
        when others => RCODE_Other);

   type Decode_Status is
     (Status_OK,
      Status_Truncated_Packet,
      Status_Not_Response,
      Status_ID_Mismatch,
      Status_Invalid_Label,
      Status_Compression_Loop,
      Status_Invalid_RData,
      Status_Buffer_Too_Small,
      Status_Invalid_Hostname);

   type IPv4_Address is array (1 .. 4) of Octet;
   type IPv6_Address is array (1 .. 16) of Octet;

   Zero_IPv4 : constant IPv4_Address := [others => 0];
   Zero_IPv6 : constant IPv6_Address := [others => 0];

   type Address_Kind is (Addr_IPv4, Addr_IPv6);

   type Answer_Record is record
      Kind : Address_Kind := Addr_IPv4;
      TTL  : Unsigned_32  := 0;
      IPv4 : IPv4_Address := Zero_IPv4;
      IPv6 : IPv6_Address := Zero_IPv6;
   end record;

   Empty_Answer : constant Answer_Record :=
     (Kind => Addr_IPv4,
      TTL  => 0,
      IPv4 => [others => 0],
      IPv6 => [others => 0]);

   subtype Answer_Index is Positive range 1 .. Max_Answers;
   subtype Answer_Count_Type is Natural range 0 .. Max_Answers;
   type Answer_Array is array (Answer_Index) of Answer_Record;

   subtype Hostname_Length is Natural range 0 .. Max_Hostname_Length;
   subtype Hostname_String is String (1 .. Max_Hostname_Length);

   type Hostname_Buffer is record
      Length : Hostname_Length := 0;
      Data   : Hostname_String := [others => ' '];
   end record;

   Empty_Hostname : constant Hostname_Buffer :=
     (Length => 0,
      Data   => [others => ' ']);

   type DNS_Header is record
      ID                  : Unsigned_16  := 0;
      Is_Response         : Boolean      := False;
      Opcode              : Opcode_Value := 0;
      Authoritative       : Boolean      := False;
      Truncated           : Boolean      := False;
      Recursion_Desired   : Boolean      := False;
      Recursion_Available : Boolean      := False;
      RCode               : RCode_Value  := 0;
      QD_Count            : Unsigned_16  := 0;
      AN_Count            : Unsigned_16  := 0;
      NS_Count            : Unsigned_16  := 0;
      AR_Count            : Unsigned_16  := 0;
   end record;

   Empty_Header : constant DNS_Header :=
     (ID                  => 0,
      Is_Response         => False,
      Opcode              => 0,
      Authoritative       => False,
      Truncated           => False,
      Recursion_Desired   => False,
      Recursion_Available => False,
      RCode               => 0,
      QD_Count            => 0,
      AN_Count            => 0,
      NS_Count            => 0,
      AR_Count            => 0);

   type Decoded_Response is record
      Header             : DNS_Header        := Empty_Header;
      Answers            : Answer_Array      := [others => Empty_Answer];
      Answer_Count       : Answer_Count_Type := 0;
      Answers_Overflowed : Boolean           := False;
      Min_TTL            : Unsigned_32       := 0;
      Has_Min_TTL        : Boolean           := False;
   end record;

   Empty_Response : constant Decoded_Response :=
     (Header             =>
        (ID                  => 0,
         Is_Response         => False,
         Opcode              => 0,
         Authoritative       => False,
         Truncated           => False,
         Recursion_Desired   => False,
         Recursion_Available => False,
         RCode               => 0,
         QD_Count            => 0,
         AN_Count            => 0,
         NS_Count            => 0,
         AR_Count            => 0),
      Answers            =>
        [others =>
           (Kind => Addr_IPv4,
            TTL  => 0,
            IPv4 => [others => 0],
            IPv6 => [others => 0])],
      Answer_Count       => 0,
      Answers_Overflowed => False,
      Min_TTL            => 0,
      Has_Min_TTL        => False);

   subtype Timestamp_Ms is Unsigned_64;

   function Saturating_Add
     (Base  : Timestamp_Ms;
      Delta_Ms : Unsigned_32) return Timestamp_Ms
   with
     Post =>
       Saturating_Add'Result >= Base
       and then (if Unsigned_64 (Delta_Ms) <= Timestamp_Ms'Last - Base
                 then Saturating_Add'Result = Base + Unsigned_64 (Delta_Ms)
                 else Saturating_Add'Result = Timestamp_Ms'Last);

   function Is_Valid_Label_Char (C : Character) return Boolean is
     (Character'Pos (C) in 33 .. 126 and then C /= '.');

   function Effective_Hostname_Length (Name : String) return Natural is
     (if Name'Length > 0 and then Name (Name'Last) = '.'
      then Name'Length - 1
      else Name'Length)
   with
     Pre => Name'Length <= Max_Hostname_Length;

   --  Validates a non-empty ASCII hostname (optional single trailing dot).
   --  Enforces RFC 1035 Section 2.3.4 limits: each label 1..63 octets,
   --  total wire length = Effective_Length + 2 <= 255 octets.
   function Is_Valid_Hostname (Name : String) return Boolean is
     (Effective_Hostname_Length (Name) in 1 .. Max_Name_Wire_Length - 2
      and then Name (Name'First) /= '.'
      and then Name (Name'First + (Effective_Hostname_Length (Name) - 1))
                 /= '.'
      and then
        (for all I in
           Name'First ..
           Name'First + (Effective_Hostname_Length (Name) - 1) =>
             Name (I) = '.' or else Is_Valid_Label_Char (Name (I)))
      and then
        (for all I in
           Name'First ..
           Name'First + (Effective_Hostname_Length (Name) - 1) =>
             (if I < Name'First + (Effective_Hostname_Length (Name) - 1)
                and then Name (I) = '.'
              then Name (I + 1) /= '.'))
      and then
        (for all I in
           Name'First ..
           Name'First + (Effective_Hostname_Length (Name) - 1) =>
             (if (Name'First + (Effective_Hostname_Length (Name) - 1)) - I
                   >= Max_Label_Length
              then (for some J in I .. I + Max_Label_Length =>
                      Name (J) = '.'))))
   with
     Pre => Name'Length <= Max_Hostname_Length;

   --  Ghost congruence lemma: Is_Valid_Hostname depends only on character
   --  contents, independent of array lower bounds.
   procedure Lemma_Valid_Hostname_Equal (A, B : String)
   with
     Ghost,
     Pre  => A'Length <= Max_Hostname_Length
             and then A'Length = B'Length
             and then Is_Valid_Hostname (A)
             and then (for all K in 0 .. A'Length - 1 =>
                         A (A'First + K) = B (B'First + K)),
     Post => Is_Valid_Hostname (B);

   --  Returns exact RFC 1035 wire length (labels + length bytes + root 0)
   --  for a validated hostname.
   function Wire_Name_Length (Name : String) return Positive
   with
     Pre  => Name'Length <= Max_Hostname_Length
             and then Is_Valid_Hostname (Name),
     Post => Wire_Name_Length'Result in 3 .. Max_Name_Wire_Length;

end DNS_Resolver.Types;
