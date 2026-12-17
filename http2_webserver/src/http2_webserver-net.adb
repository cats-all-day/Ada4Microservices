with Ada.Streams;
with GNAT.Sockets;
with HTTP2.Types;            use HTTP2.Types;
with HTTP2.Connection;       use HTTP2.Connection;
with HTTP2_Webserver.Session; use HTTP2_Webserver.Session;

package body HTTP2_Webserver.Net
  with SPARK_Mode => Off
is
   use GNAT.Sockets;
   use type Ada.Streams.Stream_Element_Offset;

   Worker_Count : constant := 16;
   Queue_Cap    : constant := 64;

   subtype Queue_Index is Positive range 1 .. Queue_Cap;
   type Socket_Ring is array (Queue_Index) of Socket_Type;

   protected Socket_Queue is
      entry Put (Sock : Socket_Type);
      entry Get (Sock : out Socket_Type);
   private
      Ring  : Socket_Ring := [others => No_Socket];
      Head  : Queue_Index := 1;
      Tail  : Queue_Index := 1;
      Count : Natural     := 0;
   end Socket_Queue;

   protected body Socket_Queue is
      entry Put (Sock : Socket_Type) when Count < Queue_Cap is
      begin
         Ring (Tail) := Sock;
         Tail        := (if Tail = Queue_Cap then 1 else Tail + 1);
         Count       := Count + 1;
      end Put;

      entry Get (Sock : out Socket_Type) when Count > 0 is
      begin
         Sock  := Ring (Head);
         Head  := (if Head = Queue_Cap then 1 else Head + 1);
         Count := Count - 1;
      end Get;
   end Socket_Queue;

   procedure Send_All
     (Sock : Socket_Type;
      Data : Octet_Array;
      Len  : Natural;
      OK   : out Boolean);

   procedure Flush_Outbound
     (Sock     : Socket_Type;
      Sess     : in out Server_Session;
      Sent_Any : out Boolean;
      OK       : out Boolean);

   procedure Handle_Connection (Client_Sock : Socket_Type);

   function Resolve_Host (Host : String) return Inet_Addr_Type;

   procedure Send_All
     (Sock : Socket_Type;
      Data : Octet_Array;
      Len  : Natural;
      OK   : out Boolean)
   is
      use Ada.Streams;
      Buf  : Stream_Element_Array (1 .. Stream_Element_Offset (Len));
      Pos  : Stream_Element_Offset := 1;
      Last : Stream_Element_Offset;
   begin
      if Len = 0 then
         OK := True;
         return;
      end if;

      for I in 1 .. Len loop
         Buf (Stream_Element_Offset (I)) :=
           Stream_Element (Data (Data'First + I - 1));
      end loop;

      while Pos <= Buf'Last loop
         Send_Socket (Sock, Buf (Pos .. Buf'Last), Last);
         if Last < Pos then
            OK := False;
            return;
         end if;
         Pos := Last + 1;
      end loop;
      OK := True;
   exception
      when Socket_Error =>
         OK := False;
   end Send_All;

   procedure Flush_Outbound
     (Sock     : Socket_Type;
      Sess     : in out Server_Session;
      Sent_Any : out Boolean;
      OK       : out Boolean)
   is
      Out_Buf : Octet_Array (1 .. Max_Outbound_Buffer_Size);
      Out_Len : Natural;
      Step_OK : Boolean;
   begin
      Sent_Any := False;
      OK       := True;
      loop
         Take_Outbound (Sess, Out_Buf, Out_Len);
         exit when Out_Len = 0;
         Sent_Any := True;
         Send_All (Sock, Out_Buf, Out_Len, Step_OK);
         if not Step_OK then
            OK := False;
            return;
         end if;
      end loop;
   end Flush_Outbound;

   procedure Handle_Connection (Client_Sock : Socket_Type) is
      use Ada.Streams;
      Sess       : Server_Session;
      Raw_Buf    : Stream_Element_Array (1 .. 4096);
      Last       : Stream_Element_Offset;
      Empty_Data : constant Octet_Array (1 .. 0) := [others => 0];
      Consumed   : Natural;
      Sent_Any   : Boolean;
      Send_OK    : Boolean := True;
   begin
      begin
         Set_Socket_Option
           (Client_Sock, IP_Protocol_For_TCP_Level, (No_Delay, True));
         Set_Socket_Option
           (Client_Sock, Socket_Level, (Receive_Timeout, 2.0));
      exception
         when Socket_Error =>
            null;
      end;

      Initialize_Session (Sess);
      Flush_Outbound (Client_Sock, Sess, Sent_Any, Send_OK);

      Main_Loop :
      while Send_OK and then not Should_Close_Session (Sess) loop
         --  Drain any buffered pipelined frames or flow-controlled responses.
         loop
            exit when not Send_OK or else Should_Close_Session (Sess);
            exit when not Has_Buffered_Input (Sess)
              and then not Has_Pending_Outbound (Sess);
            Feed_Bytes (Sess, Empty_Data, Consumed);
            Flush_Outbound (Client_Sock, Sess, Sent_Any, Send_OK);
            exit when not Sent_Any;
         end loop;

         exit Main_Loop when not Send_OK or else Should_Close_Session (Sess);

         begin
            Receive_Socket (Client_Sock, Raw_Buf, Last);
         exception
            when Socket_Error =>
               exit Main_Loop;
         end;

         exit Main_Loop when Last < Raw_Buf'First;

         declare
            In_Len  : constant Natural := Natural (Last - Raw_Buf'First + 1);
            In_Buf  : Octet_Array (1 .. In_Len);
            Offset  : Natural := 0;
         begin
            for I in 1 .. In_Len loop
               In_Buf (I) := Octet
                 (Raw_Buf
                    (Raw_Buf'First + Stream_Element_Offset (I - 1)));
            end loop;

            while Offset < In_Len
              and then Send_OK
              and then not Should_Close_Session (Sess)
            loop
               Feed_Bytes (Sess, In_Buf (Offset + 1 .. In_Len), Consumed);
               Offset := Offset + Consumed;
               Flush_Outbound (Client_Sock, Sess, Sent_Any, Send_OK);
               exit when Consumed = 0 and then not Sent_Any;
            end loop;
         end;
      end loop Main_Loop;

      if Send_OK then
         Flush_Outbound (Client_Sock, Sess, Sent_Any, Send_OK);
      end if;

      begin
         Shutdown_Socket (Client_Sock, Shut_Write);
         Set_Socket_Option
           (Client_Sock, Socket_Level, (Receive_Timeout, 0.02));
         for J in 1 .. 2 loop
            Receive_Socket (Client_Sock, Raw_Buf, Last);
            exit when Last < Raw_Buf'First;
         end loop;
      exception
         when Socket_Error =>
            null;
      end;

      begin
         Close_Socket (Client_Sock);
      exception
         when Socket_Error =>
            null;
      end;
   end Handle_Connection;

   function Resolve_Host (Host : String) return Inet_Addr_Type is
   begin
      return Inet_Addr (Host);
   exception
      when Socket_Error =>
         return Addresses (Get_Host_By_Name (Host), 1);
   end Resolve_Host;

   task type Connection_Worker is
      pragma Storage_Size (8 * 1024 * 1024);
   end Connection_Worker;

   task body Connection_Worker is
      Client_Sock : Socket_Type;
   begin
      loop
         Socket_Queue.Get (Client_Sock);
         Handle_Connection (Client_Sock);
      end loop;
   end Connection_Worker;

   procedure Run_Server
     (Host : String;
      Port : Positive)
   is
      Workers     : array (1 .. Worker_Count) of Connection_Worker;
      pragma Unreferenced (Workers);
      Server_Sock : Socket_Type;
      Client_Sock : Socket_Type;
      Client_Addr : Sock_Addr_Type;
      Bind_Addr   : Sock_Addr_Type;
   begin
      Bind_Addr :=
        (Family => Family_Inet,
         Addr   => Resolve_Host (Host),
         Port   => Port_Type (Port));

      Create_Socket (Server_Sock);
      Set_Socket_Option (Server_Sock, Socket_Level, (Reuse_Address, True));
      Bind_Socket (Server_Sock, Bind_Addr);
      Listen_Socket (Server_Sock, 128);

      loop
         Accept_Socket (Server_Sock, Client_Sock, Client_Addr);
         Socket_Queue.Put (Client_Sock);
      end loop;
   end Run_Server;

end HTTP2_Webserver.Net;
