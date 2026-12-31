with DNS_Resolver.Types; use DNS_Resolver.Types;
with DNS_Resolver.Codec;

package DNS_Resolver.Framing with
  Pure,
  SPARK_Mode => On
is

   type Frame_Status is
     (Frame_Incomplete,
      Frame_Complete,
      Frame_Empty,
      Frame_Too_Large);

   subtype TCP_Frame_Buffer is Octet_Array (1 .. Max_TCP_Frame_Size);
   subtype TCP_Fill_Count   is Natural range 0 .. Max_TCP_Frame_Size;

   type TCP_Frame_Decoder is record
      Buffer : TCP_Frame_Buffer := [others => 0];
      Filled : TCP_Fill_Count   := 0;
   end record;

   --  RFC 1035 Section 4.2.2 TCP message framing: prepend 2-byte big-endian
   --  length prefix to an existing DNS wire message.
   procedure Encode_TCP_Frame
     (Message : Octet_Array;
      Frame   : out Octet_Array;
      Written : out Natural;
      Status  : out Decode_Status)
   with
     Pre  => Message'Length <= Max_TCP_Message_Size
             and then Frame'Length <= Max_TCP_Frame_Size,
     Post =>
       (if Status = Status_OK then
          Message'Length in Header_Size .. Max_TCP_Message_Size
          and then Written = Message'Length + TCP_Length_Prefix_Size
          and then Written <= Frame'Length
          and then Natural (Codec.Read_U16 (Frame, 0)) = Message'Length
        else
          Written = 0);

   --  Reset streaming TCP frame decoder to empty state.
   procedure Reset (Dec : out TCP_Frame_Decoder)
   with
     Post => Dec.Filled = 0;

   --  Returns True when Dec holds a complete valid RFC 1035 TCP DNS message.
   function Is_Complete (Dec : TCP_Frame_Decoder) return Boolean is
     (Dec.Filled >= TCP_Length_Prefix_Size
      and then Natural (Codec.Read_U16 (Dec.Buffer, 0)) >= 1
      and then Natural (Codec.Read_U16 (Dec.Buffer, 0)) <= Max_TCP_Message_Size
      and then Dec.Filled =
        TCP_Length_Prefix_Size + Natural (Codec.Read_U16 (Dec.Buffer, 0)));

   --  Returns the length of the complete framed DNS message.
   function Message_Length (Dec : TCP_Frame_Decoder) return Positive
   with
     Pre  => Is_Complete (Dec),
     Post => Message_Length'Result in 1 .. Max_TCP_Message_Size
             and then Dec.Filled =
               TCP_Length_Prefix_Size + Message_Length'Result;

   --  Feed an arbitrary chunk of TCP stream bytes into the decoder.
   --  Consumes only up to the end of the single framed DNS message.
   procedure Feed
     (Dec      : in out TCP_Frame_Decoder;
      Chunk    : Octet_Array;
      Consumed : out Natural;
      Status   : out Frame_Status)
   with
     Pre  => Chunk'Length <= Max_TCP_Frame_Size,
     Post =>
       Consumed <= Chunk'Length
       and then (if Status = Frame_Complete then Is_Complete (Dec));

   --  Copy the decoded DNS message payload (without the 2-byte prefix)
   --  into Out_Buf.
   procedure Extract_Message
     (Dec     : TCP_Frame_Decoder;
      Out_Buf : out Octet_Array;
      Written : out Natural)
   with
     Pre  => Is_Complete (Dec)
             and then Out_Buf'Length >= Message_Length (Dec),
     Post => Written = Message_Length (Dec)
             and then Written <= Out_Buf'Length;

end DNS_Resolver.Framing;
