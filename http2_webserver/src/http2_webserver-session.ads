--  Formally verified SPARK HTTP/2 server session driving HTTP2.Connection.

with HTTP2.Types;            use HTTP2.Types;
with HTTP2.Streams;
with HTTP2.Connection;       use HTTP2.Connection;
with HTTP2_Webserver.Config; use HTTP2_Webserver.Config;
with HTTP2_Webserver.Router; use HTTP2_Webserver.Router;

package HTTP2_Webserver.Session
  with Pure, SPARK_Mode => On
is
   subtype App_Slot_Index is HTTP2.Streams.Stream_Slot_Index;

   Max_Body_Size : constant := 64;

   type Stream_App_State is record
      In_Use           : Boolean            := False;
      ID               : Non_Zero_Stream_ID := 1;
      Route            : Route_Kind         := Route_Index;
      Is_Head          : Boolean            := False;
      Request_Done     : Boolean            := False;
      Headers_Sent     : Boolean            := False;
      Body_Total_Len   : Natural            := 0;
      Body_Sent_Offset : Natural            := 0;
      Echo_Data        : Octet_Array (1 .. Max_Echo_Body_Size) :=
        [others => 0];
      Echo_Len         : Natural            := 0;
   end record;

   Empty_App_State : constant Stream_App_State :=
     (In_Use           => False,
      ID               => 1,
      Route            => Route_Index,
      Is_Head          => False,
      Request_Done     => False,
      Headers_Sent     => False,
      Body_Total_Len   => 0,
      Body_Sent_Offset => 0,
      Echo_Data        => [others => 0],
      Echo_Len         => 0);

   type Stream_App_Array is array (App_Slot_Index) of Stream_App_State;

   subtype Rx_Len_Type is Natural range 0 .. Max_Rx_Buffer_Size;
   subtype Rx_Buffer is Octet_Array (1 .. Max_Rx_Buffer_Size);

   type Server_Session is record
      Conn         : HTTP2.Connection.Connection;
      Preface_Done : Boolean          := False;
      Should_Close : Boolean          := False;
      Peer_GoAway  : Boolean          := False;
      Rx_Buf       : Rx_Buffer        := [others => 0];
      Rx_Len       : Rx_Len_Type      := 0;
      App_Streams  : Stream_App_Array := [others => Empty_App_State];
   end record;

   function Slot_Valid (S : Stream_App_State) return Boolean is
     (S.Echo_Len <= Max_Echo_Body_Size
      and then S.Body_Total_Len <= Max_Body_Size
      and then S.Body_Sent_Offset <= S.Body_Total_Len
      and then
        (if S.Route = Route_Echo then
           S.Body_Total_Len <= S.Echo_Len
         else
           S.Body_Total_Len <= Static_Body_Length (S.Route)))
     with Ghost;

   function Session_Valid (Sess : Server_Session) return Boolean is
     (Connection_Valid (Sess.Conn)
      and then Sess.Conn.Role = Server
      and then
        (for all I in App_Slot_Index =>
           Slot_Valid (Sess.App_Streams (I))))
     with Ghost;

   procedure Initialize_Session (Sess : out Server_Session)
     with Post => Session_Valid (Sess);

   procedure Feed_Bytes
     (Sess     : in out Server_Session;
      Input    : Octet_Array;
      Consumed : out Natural)
     with Pre  => Session_Valid (Sess)
                  and then Input'Length <= Max_Rx_Buffer_Size,
          Post => Session_Valid (Sess)
                  and then Consumed <= Input'Length;

   procedure Flush_Pending_Responses (Sess : in out Server_Session)
     with Pre  => Session_Valid (Sess),
          Post => Session_Valid (Sess);

   procedure Take_Outbound
     (Sess    : in out Server_Session;
      Output  : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Session_Valid (Sess)
                  and then Output'Length >= Max_Outbound_Buffer_Size,
          Post => Session_Valid (Sess)
                  and then Out_Len <= Output'Length
                  and then Sess.Conn.Out_Len = 0;

   function Has_Pending_Outbound (Sess : Server_Session) return Boolean is
     (Sess.Conn.Out_Len > 0);

   function Has_Buffered_Input (Sess : Server_Session) return Boolean is
     (Sess.Rx_Len > 0);

   function Should_Close_Session (Sess : Server_Session) return Boolean is
     (Sess.Should_Close or else Sess.Conn.State = Closed);

end HTTP2_Webserver.Session;
