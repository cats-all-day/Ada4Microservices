--  Implementation of PG_Wire.Replication CopyData payload codecs.

with PG_Wire.Codec; use PG_Wire.Codec;

package body PG_Wire.Replication
  with SPARK_Mode => On
is

   procedure Decode_WAL_Data
     (Payload : Octet_Array;
      Msg     : out WAL_Data_Message;
      Status  : out Wire_Status)
   is
      Data_Len : Byte_Count;
   begin
      Msg := (others => <>);

      if Payload'Length < 25 then
         Status := Make_Error (Truncated_Message);
         return;
      end if;

      if Payload (Payload'First) /= Repl_Tag_WAL_Data then
         Status := Make_Error (Invalid_Tag, 0);
         return;
      end if;

      Msg.Start_LSN      := Decode_UInt64 (Payload, Payload'First + 1);
      Msg.Server_WAL_End := Decode_UInt64 (Payload, Payload'First + 9);
      Msg.Send_Time      := Decode_Int64 (Payload, Payload'First + 17);
      Data_Len           := Payload'Length - 25;

      if Data_Len > 0 then
         Msg.Data := (First => Payload'First + 25, Length => Data_Len);
      end if;

      Status := Status_OK;
   end Decode_WAL_Data;

   procedure Decode_Primary_Keepalive
     (Payload : Octet_Array;
      Msg     : out Primary_Keepalive_Message;
      Status  : out Wire_Status)
   is
      Reply_Byte : Octet;
   begin
      Msg := (others => <>);

      if Payload'Length < 18 then
         Status := Make_Error (Truncated_Message);
         return;
      elsif Payload'Length > 18 then
         Status := Make_Error (Trailing_Bytes, 18);
         return;
      end if;

      if Payload (Payload'First) /= Repl_Tag_Keepalive then
         Status := Make_Error (Invalid_Tag, 0);
         return;
      end if;

      Reply_Byte := Payload (Payload'First + 17);
      if Reply_Byte > 1 then
         Status := Make_Error (Malformed_Payload, 17);
         return;
      end if;

      Msg.Server_WAL_End  := Decode_UInt64 (Payload, Payload'First + 1);
      Msg.Send_Time       := Decode_Int64 (Payload, Payload'First + 9);
      Msg.Reply_Requested := (Reply_Byte = 1);
      Status              := Status_OK;
   end Decode_Primary_Keepalive;

   procedure Decode_Primary_Status_Update
     (Payload : Octet_Array;
      Msg     : out Primary_Status_Message;
      Status  : out Wire_Status)
   is
   begin
      Msg := (others => <>);

      if Payload'Length < 33 then
         Status := Make_Error (Truncated_Message);
         return;
      elsif Payload'Length > 33 then
         Status := Make_Error (Trailing_Bytes, 33);
         return;
      end if;

      if Payload (Payload'First) /= Repl_Tag_Primary_Status then
         Status := Make_Error (Invalid_Tag, 0);
         return;
      end if;

      Msg.Last_Insert_LSN  := Decode_UInt64 (Payload, Payload'First + 1);
      Msg.Oldest_XID_Epoch := Decode_UInt64 (Payload, Payload'First + 9);
      Msg.Next_XID_Epoch   := Decode_UInt64 (Payload, Payload'First + 17);
      Msg.Send_Time        := Decode_Int64 (Payload, Payload'First + 25);
      Status               := Status_OK;
   end Decode_Primary_Status_Update;

   procedure Encode_Standby_Status_Update
     (Update : Standby_Status_Update;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if Output'Length < 34 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Output'First) := Repl_Tag_Standby_Status;
      Encode_UInt64 (Output, Output'First + 1, Update.Write_LSN);
      Encode_UInt64 (Output, Output'First + 9, Update.Flush_LSN);
      Encode_UInt64 (Output, Output'First + 17, Update.Apply_LSN);
      Encode_Int64 (Output, Output'First + 25, Update.Client_Time);
      Output (Output'First + 33) := (if Update.Reply_Requested then 1 else 0);
      Last   := 34;
      Status := Status_OK;
   end Encode_Standby_Status_Update;

   procedure Encode_Hot_Standby_Feedback
     (Feedback : Hot_Standby_Feedback;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
   begin
      if Output'Length < 25 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Output'First) := Repl_Tag_Hot_Standby_Feedback;
      Encode_Int64 (Output, Output'First + 1, Feedback.Client_Time);
      Encode_UInt32 (Output, Output'First + 9, Feedback.Global_Xmin);
      Encode_UInt32 (Output, Output'First + 13, Feedback.Global_Epoch);
      Encode_UInt32 (Output, Output'First + 17, Feedback.Catalog_Xmin);
      Encode_UInt32 (Output, Output'First + 21, Feedback.Catalog_Epoch);
      Last   := 25;
      Status := Status_OK;
   end Encode_Hot_Standby_Feedback;

   procedure Encode_Request_Primary_Status
     (Client_Time : Int64;
      Output      : in out Octet_Array;
      Last        : out Byte_Count;
      Status      : out Wire_Status)
   is
   begin
      if Output'Length < 9 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Output'First) := Repl_Tag_Request_Primary_Status;
      Encode_Int64 (Output, Output'First + 1, Client_Time);
      Last   := 9;
      Status := Status_OK;
   end Encode_Request_Primary_Status;

end PG_Wire.Replication;
