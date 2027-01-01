--  Thin Linux POSIX dual-stack TCP/DNS/poll/monotonic-clock boundary for
--  standalone HTTP_Client_Sync.
--
--  The specification is SPARK_Mode => On with External Abstract_State and
--  strong buffer/FD contracts so HTTP_Client_Sync.Client is formally proved
--  at SPARK Gold; the syscall-binding body remains SPARK_Mode => Off.

with Interfaces;
with Interfaces.C;
with HTTP2.Types;
with HTTP_Client_Sync.Types;

package HTTP_Client_Sync.POSIX
  with SPARK_Mode => On,
       Abstract_State =>
         ((POSIX_Runtime with
             External => (Async_Readers,
                          Async_Writers,
                          Effective_Reads,
                          Effective_Writes)),
          (Monotonic_Clock with
             External => Async_Writers)),
       Initializes => (POSIX_Runtime, Monotonic_Clock)
is
   use type Interfaces.C.int;
   use type Interfaces.Integer_64;

   subtype FD_Type is Interfaces.C.int;
   Invalid_FD : constant FD_Type := -1;

   procedure Resolve_Host
     (Host  : String;
      Addrs : out HTTP_Client_Sync.Types.DNS_Address_List;
      OK    : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Post   => (if OK then Addrs.Count > 0 else Addrs.Count = 0);

   procedure Connect_Endpoint_Non_Blocking
     (Ep          : HTTP_Client_Sync.Types.Resolved_Endpoint;
      Port        : Positive;
      FD          : out FD_Type;
      In_Progress : out Boolean;
      OK          : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Pre    => Port <= 65_535,
          Post   => (if OK then FD >= 0
                     else FD = Invalid_FD and then not In_Progress);

   procedure Check_Connect_Complete
     (FD : FD_Type;
      OK : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Pre    => FD >= 0;

   procedure Poll_Single
     (FD         : FD_Type;
      Want_Read  : Boolean;
      Want_Write : Boolean;
      Timeout_Ms : Natural;
      Readable   : out Boolean;
      Writable   : out Boolean;
      Hangup_Err : out Boolean;
      Timed_Out  : out Boolean;
      OK         : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Pre    => FD >= 0;

   procedure Read_Non_Blocking
     (FD          : FD_Type;
      Buf         : out HTTP2.Types.Octet_Array;
      Bytes_Read  : out Natural;
      EOF         : out Boolean;
      Would_Block : out Boolean;
      OK          : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Pre    => FD >= 0 and then Buf'Length > 0,
          Post   => Bytes_Read <= Buf'Length
                    and then (if not OK or else EOF or else Would_Block
                              then Bytes_Read = 0);

   procedure Write_Non_Blocking
     (FD            : FD_Type;
      Buf           : HTTP2.Types.Octet_Array;
      Len           : Natural;
      Bytes_Written : out Natural;
      Would_Block   : out Boolean;
      OK            : out Boolean)
     with Global => (In_Out => POSIX_Runtime),
          Pre    => FD >= 0 and then Len <= Buf'Length,
          Post   => Bytes_Written <= Len
                    and then (if not OK or else Would_Block
                              then Bytes_Written = 0);

   procedure Close_FD (FD : in out FD_Type)
     with Global => (In_Out => POSIX_Runtime),
          Post   => FD = Invalid_FD;

   function Current_Monotonic_Seconds return Interfaces.Integer_64
     with Volatile_Function,
          Global => (Input => Monotonic_Clock),
          Post   => Current_Monotonic_Seconds'Result >= 0;

   function Current_Monotonic_Ms return Interfaces.Unsigned_64
     with Volatile_Function,
          Global => (Input => Monotonic_Clock);

end HTTP_Client_Sync.POSIX;
