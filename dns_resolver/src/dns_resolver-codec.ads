with Interfaces; use Interfaces;
with DNS_Resolver.Types; use DNS_Resolver.Types;

package DNS_Resolver.Codec with
  Pure,
  SPARK_Mode => On
is

   --  Big-endian integer encoding/decoding helpers
   function Read_U16
     (Buf : Octet_Array; Offset : Natural) return Unsigned_16
   is
     (Shift_Left (Unsigned_16 (Buf (Buf'First + Offset)), 8)
      or Unsigned_16 (Buf (Buf'First + Offset + 1)))
   with
     Pre => Buf'Length >= 2 and then Offset <= Buf'Length - 2;

   function Read_U32
     (Buf : Octet_Array; Offset : Natural) return Unsigned_32
   is
     (Shift_Left (Unsigned_32 (Buf (Buf'First + Offset)), 24)
      or Shift_Left (Unsigned_32 (Buf (Buf'First + Offset + 1)), 16)
      or Shift_Left (Unsigned_32 (Buf (Buf'First + Offset + 2)), 8)
      or Unsigned_32 (Buf (Buf'First + Offset + 3)))
   with
     Pre => Buf'Length >= 4 and then Offset <= Buf'Length - 4;

   procedure Write_U16
     (Buf    : in out Octet_Array;
      Offset : Natural;
      Value  : Unsigned_16)
   with
     Pre  => Buf'Length >= 2 and then Offset <= Buf'Length - 2,
     Post => Read_U16 (Buf, Offset) = Value
             and then
             (for all K in Buf'Range =>
                (if K /= Buf'First + Offset
                   and then K /= Buf'First + Offset + 1
                 then Buf (K) = Buf'Old (K)));

   --  Encode a dotted ASCII hostname into RFC 1035 wire format
   --  (length-prefixed labels terminated by a zero octet).
   procedure Encode_Name
     (Hostname : String;
      Buffer   : out Octet_Array;
      Written  : out Natural;
      Status   : out Decode_Status)
   with
     Pre  => Buffer'Length <= Max_TCP_Message_Size,
     Post =>
       (if Hostname'Length <= Max_Hostname_Length
          and then Is_Valid_Hostname (Hostname)
          and then Buffer'Length >= Max_Name_Wire_Length
        then Status = Status_OK)
       and then
       (if Status = Status_OK then
          Written in 3 .. Max_Name_Wire_Length
          and then Written <= Buffer'Length
          and then Buffer (Buffer'First + (Written - 1)) = 0
        else
          Written = 0);

   --  Encode a standard RFC 1035 DNS query (A or AAAA, IN class, QDCOUNT = 1).
   procedure Encode_Query
     (ID                : Unsigned_16;
      Hostname          : String;
      QType             : Query_Type;
      Recursion_Desired : Boolean;
      Buffer            : out Octet_Array;
      Written           : out Natural;
      Status            : out Decode_Status)
   with
     Pre  => Buffer'Length <= Max_TCP_Message_Size,
     Post =>
       (if Hostname'Length <= Max_Hostname_Length
          and then Is_Valid_Hostname (Hostname)
          and then Buffer'Length >= Header_Size + Max_Name_Wire_Length + 4
        then Status = Status_OK)
       and then
       (if Status = Status_OK then
          Written in Header_Size + 7 .. Header_Size + Max_Name_Wire_Length + 4
          and then Written <= Max_UDP_Message_Size
          and then Written <= Buffer'Length
          and then Read_U16 (Buffer, 0) = ID
          and then Read_U16 (Buffer, 4) = 1
          and then (Buffer (Buffer'First + 2) and 16#80#) = 0
          and then ((Buffer (Buffer'First + 2) and 16#01#) /= 0) =
                     Recursion_Desired
        else
          Written = 0);

   --  Decode a 12-byte RFC 1035 header at the start of Packet.
   procedure Decode_Header
     (Packet : Octet_Array;
      Header : out DNS_Header;
      Status : out Decode_Status)
   with
     Pre  => Packet'Length <= Max_TCP_Message_Size,
     Post =>
       (if Status = Status_OK then
          Packet'Length >= Header_Size
          and then Header.ID = Read_U16 (Packet, 0)
        else
          Status = Status_Truncated_Packet
          and then Packet'Length < Header_Size);

   --  Safely traverse a possibly compressed RFC 1035 domain name starting at
   --  0-based Start_Offset within Packet. Rejects out-of-bounds reads,
   --  reserved label tags, expanded names > 255 bytes, self-loops, and
   --  compression chains deeper than Max_Compression_Hops.
   procedure Skip_Name
     (Packet       : Octet_Array;
      Start_Offset : Natural;
      Next_Offset  : out Natural;
      Status       : out Decode_Status)
   with
     Pre  => Packet'Length <= Max_TCP_Message_Size
             and then Start_Offset <= Packet'Length,
     Post =>
       (if Status = Status_OK then
          Next_Offset > Start_Offset
          and then Next_Offset <= Packet'Length
        else
          Next_Offset = Start_Offset);

   --  Decode an RFC 1035 DNS response message into a bounded Decoded_Response.
   --  If Check_ID is True, verifies Header.ID = Expected_ID.
   --  Extracts Header (including TC and RCODE), IN A (IPv4) and IN AAAA (IPv6)
   --  answers with their TTLs, and computes Min_TTL across extracted answers.
   procedure Decode_Response
     (Packet      : Octet_Array;
      Expected_ID : Unsigned_16;
      Check_ID    : Boolean;
      Response    : out Decoded_Response;
      Status      : out Decode_Status)
   with
     Pre  => Packet'Length <= Max_TCP_Message_Size,
     Post =>
       (if Status = Status_OK then
          Packet'Length >= Header_Size
          and then Response.Header.Is_Response
          and then (not Check_ID or else Response.Header.ID = Expected_ID)
          and then (Response.Answer_Count > 0) = Response.Has_Min_TTL
        else
          Response.Answer_Count = 0
          and then not Response.Has_Min_TTL);

end DNS_Resolver.Codec;
