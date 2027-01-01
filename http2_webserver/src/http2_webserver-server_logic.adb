--  Pure SPARK Gold implementation of HTTP2_Webserver.Server_Logic.

with HTTP2_Webserver.Traceparent;

package body HTTP2_Webserver.Server_Logic
  with SPARK_Mode => On
is
   function Compute_Poll_Timeout_Ms
     (Default_Ms      : Natural;
      Shutting_Down   : Boolean;
      Shutdown_Rem_Ms : Natural;
      Has_Stream_DL   : Boolean;
      Stream_Rem_Ms   : Natural) return Natural
   is
      Best : Natural := Default_Ms;
   begin
      if Shutting_Down and then Shutdown_Rem_Ms < Best then
         Best := Shutdown_Rem_Ms;
      end if;
      if Has_Stream_DL and then Stream_Rem_Ms < Best then
         Best := Stream_Rem_Ms;
      end if;
      return Best;
   end Compute_Poll_Timeout_Ms;

   procedure Shift_Octets
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
   is
      Rem_Len : Natural;
   begin
      if Count = 0 then
         return;
      end if;
      if Count >= Len then
         Len := 0;
         return;
      end if;
      Rem_Len := Len - Count;
      for I in 1 .. Rem_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := Rem_Len;
   end Shift_Octets;

   procedure Step_Buffered_Data
     (Buf        : in out HTTP2.Types.Octet_Array;
      Body_Len   : in out Natural;
      Overflowed : in out Boolean;
      Limit      : Natural;
      Payload    : HTTP2.Types.Octet_Array)
   is
      Len : constant Natural := Payload'Length;
   begin
      if Overflowed or else Len > Limit - Body_Len then
         Overflowed := True;
         return;
      end if;

      if Len = 0 then
         return;
      end if;

      for I in 0 .. Len - 1 loop
         Buf (Body_Len + 1 + I) := Payload (Payload'First + I);
      end loop;
      Body_Len := Body_Len + Len;
   end Step_Buffered_Data;

   procedure Step_Streaming_Data
     (Buf            : in out HTTP2.Types.Octet_Array;
      Body_Len       : in out Natural;
      Slot_Cap       : Positive;
      Payload        : HTTP2.Types.Octet_Array;
      Payload_Offset : in out Natural;
      Flush_Needed   : out Boolean)
   is
      Avail : constant Natural := Slot_Cap - Body_Len;
      Rem_P : constant Natural := Payload'Length - Payload_Offset;
      Copy  : constant Natural := Natural'Min (Avail, Rem_P);
   begin
      if Copy > 0 then
         for I in 0 .. Copy - 1 loop
            Buf (Body_Len + 1 + I) :=
              Payload (Payload'First + Payload_Offset + I);
         end loop;
         Body_Len       := Body_Len + Copy;
         Payload_Offset := Payload_Offset + Copy;
      end if;
      Flush_Needed := (Body_Len = Slot_Cap);
   end Step_Streaming_Data;

   procedure Build_Access_Log_Entry
     (Meta         : HTTP2_Webserver.App.Request_Metadata;
      Unix_Seconds : Interfaces.Integer_64;
      Millis       : Natural;
      Latency_Ms   : Interfaces.Unsigned_64;
      Status       : Natural;
      Bytes_Sent   : Interfaces.Unsigned_64;
      Rate_Limited : Boolean;
      Retry_After  : Natural;
      Entry_Item   : out HTTP2_Webserver.Log_Format.Access_Log_Entry)
   is
      M_Len : constant Natural :=
        Natural'Min (Meta.Raw_Method.Length, Entry_Item.Method'Length);
      P_Len : constant Natural :=
        Natural'Min (Meta.Raw_Path.Length, Entry_Item.Path'Length);
      R_Len : constant Natural :=
        Natural'Min (Meta.Request_ID.Length, Entry_Item.Request_ID'Length);
      T_Len : constant Natural :=
        Natural'Min (Meta.Trace_Context.Length, Entry_Item.Trace'Length);
   begin
      Entry_Item              := (others => <>);
      Entry_Item.Severity     := Log_Format.Severity_For_Status (Status);
      Entry_Item.Unix_Seconds := Unix_Seconds;
      Entry_Item.Millis       := Millis;
      Entry_Item.Method_Len   := M_Len;
      for I in 1 .. M_Len loop
         Entry_Item.Method (I) := Character'Val (Meta.Raw_Method.Data (I));
      end loop;
      Entry_Item.Path_Len := P_Len;
      for I in 1 .. P_Len loop
         Entry_Item.Path (I) := Character'Val (Meta.Raw_Path.Data (I));
      end loop;
      Entry_Item.Status         := Status;
      Entry_Item.Latency_Ms     := Latency_Ms;
      Entry_Item.Bytes_Sent     := Bytes_Sent;
      Entry_Item.Has_Request_ID := Meta.Has_Request_ID and then R_Len > 0;
      Entry_Item.Request_ID_Len := R_Len;
      for I in 1 .. R_Len loop
         Entry_Item.Request_ID (I) :=
           Character'Val (Meta.Request_ID.Data (I));
      end loop;
      Entry_Item.Has_Trace := Meta.Has_Trace and then T_Len > 0;
      Entry_Item.Trace_Len := T_Len;
      for I in 1 .. T_Len loop
         Entry_Item.Trace (I) := Character'Val (Meta.Trace_Context.Data (I));
      end loop;
      if Meta.Has_Traceparent
        and then Traceparent.Is_Valid_Context (Meta.Traceparent_Ctx)
      then
         Traceparent.Format_Trace_ID
           (Meta.Traceparent_Ctx, Entry_Item.Trace_ID);
         Entry_Item.Has_Trace_ID := True;
         Traceparent.Format_Span_ID
           (Meta.Traceparent_Ctx, Entry_Item.Span_ID);
         Entry_Item.Has_Span_ID := True;
      end if;
      Entry_Item.Rate_Limited := Rate_Limited;
      Entry_Item.Retry_After  := Retry_After;
   end Build_Access_Log_Entry;

end HTTP2_Webserver.Server_Logic;
