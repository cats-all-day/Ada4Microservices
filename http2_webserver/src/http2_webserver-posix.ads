--  Thin Linux POSIX non-blocking socket, signalfd, poll, file-streaming, and
--  random-entropy boundary (SPARK_Mode => Off).

with Interfaces;
with Interfaces.C;
with GNAT.OS_Lib;
with HTTP2.Types;
with PG_Wire.Types;

package HTTP2_Webserver.POSIX
  with SPARK_Mode => Off
is
   use type Interfaces.C.int;

   subtype FD_Type is Interfaces.C.int;
   Invalid_FD : constant FD_Type := -1;

   POLLIN   : constant Interfaces.C.short := 1;
   POLLOUT  : constant Interfaces.C.short := 4;
   POLLERR  : constant Interfaces.C.short := 8;
   POLLHUP  : constant Interfaces.C.short := 16;
   POLLNVAL : constant Interfaces.C.short := 32;

   type Poll_FD is record
      FD      : FD_Type              := Invalid_FD;
      Events  : Interfaces.C.short   := 0;
      Revents : Interfaces.C.short   := 0;
   end record
     with Convention => C;

   type Poll_FD_Array is array (Positive range <>) of Poll_FD
     with Convention => C;

   function Event_Set
     (Mask : Interfaces.C.short;
      Flag : Interfaces.C.short) return Boolean;

   procedure Create_TCP_Listener
     (Host : String;
      Port : Positive;
      FD   : out FD_Type;
      OK   : out Boolean);

   procedure Accept_Client
     (Listen_FD   : FD_Type;
      Client_FD   : out FD_Type;
      Peer_IP     : out String;
      Peer_IP_Len : out Natural;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Connect_TCP_Non_Blocking
     (Host        : String;
      Port        : Positive;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean);

   procedure Connect_Unix_Non_Blocking
     (Socket_Path : String;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean);

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean);

   procedure Read_Non_Blocking
     (FD          : FD_Type;
      Buf         : out HTTP2.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Write_Non_Blocking
     (FD            : FD_Type;
      Buf           : HTTP2.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean);

   procedure Read_PG_Non_Blocking
     (FD          : FD_Type;
      Buf         : out PG_Wire.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean);

   procedure Write_PG_Non_Blocking
     (FD            : FD_Type;
      Buf           : PG_Wire.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean);

   procedure Shutdown_Write (FD : FD_Type);
   procedure Close_FD (FD : in out FD_Type);

   procedure Poll_FDs
     (FDs        : in out Poll_FD_Array;
      Count      : Natural;
      Timeout_Ms : Integer;
      Ready      : out Integer;
      OK         : out Boolean);

   procedure Setup_Shutdown_Signal_FD
     (Sig_FD : out FD_Type;
      OK     : out Boolean);

   procedure Drain_Signal_FD
     (Sig_FD     : FD_Type;
      Got_Signal : out Boolean);

   procedure Open_Static_File_Read_Only
     (Root_Dir  : String;
      Rel_Path  : String;
      FD        : out GNAT.OS_Lib.File_Descriptor;
      File_Size : out Interfaces.Unsigned_64;
      Exists    : out Boolean;
      OK        : out Boolean);

   procedure Read_File_Chunk
     (FD         : GNAT.OS_Lib.File_Descriptor;
      Buf        : out HTTP2.Types.Octet_Array;
      Max_Len    : Positive;
      Bytes_Read : out Natural;
      OK         : out Boolean);

   procedure Close_File (FD : in out GNAT.OS_Lib.File_Descriptor);

   procedure Read_Random_Bytes
     (Buf : out PG_Wire.Types.Octet_Array;
      OK  : out Boolean);

   procedure Current_Wall_Time
     (Unix_Seconds : out Interfaces.Integer_64;
      Millis       : out Natural);

   function Current_Unix_Seconds return Interfaces.Integer_64;

   procedure Write_Stdout
     (Buf : String;
      Len : Natural);

end HTTP2_Webserver.POSIX;
