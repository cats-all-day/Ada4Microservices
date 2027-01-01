--  Pure SPARK Gold implementation of HTTP2_Webserver.H2_Pool_Machine.

with HTTP2.Frames;
with HTTP2.Settings;
with HTTP2_Webserver.Server_Logic;

package body HTTP2_Webserver.H2_Pool_Machine
  with SPARK_Mode => On
is
   use HTTP2_Webserver.HTTP_Client_Logic;
   use type HTTP_Client.Types.Client_Status;

   function Core_Well_Formed (H : H2_Conn_Core) return Boolean
   is (H.Tx_Sent <= H.Tx_Len
       and then (if H.State in H2C_Open | H2C_Draining
                 then HTTP2.Connection.Connection_Valid (H.Conn)));

   procedure Copy_Field_List_Compact
     (Src : HTTP2.HPACK.Field_List;
      Dst : in out HTTP2.HPACK.Field_List)
   is
   begin
      Dst.Count     := Src.Count;
      Dst.Arena_Len := Src.Arena_Len;
      for I in 1 .. Src.Count loop
         Dst.Spans (I) := Src.Spans (I);
      end loop;
      for I in 1 .. Src.Arena_Len loop
         Dst.Arena (I) := Src.Arena (I);
      end loop;
   end Copy_Field_List_Compact;

   procedure Alloc_Body_Buf
     (Pool : in out Body_Pool_Array;
      Idx  : out Body_Pool_Index)
   is
   begin
      Idx := 0;
      for I in Body_Pool_Slot_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 => Pool (K).In_Use);
         if not Pool (I).In_Use then
            Pool (I).In_Use := True;
            Idx := I;
            return;
         end if;
      end loop;
   end Alloc_Body_Buf;

   procedure Free_Body_Buf
     (Pool : in out Body_Pool_Array;
      Idx  : in out Body_Pool_Index)
   is
   begin
      if Idx > 0 then
         Pool (Idx).In_Use := False;
         Idx := 0;
      end if;
   end Free_Body_Buf;

   procedure Enqueue_Error_Reply
     (Q           : in out Reply_Queue_State;
      HTTP_Conn   : Positive;
      Stream_ID   : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag : Request_Tag_Type;
      Head_Only   : Boolean;
      Timed_Out   : Boolean;
      Err         : HTTP_Client.Types.Client_Status)
   is
      Tail : Positive;
   begin
      if Q.Count >= Max_Reply_Cap then
         return;
      end if;
      Tail := Ring_Push_Slot (Q.Head, Q.Count, Max_Reply_Cap);
      Q.Replies (Tail).Resp_Body_Idx                      := 0;
      Q.Replies (Tail).Meta.HTTP_Conn                     := HTTP_Conn;
      Q.Replies (Tail).Meta.Stream_ID                     := Stream_ID;
      Q.Replies (Tail).Meta.Request_Tag                   := Request_Tag;
      Q.Replies (Tail).Meta.Head_Only                     := Head_Only;
      Q.Replies (Tail).Meta.Outcome.Succeeded             := False;
      Q.Replies (Tail).Meta.Outcome.Timed_Out             := Timed_Out;
      Q.Replies (Tail).Meta.Outcome.Client_Err            := Err;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Status_Code := 200;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Headers.Count     := 0;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Headers.Arena_Len := 0;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Has_Content_Length := False;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Content_Length     := 0;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Is_Chunked         := False;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Connection_Close   := False;
      Q.Replies (Tail).Meta.Resp_Body_Len                 := 0;
      Q.Count := Q.Count + 1;
   end Enqueue_Error_Reply;

   procedure Enqueue_Success_Reply
     (Q             : in out Reply_Queue_State;
      Pool          : in out Body_Pool_Array;
      HTTP_Conn     : Positive;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Resp_Head     : HTTP_Client.Types.Response_Head;
      Resp_Body_Idx : in out Body_Pool_Index;
      Body_Len      : Natural)
   is
      Tail : Positive;
   begin
      if Q.Count >= Max_Reply_Cap then
         Free_Body_Buf (Pool, Resp_Body_Idx);
         return;
      end if;
      Tail := Ring_Push_Slot (Q.Head, Q.Count, Max_Reply_Cap);
      Q.Replies (Tail).Meta.HTTP_Conn   := HTTP_Conn;
      Q.Replies (Tail).Meta.Stream_ID   := Stream_ID;
      Q.Replies (Tail).Meta.Request_Tag := Request_Tag;
      Q.Replies (Tail).Meta.Head_Only   := Head_Only;
      Q.Replies (Tail).Meta.Outcome.Succeeded  := True;
      Q.Replies (Tail).Meta.Outcome.Timed_Out  := False;
      Q.Replies (Tail).Meta.Outcome.Client_Err := HTTP_Client.Types.Status_OK;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Status_Code :=
        Resp_Head.Status_Code;
      Copy_Field_List_Compact
        (Resp_Head.Headers, Q.Replies (Tail).Meta.Outcome.Resp_Head.Headers);
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Has_Content_Length :=
        Resp_Head.Has_Content_Length;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Content_Length :=
        Resp_Head.Content_Length;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Is_Chunked :=
        Resp_Head.Is_Chunked;
      Q.Replies (Tail).Meta.Outcome.Resp_Head.Connection_Close :=
        Resp_Head.Connection_Close;
      Q.Replies (Tail).Meta.Resp_Body_Len := Body_Len;
      if Body_Len > 0 and then Resp_Body_Idx > 0 then
         Q.Replies (Tail).Resp_Body_Idx := Resp_Body_Idx;
         Resp_Body_Idx                  := 0;
      else
         Q.Replies (Tail).Resp_Body_Idx := 0;
         Free_Body_Buf (Pool, Resp_Body_Idx);
      end if;
      Q.Count := Q.Count + 1;
   end Enqueue_Success_Reply;

   procedure Consume_Completed_Reply
     (Q    : in out Reply_Queue_State;
      Pool : in out Body_Pool_Array)
   is
   begin
      if Q.Count = 0 then
         return;
      end if;
      Free_Body_Buf (Pool, Q.Replies (Q.Head).Resp_Body_Idx);
      Q.Head  := Ring_Advance (Q.Head, Max_Reply_Cap);
      Q.Count := Q.Count - 1;
   end Consume_Completed_Reply;

   function Active_Stream_Count (H : H2_Conn_Core) return Natural is
      Cnt : Natural := 0;
   begin
      for I in H2_Stream_Index loop
         pragma Loop_Invariant (Cnt <= I - 1);
         pragma Loop_Invariant
           ((Cnt = 0) =
              (for all K in 1 .. I - 1 => not H.Streams (K).Active));
         if H.Streams (I).Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Active_Stream_Count;

   procedure Find_Stream
     (H     : H2_Conn_Core;
      SID   : HTTP2.Types.Stream_ID;
      Found : out Boolean;
      S_Idx : out H2_Stream_Index)
   is
   begin
      Found := False;
      S_Idx := 1;
      for I in H2_Stream_Index loop
         if H.Streams (I).Active
           and then not H.Streams (I).Queued
           and then HTTP2.Types.Stream_ID (H.Streams (I).H2_Stream) = SID
         then
            Found := True;
            S_Idx := I;
            return;
         end if;
      end loop;
   end Find_Stream;

   procedure Reset_Conn_Core
     (H    : in out H2_Conn_Core;
      Pool : in out Body_Pool_Array)
   is
   begin
      H.State          := H2C_Unused;
      H.Use_TLS        := False;
      H.CA_Len         := 0;
      H.Rx_Len         := 0;
      H.Tx_Len         := 0;
      H.Tx_Sent        := 0;
      H.Next_Stream_ID := 1;
      for I in H2_Stream_Index loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 =>
              not H.Streams (K).Active
              and then H.Streams (K).Req_Body_Idx = 0
              and then H.Streams (K).Resp_Body_Idx = 0
              and then H.Streams (K).Interim_Count = 0
              and then H.Streams (K).Req_Body_Len = 0
              and then H.Streams (K).Resp_Body_Len = 0);
         Free_Body_Buf (Pool, H.Streams (I).Req_Body_Idx);
         Free_Body_Buf (Pool, H.Streams (I).Resp_Body_Idx);
         H.Streams (I).Active        := False;
         H.Streams (I).Queued        := False;
         H.Streams (I).Interim_Count := 0;
         H.Streams (I).Req_Body_Len  := 0;
         H.Streams (I).Resp_Body_Len := 0;
      end loop;
   end Reset_Conn_Core;

   procedure Drain_Conn_Outbound
     (H  : in out H2_Conn_Core;
      OK : out Boolean)
   is
      Tmp    : HTTP2.Types.Octet_Array
        (1 .. HTTP2.Connection.Max_Outbound_Buffer_Size);
      Tmp_L  : Natural;
      Rem_Tx : Natural;
   begin
      if H.State not in H2C_Open | H2C_Draining then
         OK := True;
         return;
      end if;
      HTTP2.Connection.Drain_Outbound (H.Conn, Tmp, Tmp_L);
      if Tmp_L = 0 then
         OK := True;
         return;
      end if;
      Rem_Tx := H.Tx_Len - H.Tx_Sent;
      if H.Tx_Sent > 0 then
         for I in 1 .. Rem_Tx loop
            H.Tx_Buf (I) := H.Tx_Buf (H.Tx_Sent + I);
         end loop;
         H.Tx_Len  := Rem_Tx;
         H.Tx_Sent := 0;
      end if;
      if Tmp_L > H2_Tx_Buf_Cap - H.Tx_Len then
         OK := False;
         return;
      end if;
      for I in 1 .. Tmp_L loop
         H.Tx_Buf (H.Tx_Len + I) := Tmp (I);
      end loop;
      H.Tx_Len := H.Tx_Len + Tmp_L;
      OK       := True;
   end Drain_Conn_Outbound;

   procedure Complete_Stream_Error
     (H         : in out H2_Conn_Core;
      S_Idx     : H2_Stream_Index;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Timed_Out : Boolean;
      Err       : HTTP_Client.Types.Client_Status;
      Close_Now : out Boolean)
   is
      H_Conn : constant Positive := H.Streams (S_Idx).HTTP_Conn;
      SID    : constant HTTP2.Types.Non_Zero_Stream_ID :=
        H.Streams (S_Idx).Req_Stream_ID;
      R_Tag  : constant Request_Tag_Type := H.Streams (S_Idx).Request_Tag;
      H_Only : constant Boolean := H.Streams (S_Idx).Head_Only;
   begin
      Free_Body_Buf (Pool, H.Streams (S_Idx).Req_Body_Idx);
      Free_Body_Buf (Pool, H.Streams (S_Idx).Resp_Body_Idx);
      H.Streams (S_Idx).Active := False;
      H.Streams (S_Idx).Queued := False;
      H.Last_Used              := Now_S;
      Enqueue_Error_Reply (Q, H_Conn, SID, R_Tag, H_Only, Timed_Out, Err);
      Close_Now := (H.State = H2C_Draining
                    and then Active_Stream_Count (H) = 0);
   end Complete_Stream_Error;

   procedure Complete_Stream_Success
     (H         : in out H2_Conn_Core;
      S_Idx     : H2_Stream_Index;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Close_Now : out Boolean)
   is
   begin
      Enqueue_Success_Reply
        (Q             => Q,
         Pool          => Pool,
         HTTP_Conn     => H.Streams (S_Idx).HTTP_Conn,
         Stream_ID     => H.Streams (S_Idx).Req_Stream_ID,
         Request_Tag   => H.Streams (S_Idx).Request_Tag,
         Head_Only     => H.Streams (S_Idx).Head_Only,
         Resp_Head     => H.Streams (S_Idx).Resp_Head,
         Resp_Body_Idx => H.Streams (S_Idx).Resp_Body_Idx,
         Body_Len      => H.Streams (S_Idx).Resp_Body_Len);
      Free_Body_Buf (Pool, H.Streams (S_Idx).Req_Body_Idx);
      Free_Body_Buf (Pool, H.Streams (S_Idx).Resp_Body_Idx);
      H.Streams (S_Idx).Active := False;
      H.Streams (S_Idx).Queued := False;
      H.Last_Used              := Now_S;
      Close_Now := (H.State = H2C_Draining
                    and then Active_Stream_Count (H) = 0);
   end Complete_Stream_Success;

   procedure Fail_All_Streams_And_Reset
     (H    : in out H2_Conn_Core;
      Pool : in out Body_Pool_Array;
      Q    : in out Reply_Queue_State;
      Err  : HTTP_Client.Types.Client_Status)
   is
   begin
      for I in H2_Stream_Index loop
         pragma Loop_Invariant (Core_Well_Formed (H));
         pragma Loop_Invariant (Reply_Queue_Valid (Q));
         if H.Streams (I).Active then
            H.Streams (I).Active := False;
            H.Streams (I).Queued := False;
            Enqueue_Error_Reply
              (Q           => Q,
               HTTP_Conn   => H.Streams (I).HTTP_Conn,
               Stream_ID   => H.Streams (I).Req_Stream_ID,
               Request_Tag => H.Streams (I).Request_Tag,
               Head_Only   => H.Streams (I).Head_Only,
               Timed_Out   => False,
               Err         => Err);
         end if;
      end loop;
      Reset_Conn_Core (H, Pool);
   end Fail_All_Streams_And_Reset;

   procedure Queue_Stream_Request
     (H       : in out H2_Conn_Core;
      S_Idx   : H2_Stream_Index;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
   is
      H2_Fields : HTTP2.HPACK.Field_List;
      Hdr_OK    : Boolean;
      H2_Stat   : HTTP2.Types.Protocol_Status;
      End_Hdr   : constant Boolean := (H.Streams (S_Idx).Req_Body_Len = 0);
      Drain_OK  : Boolean;
      Close_Now : Boolean;
   begin
      Actions := No_Actions;
      if H.State not in H2C_Open | H2C_Draining then
         return;
      end if;
      if H.Next_Stream_ID > HTTP2.Types.Stream_ID'Last - 2 then
         H.State := H2C_Draining;
         return;
      end if;

      if not HTTP_Client.Types.Is_Valid_Request (H.Streams (S_Idx).Req) then
         Complete_Stream_Error
           (H, S_Idx, Pool, Q, Now_S, False,
            HTTP_Client.Types.Status_Invalid_Request, Close_Now);
         Actions.Need_Close_Conn := Close_Now;
         return;
      end if;

      Build_H2_Request_Headers (H.Streams (S_Idx).Req, H2_Fields, Hdr_OK);
      if not Hdr_OK then
         Complete_Stream_Error
           (H, S_Idx, Pool, Q, Now_S, False,
            HTTP_Client.Types.Status_Header_Too_Large, Close_Now);
         Actions.Need_Close_Conn := Close_Now;
         return;
      end if;

      H.Streams (S_Idx).H2_Stream := H.Next_Stream_ID;
      H.Next_Stream_ID            := H.Next_Stream_ID + 2;

      HTTP2.Connection.Queue_Request_Headers
        (Conn        => H.Conn,
         Stream      => H.Streams (S_Idx).H2_Stream,
         Fields      => H2_Fields,
         End_Stream  => End_Hdr,
         Use_Huffman => True,
         Status      => H2_Stat);
      if not HTTP2.Types.Is_OK (H2_Stat) then
         Complete_Stream_Error
           (H, S_Idx, Pool, Q, Now_S, False,
            HTTP_Client.Types.Status_Protocol_Error, Close_Now);
         Actions.Need_Close_Conn := Close_Now;
         return;
      end if;

      if H.Streams (S_Idx).Req_Body_Len > 0
        and then H.Streams (S_Idx).Req_Body_Idx > 0
      then
         HTTP2.Connection.Queue_Data
           (Conn       => H.Conn,
            Stream     => H.Streams (S_Idx).H2_Stream,
            Data       => Pool (H.Streams (S_Idx).Req_Body_Idx).Data
                            (1 .. H.Streams (S_Idx).Req_Body_Len),
            End_Stream => True,
            Status     => H2_Stat);
         Free_Body_Buf (Pool, H.Streams (S_Idx).Req_Body_Idx);
         if not HTTP2.Types.Is_OK (H2_Stat) then
            Complete_Stream_Error
              (H, S_Idx, Pool, Q, Now_S, False,
               HTTP_Client.Types.Status_Protocol_Error, Close_Now);
            Actions.Need_Close_Conn := Close_Now;
            return;
         end if;
      end if;

      H.Streams (S_Idx).Queued := False;
      H.Last_Used              := Now_S;
      Drain_Conn_Outbound (H, Drain_OK);
      if not Drain_OK then
         Actions.Need_Fail_Conn := True;
         Actions.Fail_Err       := HTTP_Client.Types.Status_Buffer_Too_Small;
         return;
      end if;
      Actions.Need_Flush_Tx := (H.Tx_Sent < H.Tx_Len);
   end Queue_Stream_Request;

   procedure Enter_Open
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
   is
      Entries  : constant HTTP2.Settings.Setting_Entry_Array (1 .. 1) :=
        [1 => (ID => HTTP2.Types.Settings_Enable_Push, Value => 0)];
      H2_Stat  : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
      Sub_Act  : H2_Step_Actions;
   begin
      Actions := No_Actions;
      HTTP2.Connection.Initialize_With_Settings
        (H.Conn, HTTP2.Types.Client, Entries, H2_Stat);
      if not HTTP2.Types.Is_OK (H2_Stat) then
         Actions.Need_Fail_Conn := True;
         Actions.Fail_Err       := HTTP_Client.Types.Status_Protocol_Error;
         return;
      end if;

      H.State          := H2C_Open;
      H.Next_Stream_ID := 1;
      H.Rx_Len         := 0;
      H.Tx_Len         := 0;
      H.Tx_Sent        := 0;
      H.Last_Used      := Now_S;

      Drain_Conn_Outbound (H, Drain_OK);
      if not Drain_OK then
         Actions.Need_Fail_Conn := True;
         Actions.Fail_Err       := HTTP_Client.Types.Status_Buffer_Too_Small;
         return;
      end if;

      for I in H2_Stream_Index loop
         pragma Loop_Invariant (Core_Well_Formed (H));
         pragma Loop_Invariant (Reply_Queue_Valid (Q));
         pragma Loop_Invariant (H.Use_TLS = H.Use_TLS'Loop_Entry);
         pragma Loop_Invariant (H.State in H2C_Open | H2C_Draining);
         exit when H.State /= H2C_Open;
         if H.Streams (I).Active and then H.Streams (I).Queued then
            Queue_Stream_Request (H, I, Pool, Q, Now_S, Sub_Act);
            if Sub_Act.Need_Fail_Conn then
               Actions := Sub_Act;
               return;
            end if;
            if Sub_Act.Need_Close_Conn then
               Actions.Need_Close_Conn := True;
               return;
            end if;
            if Sub_Act.Need_Flush_Tx then
               Actions.Need_Flush_Tx := True;
            end if;
         end if;
      end loop;

      if H.State = H2C_Open and then H.Tx_Sent < H.Tx_Len then
         Actions.Need_Flush_Tx := True;
      end if;
   end Enter_Open;

   procedure Append_Rx_Bytes
     (H        : in out H2_Conn_Core;
      Data     : HTTP2.Types.Octet_Array;
      Data_Len : Natural;
      Overflow : out Boolean)
   is
   begin
      if Data_Len > H2_Rx_Buf_Cap - H.Rx_Len then
         Overflow := True;
         return;
      end if;
      for I in 1 .. Data_Len loop
         H.Rx_Buf (H.Rx_Len + I) := Data (Data'First + (I - 1));
      end loop;
      H.Rx_Len := H.Rx_Len + Data_Len;
      Overflow := False;
   end Append_Rx_Bytes;

   procedure Best_Effort_Window_Update
     (Conn    : in out HTTP2.Connection.Connection;
      SID     : HTTP2.Types.Stream_ID;
      Inc     : HTTP2.Types.Window_Increment;
      Updated : in out Boolean)
     with Pre  => HTTP2.Connection.Connection_Valid (Conn),
          Post => HTTP2.Connection.Connection_Valid (Conn);

   procedure Best_Effort_Window_Update
     (Conn    : in out HTTP2.Connection.Connection;
      SID     : HTTP2.Types.Stream_ID;
      Inc     : HTTP2.Types.Window_Increment;
      Updated : in out Boolean)
   is
      Stat : HTTP2.Types.Protocol_Status;
   begin
      HTTP2.Connection.Queue_Window_Update (Conn, SID, Inc, Stat);
      if HTTP2.Types.Is_OK (Stat) then
         Updated := True;
      end if;
   end Best_Effort_Window_Update;

   procedure Handle_Data_Frame
     (H         : in out H2_Conn_Core;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Evt       : HTTP2.Connection.Inbound_Event;
      P_First   : Positive;
      Pay_Len   : Natural;
      Need_Tx   : in out Boolean;
      Close_Now : out Boolean)
     with Pre  => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.State in H2C_Open | H2C_Draining
                  and then P_First <= H2_Rx_Buf_Cap + 1
                  and then Pay_Len <= H2_Rx_Buf_Cap - (P_First - 1),
          Post => Core_Well_Formed (H)
                  and then Reply_Queue_Valid (Q)
                  and then H.Use_TLS = H.Use_TLS'Old
                  and then H.State = H.State'Old;

   procedure Handle_Data_Frame
     (H         : in out H2_Conn_Core;
      Pool      : in out Body_Pool_Array;
      Q         : in out Reply_Queue_State;
      Now_S     : Interfaces.Integer_64;
      Evt       : HTTP2.Connection.Inbound_Event;
      P_First   : Positive;
      Pay_Len   : Natural;
      Need_Tx   : in out Boolean;
      Close_Now : out Boolean)
   is
      S_Found : Boolean;
      S_Idx   : H2_Stream_Index;
   begin
      Close_Now := False;
      if Pay_Len > 0 then
         Best_Effort_Window_Update
           (H.Conn, HTTP2.Types.Connection_Stream_ID,
            HTTP2.Types.Window_Increment (Pay_Len), Need_Tx);
      end if;
      Find_Stream (H, Evt.Stream, S_Found, S_Idx);
      if not S_Found then
         return;
      end if;

      declare
         D_Len : constant Natural := Natural (Evt.Data_Length);
         D_Off : constant Natural := Natural (Evt.Data_Offset);
      begin
         if D_Len > 0
           and then D_Off <= Pay_Len
           and then D_Len <= Pay_Len - D_Off
         then
            if H.Streams (S_Idx).Resp_Body_Idx = 0 then
               Alloc_Body_Buf (Pool, H.Streams (S_Idx).Resp_Body_Idx);
            end if;
            if H.Streams (S_Idx).Resp_Body_Idx = 0 then
               Complete_Stream_Error
                 (H, S_Idx, Pool, Q, Now_S, False,
                  HTTP_Client.Types.Status_Buffer_Too_Small, Close_Now);
               return;
            elsif D_Len >
              HTTP2_Webserver.Config.Max_Outbound_HTTP_Body_Bytes
              - H.Streams (S_Idx).Resp_Body_Len
            then
               Complete_Stream_Error
                 (H, S_Idx, Pool, Q, Now_S, False,
                  HTTP_Client.Types.Status_Body_Too_Large, Close_Now);
               return;
            else
               for I in 0 .. D_Len - 1 loop
                  Pool (H.Streams (S_Idx).Resp_Body_Idx).Data
                    (H.Streams (S_Idx).Resp_Body_Len + 1 + I) :=
                    H.Rx_Buf (P_First + D_Off + I);
               end loop;
               H.Streams (S_Idx).Resp_Body_Len :=
                 H.Streams (S_Idx).Resp_Body_Len + D_Len;
            end if;
         end if;
         if H.Streams (S_Idx).Active then
            if not Evt.End_Stream and then Pay_Len > 0 then
               Best_Effort_Window_Update
                 (H.Conn, H.Streams (S_Idx).H2_Stream,
                  HTTP2.Types.Window_Increment (Pay_Len), Need_Tx);
            end if;
            if Evt.End_Stream then
               Complete_Stream_Success (H, S_Idx, Pool, Q, Now_S, Close_Now);
            end if;
         end if;
      end;
   end Handle_Data_Frame;

   procedure Process_Frames
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
   is
      Pos       : Natural := 0;
      Hdr       : HTTP2.Frames.Frame_Header;
      Evt       : HTTP2.Connection.Inbound_Event;
      Pay_Len   : Natural;
      S_Found   : Boolean;
      S_Idx     : H2_Stream_Index;
      Drain_OK  : Boolean;
      Close_Now : Boolean;
   begin
      Actions := No_Actions;

      while H.State in H2C_Open | H2C_Draining
        and then Pos <= H.Rx_Len
        and then H.Rx_Len - Pos >= HTTP2.Types.Frame_Header_Size
      loop
         pragma Loop_Invariant (Core_Well_Formed (H));
         pragma Loop_Invariant (Reply_Queue_Valid (Q));
         pragma Loop_Invariant (H.Use_TLS = H.Use_TLS'Loop_Entry);
         pragma Loop_Invariant (H.State in H2C_Open | H2C_Draining);
         pragma Loop_Invariant (Pos <= H.Rx_Len);

         Hdr := HTTP2.Frames.Decode_Header
           (H.Rx_Buf (Pos + 1 .. Pos + HTTP2.Types.Frame_Header_Size));
         Pay_Len := Natural (Hdr.Length);
         exit when Pay_Len >
           H.Rx_Len - Pos - HTTP2.Types.Frame_Header_Size;

         declare
            P_First : constant Positive :=
              Pos + HTTP2.Types.Frame_Header_Size + 1;
            P_Last  : constant Natural := P_First + Pay_Len - 1;
         begin
            HTTP2.Connection.Process_Frame
              (H.Conn, Hdr, H.Rx_Buf (P_First .. P_Last), Evt);
            Pos := Pos + HTTP2.Types.Frame_Header_Size + Pay_Len;

            case Evt.Kind is
               when HTTP2.Connection.Event_None
                  | HTTP2.Connection.Event_Settings_Received
                  | HTTP2.Connection.Event_Settings_Ack
                  | HTTP2.Connection.Event_Ping_Received
                  | HTTP2.Connection.Event_Ping_Ack
                  | HTTP2.Connection.Event_Window_Update_Received =>
                  null;

               when HTTP2.Connection.Event_Headers_Received =>
                  Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     declare
                        Hdr_Out : H2_Headers_Outcome;
                     begin
                        if not H.Streams (S_Idx).Got_Headers then
                           Extract_H2_Response_Head
                             (Fields        => Evt.Fields,
                              End_Stream    => Evt.End_Stream,
                              Stream_ID     => H.Streams (S_Idx).H2_Stream,
                              Interim_Count =>
                                H.Streams (S_Idx).Interim_Count,
                              Head          => H.Streams (S_Idx).Resp_Head,
                              Outcome       => Hdr_Out);
                           case Hdr_Out is
                              when H2_Hdr_Invalid =>
                                 Complete_Stream_Error
                                   (H, S_Idx, Pool, Q, Now_S, False,
                                    HTTP_Client.Types.Status_Invalid_Response,
                                    Close_Now);
                                 if Close_Now then
                                    Actions.Need_Close_Conn := True;
                                    return;
                                 end if;
                              when H2_Hdr_Too_Many_Interim =>
                                 Complete_Stream_Error
                                   (H, S_Idx, Pool, Q, Now_S, False,
                                    HTTP_Client.Types.Status_Too_Many_Interim,
                                    Close_Now);
                                 if Close_Now then
                                    Actions.Need_Close_Conn := True;
                                    return;
                                 end if;
                              when H2_Hdr_Interim =>
                                 null;
                              when H2_Hdr_Final =>
                                 H.Streams (S_Idx).Got_Headers := True;
                                 if Evt.End_Stream then
                                    Complete_Stream_Success
                                      (H, S_Idx, Pool, Q, Now_S, Close_Now);
                                    if Close_Now then
                                       Actions.Need_Close_Conn := True;
                                       return;
                                    end if;
                                 end if;
                           end case;
                        elsif Evt.End_Stream then
                           Complete_Stream_Success
                             (H, S_Idx, Pool, Q, Now_S, Close_Now);
                           if Close_Now then
                              Actions.Need_Close_Conn := True;
                              return;
                           end if;
                        end if;
                     end;
                  end if;

               when HTTP2.Connection.Event_Data_Received =>
                  Handle_Data_Frame
                    (H, Pool, Q, Now_S, Evt, P_First, Pay_Len,
                     Actions.Need_Flush_Tx, Close_Now);
                  if Close_Now then
                     Actions.Need_Close_Conn := True;
                     return;
                  end if;

               when HTTP2.Connection.Event_RST_Stream_Received =>
                  Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     Complete_Stream_Error
                       (H, S_Idx, Pool, Q, Now_S, False,
                        HTTP_Client.Types.Status_Stream_Reset, Close_Now);
                     if Close_Now then
                        Actions.Need_Close_Conn := True;
                        return;
                     end if;
                  end if;

               when HTTP2.Connection.Event_Stream_Error =>
                  Find_Stream (H, Evt.Stream, S_Found, S_Idx);
                  if S_Found then
                     Complete_Stream_Error
                       (H, S_Idx, Pool, Q, Now_S, False,
                        HTTP_Client.Types.Status_Protocol_Error, Close_Now);
                     if Close_Now then
                        Actions.Need_Close_Conn := True;
                        return;
                     end if;
                  end if;

               when HTTP2.Connection.Event_GoAway_Received =>
                  H.State := H2C_Draining;
                  for I in H2_Stream_Index loop
                     pragma Loop_Invariant (Core_Well_Formed (H));
                     pragma Loop_Invariant (Reply_Queue_Valid (Q));
                     pragma Loop_Invariant (H.Use_TLS = H.Use_TLS'Loop_Entry);
                     pragma Loop_Invariant (H.State = H2C_Draining);
                     if H.Streams (I).Active
                       and then (H.Streams (I).Queued
                                 or else HTTP2.Types.Stream_ID
                                           (H.Streams (I).H2_Stream) >
                                           Evt.Last_Stream)
                     then
                        Complete_Stream_Error
                          (H, I, Pool, Q, Now_S, False,
                           HTTP_Client.Types.Status_GoAway, Close_Now);
                        Actions.Need_Close_Conn :=
                          Actions.Need_Close_Conn or else Close_Now;
                     end if;
                  end loop;
                  if Active_Stream_Count (H) = 0 then
                     Actions.Need_Invalidate_DNS := True;
                     Actions.Need_Close_Conn     := True;
                     return;
                  end if;

               when HTTP2.Connection.Event_Connection_Error
                  | HTTP2.Connection.Event_Push_Promise_Received =>
                  Actions.Need_Fail_Conn := True;
                  Actions.Fail_Err := HTTP_Client.Types.Status_Protocol_Error;
                  return;
            end case;
         end;
      end loop;

      if H.State in H2C_Open | H2C_Draining then
         if Pos > 0 then
            Server_Logic.Shift_Octets (H.Rx_Buf, H.Rx_Len, Pos);
         end if;

         Drain_Conn_Outbound (H, Drain_OK);
         if not Drain_OK then
            Actions.Need_Fail_Conn := True;
            Actions.Fail_Err       :=
              HTTP_Client.Types.Status_Buffer_Too_Small;
            return;
         end if;
         Actions.Need_Flush_Tx := (H.Tx_Sent < H.Tx_Len);
      end if;
   end Process_Frames;

   procedure Cancel_Streams
     (H         : in out H2_Conn_Core;
      Pool      : in out Body_Pool_Array;
      HTTP_Conn : Positive;
      Match_SID : Boolean;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Need_Tx   : out Boolean)
   is
      RST_Stat : HTTP2.Types.Protocol_Status;
      Drain_OK : Boolean;
   begin
      Need_Tx := False;
      if H.State = H2C_Unused then
         return;
      end if;
      for J in H2_Stream_Index loop
         pragma Loop_Invariant (Core_Well_Formed (H));
         pragma Loop_Invariant (H.Use_TLS = H.Use_TLS'Loop_Entry);
         pragma Loop_Invariant (H.State = H.State'Loop_Entry);
         if H.Streams (J).Active
           and then H.Streams (J).HTTP_Conn = HTTP_Conn
           and then (not Match_SID
                     or else H.Streams (J).Req_Stream_ID = Stream_ID)
         then
            if H.State in H2C_Open | H2C_Draining
              and then not H.Streams (J).Queued
            then
               HTTP2.Connection.Queue_RST_Stream
                 (H.Conn, H.Streams (J).H2_Stream,
                  HTTP2.Types.Err_Cancel, RST_Stat);
               Drain_Conn_Outbound (H, Drain_OK);
               if HTTP2.Types.Is_OK (RST_Stat) and then Drain_OK then
                  Need_Tx := Need_Tx or else H.Tx_Sent < H.Tx_Len;
               end if;
            end if;
            Free_Body_Buf (Pool, H.Streams (J).Req_Body_Idx);
            Free_Body_Buf (Pool, H.Streams (J).Resp_Body_Idx);
            H.Streams (J).Active := False;
            H.Streams (J).Queued := False;
         end if;
      end loop;
   end Cancel_Streams;

   procedure Sweep_Timeouts
     (H       : in out H2_Conn_Core;
      Pool    : in out Body_Pool_Array;
      Q       : in out Reply_Queue_State;
      Now_Ms  : Interfaces.Unsigned_64;
      Now_S   : Interfaces.Integer_64;
      Actions : out H2_Step_Actions)
   is
      Conn_Expired : Boolean := False;
      RST_Stat     : HTTP2.Types.Protocol_Status;
      Drain_OK     : Boolean;
      Close_Now    : Boolean;
   begin
      Actions := No_Actions;
      if H.State = H2C_Unused then
         return;
      end if;

      for J in H2_Stream_Index loop
         pragma Loop_Invariant (Core_Well_Formed (H));
         pragma Loop_Invariant (Reply_Queue_Valid (Q));
         pragma Loop_Invariant (H.Use_TLS = H.Use_TLS'Loop_Entry);
         pragma Loop_Invariant (H.State = H.State'Loop_Entry);
         if H.Streams (J).Active
           and then Server_Logic.Is_Deadline_Expired
                      (True, Now_Ms, H.Streams (J).Deadline_Ms)
         then
            if H.State in H2C_Connecting | H2C_TLS_Handshaking then
               Actions.Need_Invalidate_DNS := True;
               Conn_Expired                := True;
            elsif H.State in H2C_Open | H2C_Draining
              and then not H.Streams (J).Queued
            then
               HTTP2.Connection.Queue_RST_Stream
                 (H.Conn, H.Streams (J).H2_Stream,
                  HTTP2.Types.Err_Cancel, RST_Stat);
               if HTTP2.Types.Is_OK (RST_Stat) then
                  Drain_Conn_Outbound (H, Drain_OK);
                  if Drain_OK and then H.Tx_Sent < H.Tx_Len then
                     Actions.Need_Flush_Tx := True;
                  end if;
               end if;
            end if;
            Complete_Stream_Error
              (H, J, Pool, Q, Now_S, True,
               HTTP_Client.Types.Status_Protocol_Error, Close_Now);
            if Close_Now then
               Actions.Need_Close_Conn := True;
            end if;
         end if;
      end loop;

      if Conn_Expired
        and then H.State in H2C_Connecting | H2C_TLS_Handshaking
        and then Active_Stream_Count (H) = 0
      then
         Actions.Need_Close_Conn := True;
      elsif H.State = H2C_Open
        and then Active_Stream_Count (H) = 0
        and then Is_Idle_Expired (True, Now_S, H.Last_Used, Idle_TTL_S)
      then
         Actions.Need_Close_Conn := True;
      end if;
   end Sweep_Timeouts;

   procedure Init_Stream_Slot
     (H             : in out H2_Conn_Core;
      S_Idx         : H2_Stream_Index;
      HTTP_Conn     : Positive;
      Req_Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Request_Tag   : Request_Tag_Type;
      Head_Only     : Boolean;
      Reused_Conn   : Boolean;
      Req           : HTTP_Client.Types.Request_Spec;
      Req_Body_Idx  : Body_Pool_Index;
      Req_Body_Len  : Natural;
      Deadline_Ms   : Interfaces.Unsigned_64)
   is
   begin
      H.Streams (S_Idx).Active        := True;
      H.Streams (S_Idx).Queued        := True;
      H.Streams (S_Idx).H2_Stream     := 1;
      H.Streams (S_Idx).HTTP_Conn     := HTTP_Conn;
      H.Streams (S_Idx).Req_Stream_ID := Req_Stream_ID;
      H.Streams (S_Idx).Request_Tag   := Request_Tag;
      H.Streams (S_Idx).Head_Only     := Head_Only;
      H.Streams (S_Idx).Reused_Conn   := Reused_Conn;
      H.Streams (S_Idx).Got_Headers   := False;
      H.Streams (S_Idx).Interim_Count := 0;
      H.Streams (S_Idx).Req           := Req;
      H.Streams (S_Idx).Req_Body_Idx  := Req_Body_Idx;
      H.Streams (S_Idx).Req_Body_Len  := Req_Body_Len;
      H.Streams (S_Idx).Resp_Head     := HTTP_Client.Types.Empty_Response_Head;
      H.Streams (S_Idx).Resp_Body_Idx := 0;
      H.Streams (S_Idx).Resp_Body_Len := 0;
      H.Streams (S_Idx).Deadline_Ms   := Deadline_Ms;
   end Init_Stream_Slot;

   procedure Init_New_Conn_Core
     (H       : in out H2_Conn_Core;
      Host    : HTTP_Client.Types.Bounded_Host;
      Port    : HTTP_Client.Types.Port_Number;
      Use_TLS : Boolean;
      CA_File : String;
      Now_S   : Interfaces.Integer_64)
   is
   begin
      H.State          := H2C_Unused;
      H.Host           := Host;
      H.Port           := Port;
      H.Use_TLS        := Use_TLS;
      H.CA_File        := [others => ' '];
      H.CA_Len         := CA_File'Length;
      if CA_File'Length > 0 then
         H.CA_File (1 .. CA_File'Length) := CA_File;
      end if;
      H.Rx_Len         := 0;
      H.Tx_Len         := 0;
      H.Tx_Sent        := 0;
      H.Next_Stream_ID := 1;
      H.Last_Used      := Now_S;
   end Init_New_Conn_Core;

   procedure Set_Pre_Open_State
     (H     : in out H2_Conn_Core;
      State : HTTP_Client_Logic.H2_Conn_State)
   is
   begin
      H.State := State;
   end Set_Pre_Open_State;

   procedure Advance_Tx_Sent
     (H    : in out H2_Conn_Core;
      Sent : Natural)
   is
   begin
      H.Tx_Sent := H.Tx_Sent + Sent;
      if H.Tx_Sent >= H.Tx_Len then
         H.Tx_Len  := 0;
         H.Tx_Sent := 0;
      end if;
   end Advance_Tx_Sent;

end HTTP2_Webserver.H2_Pool_Machine;
