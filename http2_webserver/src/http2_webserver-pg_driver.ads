--  Non-blocking PostgreSQL socket driver wrapping PG_Pooler.Pool,
--  PG_Wire.Session, and PG_Wire.Auth over Unix domain sockets and TCP.
--  Strictly isolated at the I/O boundary (SPARK_Mode => Off).

with Ada.Real_Time;
with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types;
with HTTP2_Router.Health;
with PG_Wire.Types;
with PG_Wire.Auth;
with PG_Wire.Session;
with PG_Pooler.Types;
with PG_Pooler.Pool;
with HTTP2_Webserver.Config;
with HTTP2_Webserver.POSIX;

package HTTP2_Webserver.PG_Driver
  with SPARK_Mode => Off
is
   subtype Query_Tag_Type is Interfaces.Unsigned_32;

   type Completed_Reply is record
      HTTP_Conn      : Positive                            := 1;
      Stream_ID      : HTTP2.Types.Non_Zero_Stream_ID      := 1;
      Query_Tag      : Query_Tag_Type                      := 0;
      Head_Only      : Boolean                             := False;
      Service_Error  : Boolean                             := False;
      In_Transaction : Boolean                             := False;
      Tx_Failed      : Boolean                             := False;
      HTTP_Status    : HTTP2_Router.Types.HTTP_Status_Code :=
        HTTP2_Router.Types.Status_503_Service_Unavailable;
      Error_Code     : String (1 .. 32)                    := [others => ' '];
      Error_Len      : Natural                             := 0;
      Resp_Buf       : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes)    := [others => 0];
      Resp_Len       : Natural                             := 0;
   end record;

   type Completed_Reply_Access is access constant Completed_Reply;

   type Driver_State is limited private;
   type Driver_Access is access Driver_State;

   procedure Initialize
     (Drv : out Driver_Access;
      Cfg : HTTP2_Webserver.Config.Runtime_Config);

   function Is_Enabled (Drv : Driver_Access) return Boolean;

   function Readiness
     (Drv           : Driver_Access;
      Shutting_Down : Boolean;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return HTTP2_Router.Health.Readiness_State;

   function In_Flight_Count (Drv : Driver_Access) return Natural;

   procedure Submit_Query
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean);

   procedure Submit_Tx_Begin
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Submit_Tx_Query
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Wire_Req  : PG_Wire.Types.Octet_Array;
      Req_Len   : Natural;
      Accepted  : out Boolean);

   procedure Submit_Tx_Commit
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Submit_Tx_Rollback
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Accepted  : out Boolean);

   procedure Abort_Tx_For_Stream
     (Drv       : Driver_Access;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID);

   procedure Cancel_For_HTTP_Connection
     (Drv       : Driver_Access;
      HTTP_Conn : Positive);

   procedure Take_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply);

   --  Zero-copy peek + consume for the server event loop hot path.
   procedure Peek_Completed_Reply
     (Drv   : Driver_Access;
      Found : out Boolean;
      Reply : out Completed_Reply_Access);

   procedure Consume_Completed_Reply (Drv : Driver_Access);

   procedure Append_Poll_FDs
     (Drv     : Driver_Access;
      FDs     : in out POSIX.Poll_FD_Array;
      Count   : in out Natural;
      Map_Idx : in out HTTP2.Types.Octet_Array;
      First   : out Natural;
      Last    : out Natural);

   procedure Step
     (Drv   : Driver_Access;
      FDs   : POSIX.Poll_FD_Array;
      First : Natural;
      Last  : Natural;
      Map   : HTTP2.Types.Octet_Array);

   procedure Maintain_Connections (Drv : Driver_Access);

   procedure Begin_Shutdown (Drv : Driver_Access);

   procedure Shutdown_And_Close_All (Drv : Driver_Access);

   function Next_Reconnect_Timeout_Ms
     (Drv        : Driver_Access;
      Default_Ms : Integer) return Integer;

private
   type Backend_Slot_State is
     (Slot_Disconnected,
      Slot_Connecting,
      Slot_Authenticating,
      Slot_Ready);

   Max_PG_Buf     : constant := 32_768;
   Max_Reply_Cap  : constant := HTTP2_Webserver.Config.Max_PG_Clients * 2;

   type Backend_Slot is record
      State        : Backend_Slot_State             := Slot_Disconnected;
      FD           : POSIX.FD_Type                  := POSIX.Invalid_FD;
      Reconnect_At : Ada.Real_Time.Time             :=
        Ada.Real_Time.Time_First;
      Wire_Sess    : PG_Wire.Session.Session_State;
      SCRAM        : PG_Wire.Auth.SCRAM_Client_State;
      Pool_Server  : PG_Pooler.Types.Server_Id      := 1;
      Registered   : Boolean                        := False;
      Rx_Buf       : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Rx_Len       : Natural                        := 0;
      Tx_Buf       : PG_Wire.Types.Octet_Array (1 .. Max_PG_Buf) :=
        [others => 0];
      Tx_Len       : Natural                        := 0;
   end record;

   type Backend_Array is
     array (1 .. HTTP2_Webserver.Config.Max_PG_Servers) of Backend_Slot;

   type Query_Slot is record
      Active        : Boolean                        := False;
      Orphaned      : Boolean                        := False;
      Registered    : Boolean                        := False;
      In_Tx         : Boolean                        := False;
      Waiting_Reply : Boolean                        := False;
      PG_Client     : PG_Pooler.Types.Client_Id      := 1;
      HTTP_Conn     : Positive                       := 1;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID := 1;
      Query_Tag     : Query_Tag_Type                 := 0;
      Head_Only     : Boolean                        := False;
      Req_Buf       : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Query_Bytes) := [others => 0];
      Req_Len       : Natural                        := 0;
      Req_Offset    : Natural                        := 0;
      Resp_Buf      : PG_Wire.Types.Octet_Array
        (1 .. HTTP2_Webserver.Config.Max_DB_Resp_Bytes)  := [others => 0];
      Resp_Len      : Natural                        := 0;
      Resp_Overflow : Boolean                        := False;
   end record;

   type Query_Array is
     array (1 .. HTTP2_Webserver.Config.Max_PG_Clients) of Query_Slot;

   type Reply_Array is array (1 .. Max_Reply_Cap) of aliased Completed_Reply;

   type Driver_State is limited record
      Cfg           : HTTP2_Webserver.Config.Runtime_Config;
      Enabled       : Boolean                   := False;
      Shutting_Down : Boolean                   := False;
      Pool          : PG_Pooler.Pool.Pool_State;
      Backends      : Backend_Array;
      Queries       : Query_Array;
      Replies       : Reply_Array;
      Reply_Head    : Positive                  := 1;
      Reply_Tail    : Positive                  := 1;
      Reply_Count   : Natural                   := 0;
   end record;
end HTTP2_Webserver.PG_Driver;
