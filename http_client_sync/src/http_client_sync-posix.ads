--  Thin Linux POSIX dual-stack TCP/DNS/poll/monotonic-clock boundary for
--  standalone HTTP_Client_Sync (SPARK_Mode => Off).

with Interfaces;
with Interfaces.C;
with HTTP2.Types;
with HTTP_Client_Sync.Types;

package HTTP_Client_Sync.POSIX
  with SPARK_Mode => Off
is
   use type Interfaces.C.int;

   subtype FD_Type is Interfaces.C.int;
   Invalid_FD : constant FD_Type := -1;

   procedure Resolve_Host
     (Host  : String;
      Addrs : out HTTP_Client_Sync.Types.DNS_Address_List;
      OK    : out Boolean);

   procedure Connect_Endpoint_Non_Blocking
     (Ep          : HTTP_Client_Sync.Types.Resolved_Endpoint;
      Port        : Positive;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean);

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean);

   procedure Poll_Single
     (FD         : FD_Type;
      Want_Read  : Boolean;
      Want_Write : Boolean;
      Timeout_Ms : Natural;
      Readable   : out Boolean;
      Writable   : out Boolean;
      Hangup_Err : out Boolean;
      Timed_Out  : out Boolean;
      OK         : out Boolean);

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

   procedure Close_FD (FD : in out FD_Type);

   function Current_Monotonic_Seconds return Interfaces.Integer_64;

end HTTP_Client_Sync.POSIX;
