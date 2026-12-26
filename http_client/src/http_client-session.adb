--  Implementation of HTTP_Client.Session.

package body HTTP_Client.Session
  with SPARK_Mode => On
is
   procedure Initialize
     (Exch   : out Client_Exchange;
      Proto  : Protocol_Version;
      Status : out Client_Status)
   is
      H2_Stat : Client_Status;
   begin
      Exch.Proto        := Proto;
      Exch.State        := Session_Idle;
      Exch.Error_Status := Status_OK;
      HTTP_Client.HTTP1.Initialize (Exch.H1, Method_GET);
      HTTP_Client.HTTP2_Adapter.Initialize (Exch.H2, H2_Stat);

      if Proto = Proto_HTTP_2 and then H2_Stat /= Status_OK then
         Exch.State        := Session_Error;
         Exch.Error_Status := H2_Stat;
         Status            := H2_Stat;
      else
         Status := Status_OK;
      end if;
   end Initialize;

   procedure Begin_Request
     (Exch     : in out Client_Exchange;
      Req      : Request_Spec;
      Req_Body : Octet_Array;
      Out_Buf  : out Octet_Array;
      Out_Len  : out Natural;
      Status   : out Client_Status)
   is
      Head_Len : Natural;
      Sub_Stat : Client_Status;
   begin
      Out_Buf := [others => 0];
      Out_Len := 0;

      if Exch.State /= Session_Idle then
         Status := Status_Invalid_Request;
         return;
      end if;

      if Req.Body_Len /= Req_Body'Length then
         Exch.State        := Session_Error;
         Exch.Error_Status := Status_Invalid_Request;
         Status            := Status_Invalid_Request;
         return;
      end if;

      if Exch.Proto = Proto_HTTP_1_1 then
         HTTP_Client.HTTP1.Initialize (Exch.H1, Req.Method);
         HTTP_Client.HTTP1.Encode_Request_Head
           (Req     => Req,
            Out_Buf => Out_Buf,
            Out_Len => Head_Len,
            Status  => Sub_Stat);
         if Sub_Stat /= Status_OK then
            Exch.State        := Session_Error;
            Exch.Error_Status := Sub_Stat;
            Status            := Sub_Stat;
            return;
         end if;

         if Req_Body'Length > Out_Buf'Length - Head_Len then
            Exch.State        := Session_Error;
            Exch.Error_Status := Status_Buffer_Too_Small;
            Status            := Status_Buffer_Too_Small;
            return;
         end if;

         for I in 0 .. Req_Body'Length - 1 loop
            pragma Loop_Invariant (Head_Len <= Out_Buf'Length);
            Out_Buf (Out_Buf'First + Head_Len + I) :=
              Req_Body (Req_Body'First + I);
         end loop;

         Out_Len    := Head_Len + Req_Body'Length;
         Exch.State := Session_Active;
         Status     := Status_OK;
      else
         HTTP_Client.HTTP2_Adapter.Start_Request
           (Exch     => Exch.H2,
            Req      => Req,
            Req_Body => Req_Body,
            Status   => Sub_Stat);
         if Sub_Stat /= Status_OK then
            Exch.State        := Session_Error;
            Exch.Error_Status := Sub_Stat;
            Status            := Sub_Stat;
            return;
         end if;

         HTTP_Client.HTTP2_Adapter.Drain_Outbound
           (Exch    => Exch.H2,
            Out_Buf => Out_Buf,
            Out_Len => Out_Len);
         Exch.State := Session_Active;
         Status     := Status_OK;
      end if;
   end Begin_Request;

   procedure Feed_Response
     (Exch     : in out Client_Exchange;
      Input    : Octet_Array;
      Body_Buf : in out Octet_Array;
      Body_Len : in out Natural;
      Out_Buf  : out Octet_Array;
      Out_Len  : out Natural;
      Status   : out Client_Status)
   is
      Consumed : Natural;
      Sub_Stat : Client_Status;
   begin
      Out_Buf := [others => 0];
      Out_Len := 0;

      if Exch.State = Session_Complete then
         Status := Status_OK;
         return;
      elsif Exch.State = Session_Error then
         Status := Exch.Error_Status;
         return;
      elsif Exch.State = Session_Idle then
         Status := Status_Invalid_Request;
         return;
      end if;

      if Exch.Proto = Proto_HTTP_1_1 then
         HTTP_Client.HTTP1.Feed
           (P        => Exch.H1,
            Input    => Input,
            Body_Buf => Body_Buf,
            Body_Len => Body_Len,
            Consumed => Consumed,
            Status   => Sub_Stat);
         pragma Unreferenced (Consumed);
      else
         HTTP_Client.HTTP2_Adapter.Feed_Bytes
           (Exch     => Exch.H2,
            Input    => Input,
            Body_Buf => Body_Buf,
            Body_Len => Body_Len,
            Status   => Sub_Stat);
         HTTP_Client.HTTP2_Adapter.Drain_Outbound
           (Exch    => Exch.H2,
            Out_Buf => Out_Buf,
            Out_Len => Out_Len);
      end if;

      if Sub_Stat = Status_OK then
         Exch.State := Session_Complete;
      elsif Sub_Stat /= Status_Need_More_Data then
         Exch.State        := Session_Error;
         Exch.Error_Status := Sub_Stat;
      end if;
      Status := Sub_Stat;
   end Feed_Response;

   procedure Feed_EOF
     (Exch   : in out Client_Exchange;
      Status : out Client_Status)
   is
      Sub_Stat : Client_Status;
   begin
      if Exch.State = Session_Complete then
         Status := Status_OK;
         return;
      elsif Exch.State = Session_Error then
         Status := Exch.Error_Status;
         return;
      elsif Exch.State = Session_Idle then
         Status := Status_Invalid_Request;
         return;
      end if;

      if Exch.Proto = Proto_HTTP_1_1 then
         HTTP_Client.HTTP1.Feed_EOF (Exch.H1, Sub_Stat);
         if Sub_Stat = Status_OK then
            Exch.State := Session_Complete;
         else
            Exch.State        := Session_Error;
            Exch.Error_Status := Sub_Stat;
         end if;
         Status := Sub_Stat;
      else
         Exch.State        := Session_Error;
         Exch.Error_Status := Status_Invalid_Response;
         Status            := Status_Invalid_Response;
      end if;
   end Feed_EOF;

end HTTP_Client.Session;
