with Interfaces; use Interfaces;

package body DNS_Resolver.Framing with
  SPARK_Mode => On
is

   procedure Encode_TCP_Frame
     (Message : Octet_Array;
      Frame   : out Octet_Array;
      Written : out Natural;
      Status  : out Decode_Status)
   is
      Msg_Len : constant Natural := Message'Length;
   begin
      Frame   := [others => 0];
      Written := 0;

      if Msg_Len < Header_Size or else Msg_Len > Max_TCP_Message_Size then
         Status := Status_Truncated_Packet;
         return;
      end if;

      if Frame'Length < Msg_Len + TCP_Length_Prefix_Size then
         Status := Status_Buffer_Too_Small;
         return;
      end if;

      Codec.Write_U16 (Frame, 0, Unsigned_16 (Msg_Len));

      for I in 0 .. Msg_Len - 1 loop
         pragma Loop_Invariant
           (Natural (Codec.Read_U16 (Frame, 0)) = Msg_Len);
         Frame (Frame'First + TCP_Length_Prefix_Size + I) :=
           Message (Message'First + I);
      end loop;

      Written := Msg_Len + TCP_Length_Prefix_Size;
      Status  := Status_OK;
   end Encode_TCP_Frame;

   procedure Reset (Dec : out TCP_Frame_Decoder) is
   begin
      Dec := (Buffer => [others => 0], Filled => 0);
   end Reset;

   function Message_Length (Dec : TCP_Frame_Decoder) return Positive is
   begin
      return Positive (Codec.Read_U16 (Dec.Buffer, 0));
   end Message_Length;

   procedure Feed
     (Dec      : in out TCP_Frame_Decoder;
      Chunk    : Octet_Array;
      Consumed : out Natural;
      Status   : out Frame_Status)
   is
      Idx          : Natural := 0;
      Declared_Len : Natural;
      Target_Total : Natural;
      Need         : Natural;
      Avail        : Natural;
      To_Copy      : Natural;
   begin
      Consumed := 0;

      --  If already complete, do not consume additional bytes
      if Is_Complete (Dec) then
         Status := Frame_Complete;
         return;
      end if;

      --  Step 1: Accumulate the 2-byte big-endian length prefix
      if Dec.Filled < TCP_Length_Prefix_Size then
         Need    := TCP_Length_Prefix_Size - Dec.Filled;
         Avail   := Chunk'Length;
         To_Copy := (if Avail < Need then Avail else Need);

         for K in 0 .. To_Copy - 1 loop
            pragma Loop_Invariant (Dec.Filled + K < TCP_Length_Prefix_Size);
            pragma Loop_Invariant (K < Chunk'Length);
            Dec.Buffer (1 + Dec.Filled + K) := Chunk (Chunk'First + K);
         end loop;

         Dec.Filled := Dec.Filled + To_Copy;
         Idx        := To_Copy;
         Consumed   := Idx;

         if Dec.Filled < TCP_Length_Prefix_Size then
            Status := Frame_Incomplete;
            return;
         end if;
      end if;

      --  Step 2: Validate declared length
      Declared_Len := Natural (Codec.Read_U16 (Dec.Buffer, 0));
      if Declared_Len = 0 then
         Status := Frame_Empty;
         return;
      end if;

      if Declared_Len > Max_TCP_Message_Size then
         Status := Frame_Too_Large;
         return;
      end if;

      Target_Total := TCP_Length_Prefix_Size + Declared_Len;

      if Dec.Filled > Target_Total then
         Status := Frame_Too_Large;
         return;
      end if;

      --  Step 3: Accumulate message payload up to Target_Total
      if Dec.Filled < Target_Total and then Idx < Chunk'Length then
         Need    := Target_Total - Dec.Filled;
         Avail   := Chunk'Length - Idx;
         To_Copy := (if Avail < Need then Avail else Need);

         for K in 0 .. To_Copy - 1 loop
            pragma Loop_Invariant
              (Natural (Codec.Read_U16 (Dec.Buffer, 0)) = Declared_Len);
            pragma Loop_Invariant (Dec.Filled + K < Target_Total);
            pragma Loop_Invariant (Idx + K < Chunk'Length);
            Dec.Buffer (1 + Dec.Filled + K) :=
              Chunk (Chunk'First + Idx + K);
         end loop;

         Dec.Filled := Dec.Filled + To_Copy;
         Idx        := Idx + To_Copy;
         Consumed   := Idx;
      end if;

      if Dec.Filled = Target_Total then
         Status := Frame_Complete;
      else
         Status := Frame_Incomplete;
      end if;
   end Feed;

   procedure Extract_Message
     (Dec     : TCP_Frame_Decoder;
      Out_Buf : out Octet_Array;
      Written : out Natural)
   is
      Msg_Len : constant Positive := Message_Length (Dec);
   begin
      Out_Buf := [others => 0];
      for I in 0 .. Msg_Len - 1 loop
         Out_Buf (Out_Buf'First + I) :=
           Dec.Buffer (1 + TCP_Length_Prefix_Size + I);
      end loop;
      Written := Msg_Len;
   end Extract_Message;

end DNS_Resolver.Framing;
