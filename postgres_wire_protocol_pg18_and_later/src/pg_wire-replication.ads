--  PostgreSQL Wire Protocol v3.2 Streaming Replication CopyData payload codecs
--  (WALData, PrimaryKeepalive, PrimaryStatusUpdate, StandbyStatusUpdate,
--  HotStandbyFeedback, RequestPrimaryStatusUpdate).

with Interfaces;
with PG_Wire.Types; use PG_Wire.Types;

package PG_Wire.Replication
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   Repl_Tag_WAL_Data               : constant Octet := Character'Pos ('w');
   Repl_Tag_Keepalive              : constant Octet := Character'Pos ('k');
   Repl_Tag_Primary_Status         : constant Octet := Character'Pos ('s');
   Repl_Tag_Standby_Status         : constant Octet := Character'Pos ('r');
   Repl_Tag_Hot_Standby_Feedback   : constant Octet := Character'Pos ('h');
   Repl_Tag_Request_Primary_Status : constant Octet := Character'Pos ('p');

   --  Backend -> Frontend CopyData payloads.
   type WAL_Data_Message is record
      Start_LSN      : UInt64    := 0;
      Server_WAL_End : UInt64    := 0;
      Send_Time      : Int64     := 0;
      Data           : Byte_Span := (First => 1, Length => 0);
   end record;

   procedure Decode_WAL_Data
     (Payload : Octet_Array;
      Msg     : out WAL_Data_Message;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Payload'Length >= 25
          and then Span_In_Bounds (Msg.Data, Payload));

   type Primary_Keepalive_Message is record
      Server_WAL_End  : UInt64  := 0;
      Send_Time       : Int64   := 0;
      Reply_Requested : Boolean := False;
   end record;

   procedure Decode_Primary_Keepalive
     (Payload : Octet_Array;
      Msg     : out Primary_Keepalive_Message;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then Payload'Length = 18);

   type Primary_Status_Message is record
      Last_Insert_LSN  : UInt64 := 0;
      Oldest_XID_Epoch : UInt64 := 0;
      Next_XID_Epoch   : UInt64 := 0;
      Send_Time        : Int64  := 0;
   end record;

   procedure Decode_Primary_Status_Update
     (Payload : Octet_Array;
      Msg     : out Primary_Status_Message;
      Status  : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then Payload'Length = 33);

   --  Frontend -> Backend CopyData payloads.
   type Standby_Status_Update is record
      Write_LSN       : UInt64  := 0;
      Flush_LSN       : UInt64  := 0;
      Apply_LSN       : UInt64  := 0;
      Client_Time     : Int64   := 0;
      Reply_Requested : Boolean := False;
   end record;

   procedure Encode_Standby_Status_Update
     (Update : Standby_Status_Update;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 34 and then Output'Length >= 34
        else
          Last = 0);

   type Hot_Standby_Feedback is record
      Client_Time   : Int64  := 0;
      Global_Xmin   : UInt32 := 0;
      Global_Epoch  : UInt32 := 0;
      Catalog_Xmin  : UInt32 := 0;
      Catalog_Epoch : UInt32 := 0;
   end record;

   procedure Encode_Hot_Standby_Feedback
     (Feedback : Hot_Standby_Feedback;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 25 and then Output'Length >= 25
        else
          Last = 0);

   procedure Encode_Request_Primary_Status
     (Client_Time : Int64;
      Output      : in out Octet_Array;
      Last        : out Byte_Count;
      Status      : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 9 and then Output'Length >= 9
        else
          Last = 0);

end PG_Wire.Replication;
