--  Pure SPARK Gold implementation of HTTP2_Webserver.PG_Core.

with PG_Wire.Codec;
with PG_Wire.Frontend;
with PG_Wire.Backend;
with PG_Pooler.Wire;
with HTTP2_Webserver.App;
with HTTP2_Webserver.HTTP_Client_Logic;
with HTTP2_Webserver.Server_Logic;

package body HTTP2_Webserver.PG_Core
  with SPARK_Mode => On
is
   use HTTP2_Webserver.PG_Logic;
   use type HTTP2.Types.Stream_ID;
   use type PG_Wire.Types.Error_Kind;
   use type PG_Wire.Backend.Backend_Message_Kind;
   use type PG_Pooler.Wire.Frontend_Message_Kind;
   use type PG_Pooler.Types.Client_State;

   function Core_Valid (Core : PG_Core_State) return Boolean
   is (PG_Pooler.Pool.Pool_Invariant (Core.Pool));

   procedure Set_Backend_State
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      State : HTTP2_Webserver.PG_Logic.Backend_Slot_State)
   is
   begin
      Core.Backends (B_Idx).State := State;
   end Set_Backend_State;

   procedure Reset_Backend_Buffers
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index)
   is
   begin
      Core.Backends (B_Idx).Rx_Len := 0;
      Core.Backends (B_Idx).Tx_Len := 0;
   end Reset_Backend_Buffers;

   procedure Append_Backend_Rx
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      Chunk : PG_Wire.Types.Octet_Array;
      Len   : Natural)
   is
      Old_Len : constant PG_Buf_Len_Type := Core.Backends (B_Idx).Rx_Len;
   begin
      for I in 1 .. Len loop
         pragma Loop_Invariant (Core_Valid (Core));
         pragma Loop_Invariant (Core.Backends (B_Idx).Rx_Len = Old_Len);
         Core.Backends (B_Idx).Rx_Buf (Old_Len + I) :=
           Chunk (Chunk'First + (I - 1));
      end loop;
      Core.Backends (B_Idx).Rx_Len := Old_Len + Len;
   end Append_Backend_Rx;

   procedure Find_Backend_By_Server
     (Core  : PG_Core_State;
      S_Id  : PG_Pooler.Types.Server_Id;
      Found : out Boolean;
      B_Idx : out Backend_Index);

   procedure Find_Query_By_Client
     (Core  : PG_Core_State;
      C_Id  : PG_Pooler.Types.Client_Id;
      Found : out Boolean;
      Q_Idx : out Query_Index);

   procedure Find_Tx_Slot
     (Core      : PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : out Boolean;
      Q_Idx     : out Query_Index);

   procedure Find_Backend_By_Server
     (Core  : PG_Core_State;
      S_Id  : PG_Pooler.Types.Server_Id;
      Found : out Boolean;
      B_Idx : out Backend_Index)
   is
   begin
      Found := False;
      B_Idx := 1;
      for I in Backend_Index loop
         if Core.Backends (I).Registered
           and then Core.Backends (I).Pool_Server = S_Id
         then
            Found := True;
            B_Idx := I;
            return;
         end if;
      end loop;
   end Find_Backend_By_Server;

   procedure Find_Query_By_Client
     (Core  : PG_Core_State;
      C_Id  : PG_Pooler.Types.Client_Id;
      Found : out Boolean;
      Q_Idx : out Query_Index)
   is
   begin
      Found := False;
      Q_Idx := 1;
      for I in Query_Index loop
         if Core.Queries (I).Active
           and then Core.Queries (I).Registered
           and then Core.Queries (I).PG_Client = C_Id
         then
            Found := True;
            Q_Idx := I;
            return;
         end if;
      end loop;
   end Find_Query_By_Client;

   procedure Find_Tx_Slot
     (Core      : PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Found     : out Boolean;
      Q_Idx     : out Query_Index)
   is
   begin
      Found := False;
      Q_Idx := 1;
      for I in Query_Index loop
         if Core.Queries (I).Active
           and then Core.Queries (I).In_Tx
           and then not Core.Queries (I).Orphaned
           and then Core.Queries (I).HTTP_Conn = HTTP_Conn
           and then Core.Queries (I).Stream_ID = Stream_ID
         then
            Found := True;
            Q_Idx := I;
            return;
         end if;
      end loop;
   end Find_Tx_Slot;

   procedure Initialize_Core
     (Core     : out PG_Core_State;
      Pool_Cfg : PG_Pooler.Types.Pool_Config)
   is
      Default_SCRAM : PG_Wire.Auth.SCRAM_Client_State;
      Init_Sess     : PG_Wire.Session.Session_State;
   begin
      PG_Pooler.Pool.Initialize (Core.Pool, Pool_Cfg);
      PG_Wire.Session.Initialize (Init_Sess);
      for I in DB_Resp_Pool_Slot_ID loop
         Core.Resp_Pool (I) := (In_Use => False, Data => [others => 0]);
      end loop;
      for I in Backend_Index loop
         Core.Backends (I) :=
           (State       => Slot_Disconnected,
            Wire_Sess   => Init_Sess,
            SCRAM       => Default_SCRAM,
            Pool_Server => 1,
            Registered  => False,
            Rx_Buf      => [others => 0],
            Rx_Len      => 0,
            Tx_Buf      => [others => 0],
            Tx_Len      => 0);
      end loop;
      for I in Query_Index loop
         Core.Queries (I) :=
           (Active            => False,
            Orphaned          => False,
            Registered        => False,
            In_Tx             => False,
            Waiting_Reply     => False,
            PG_Client         => 1,
            HTTP_Conn         => 1,
            Stream_ID         => 1,
            Query_Tag         => 0,
            Head_Only         => False,
            Req_Buf           => [others => 0],
            Req_Len           => 0,
            Req_Offset        => 0,
            Resp_Pool_Idx     => 0,
            Resp_Len          => 0,
            Resp_Overflow     => False,
            Query_Deadline_Ms => 0,
            Tx_Deadline_Ms    => 0);
      end loop;
      for I in Reply_Slot_Index loop
         Core.Reply_Q.Replies (I) :=
           (Meta =>
              (HTTP_Conn      => 1,
               Stream_ID      => 1,
               Query_Tag      => 0,
               Head_Only      => False,
               Service_Error  => False,
               In_Transaction => False,
               Tx_Failed      => False,
               HTTP_Status    =>
                 HTTP2_Router.Types.Status_503_Service_Unavailable,
               Error_Code     => [others => ' '],
               Error_Len      => 0,
               Resp_Len       => 0),
            Resp_Pool_Idx => 0);
      end loop;
      Core.Reply_Q.Head  := 1;
      Core.Reply_Q.Tail  := 1;
      Core.Reply_Q.Count := 0;
   end Initialize_Core;

   procedure Alloc_Resp_Buf
     (Pool : in out DB_Resp_Pool_Array;
      Idx  : out DB_Resp_Pool_Index)
   is
   begin
      Idx := 0;
      for I in DB_Resp_Pool_Slot_ID loop
         pragma Loop_Invariant
           (for all K in 1 .. I - 1 => Pool (K).In_Use);
         if not Pool (I).In_Use then
            Pool (I).In_Use := True;
            Idx := I;
            return;
         end if;
      end loop;
   end Alloc_Resp_Buf;

   procedure Free_Resp_Buf
     (Pool : in out DB_Resp_Pool_Array;
      Idx  : in out DB_Resp_Pool_Index)
   is
   begin
      if Idx > 0 then
         Pool (Idx).In_Use := False;
         Idx := 0;
      end if;
   end Free_Resp_Buf;

   procedure Enqueue_Error_Reply
     (Q         : in out Reply_Queue_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag : Query_Tag_Type;
      Head_Only : Boolean;
      Status    : HTTP2_Router.Types.HTTP_Status_Code;
      Code      : String)
   is
      N : constant Error_Code_Len_Type := Natural'Min (Code'Length, 32);
   begin
      if Q.Count = Max_Reply_Cap then
         return;
      end if;

      Q.Replies (Q.Tail).Resp_Pool_Idx       := 0;
      Q.Replies (Q.Tail).Meta.HTTP_Conn      := HTTP_Conn;
      Q.Replies (Q.Tail).Meta.Stream_ID      := Stream_ID;
      Q.Replies (Q.Tail).Meta.Query_Tag      := Query_Tag;
      Q.Replies (Q.Tail).Meta.Head_Only      := Head_Only;
      Q.Replies (Q.Tail).Meta.Service_Error  := True;
      Q.Replies (Q.Tail).Meta.In_Transaction := False;
      Q.Replies (Q.Tail).Meta.Tx_Failed      := False;
      Q.Replies (Q.Tail).Meta.HTTP_Status    := Status;
      Q.Replies (Q.Tail).Meta.Error_Code     := [others => ' '];
      Q.Replies (Q.Tail).Meta.Error_Len      := N;
      for I in 0 .. N - 1 loop
         Q.Replies (Q.Tail).Meta.Error_Code (1 + I) :=
           Code (Code'First + I);
      end loop;
      Q.Replies (Q.Tail).Meta.Resp_Len := 0;

      Q.Tail  := HTTP_Client_Logic.Ring_Advance (Q.Tail, Max_Reply_Cap);
      Q.Count := Q.Count + 1;
   end Enqueue_Error_Reply;

   procedure Enqueue_Success_Reply
     (Core           : in out PG_Core_State;
      Q_Idx          : Query_Index;
      In_Transaction : Boolean := False;
      Tx_Failed      : Boolean := False)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   procedure Enqueue_Success_Reply
     (Core           : in out PG_Core_State;
      Q_Idx          : Query_Index;
      In_Transaction : Boolean := False;
      Tx_Failed      : Boolean := False)
   is
   begin
      if Core.Queries (Q_Idx).Orphaned
        or else Core.Reply_Q.Count = Max_Reply_Cap
      then
         Free_Resp_Buf (Core.Resp_Pool, Core.Queries (Q_Idx).Resp_Pool_Idx);
         return;
      end if;

      if Core.Queries (Q_Idx).Resp_Overflow then
         Free_Resp_Buf (Core.Resp_Pool, Core.Queries (Q_Idx).Resp_Pool_Idx);
         Enqueue_Error_Reply
           (Core.Reply_Q,
            Core.Queries (Q_Idx).HTTP_Conn,
            Core.Queries (Q_Idx).Stream_ID,
            Core.Queries (Q_Idx).Query_Tag,
            Core.Queries (Q_Idx).Head_Only,
            HTTP2_Router.Types.Status_500_Internal_Server_Error,
            "db_response_too_large");
         return;
      end if;

      declare
         T : constant Reply_Slot_Index := Core.Reply_Q.Tail;
      begin
         Core.Reply_Q.Replies (T).Meta.HTTP_Conn :=
           Core.Queries (Q_Idx).HTTP_Conn;
         Core.Reply_Q.Replies (T).Meta.Stream_ID :=
           Core.Queries (Q_Idx).Stream_ID;
         Core.Reply_Q.Replies (T).Meta.Query_Tag :=
           Core.Queries (Q_Idx).Query_Tag;
         Core.Reply_Q.Replies (T).Meta.Head_Only :=
           Core.Queries (Q_Idx).Head_Only;
         Core.Reply_Q.Replies (T).Meta.Service_Error  := False;
         Core.Reply_Q.Replies (T).Meta.In_Transaction := In_Transaction;
         Core.Reply_Q.Replies (T).Meta.Tx_Failed      := Tx_Failed;
         Core.Reply_Q.Replies (T).Meta.HTTP_Status    :=
           HTTP2_Router.Types.Status_200_OK;
         Core.Reply_Q.Replies (T).Meta.Error_Len      := 0;
         Core.Reply_Q.Replies (T).Meta.Resp_Len       :=
           Core.Queries (Q_Idx).Resp_Len;
         if Core.Queries (Q_Idx).Resp_Len > 0
           and then Core.Queries (Q_Idx).Resp_Pool_Idx > 0
         then
            Core.Reply_Q.Replies (T).Resp_Pool_Idx :=
              Core.Queries (Q_Idx).Resp_Pool_Idx;
            Core.Queries (Q_Idx).Resp_Pool_Idx := 0;
         else
            Core.Reply_Q.Replies (T).Resp_Pool_Idx := 0;
            Free_Resp_Buf (Core.Resp_Pool, Core.Queries (Q_Idx).Resp_Pool_Idx);
         end if;
      end;

      Core.Reply_Q.Tail :=
        HTTP_Client_Logic.Ring_Advance (Core.Reply_Q.Tail, Max_Reply_Cap);
      Core.Reply_Q.Count := Core.Reply_Q.Count + 1;
   end Enqueue_Success_Reply;

   procedure Consume_Completed_Reply
     (Q    : in out Reply_Queue_State;
      Pool : in out DB_Resp_Pool_Array)
   is
   begin
      if Q.Count = 0 then
         return;
      end if;
      Free_Resp_Buf (Pool, Q.Replies (Q.Head).Resp_Pool_Idx);
      Q.Head  := HTTP_Client_Logic.Ring_Advance (Q.Head, Max_Reply_Cap);
      Q.Count := Q.Count - 1;
   end Consume_Completed_Reply;

   function In_Flight_Count (Core : PG_Core_State) return Natural is
      Count : Natural := Core.Reply_Q.Count;
   begin
      for I in Query_Index loop
         pragma Loop_Invariant (Count <= Max_Reply_Cap + (I - 1));
         if Core.Queries (I).Active and then not Core.Queries (I).Orphaned then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end In_Flight_Count;

   procedure Append_Backend_Rx
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
   is
      L : Natural := Core.Backends (B_Idx).Rx_Len;
   begin
      Append_PG_Bytes (Core.Backends (B_Idx).Rx_Buf, L, Data, Data_Len, OK);
      Core.Backends (B_Idx).Rx_Len := L;
   end Append_Backend_Rx;

   procedure Append_Backend_Tx
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      Data     : PG_Wire.Types.Octet_Array;
      Data_Len : Natural;
      OK       : out Boolean)
   is
      L : Natural := Core.Backends (B_Idx).Tx_Len;
   begin
      Append_PG_Bytes (Core.Backends (B_Idx).Tx_Buf, L, Data, Data_Len, OK);
      Core.Backends (B_Idx).Tx_Len := L;
   end Append_Backend_Tx;

   procedure Consume_Backend_Tx
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index;
      Sent  : Natural)
   is
      L : Natural := Core.Backends (B_Idx).Tx_Len;
   begin
      Shift_PG_Bytes (Core.Backends (B_Idx).Tx_Buf, L, Sent);
      Core.Backends (B_Idx).Tx_Len := L;
   end Consume_Backend_Tx;

   procedure Prepare_Startup_Packet
     (Core     : in out PG_Core_State;
      B_Idx    : Backend_Index;
      User     : PG_Wire.Types.Octet_Array;
      Database : PG_Wire.Types.Octet_Array;
      OK       : out Boolean)
   is
      Pkt    : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      Last   : PG_Wire.Types.Byte_Count;
      W_Stat : PG_Wire.Types.Wire_Status;
      App_OK : Boolean;
   begin
      OK := False;
      PG_Wire.Session.Initialize (Core.Backends (B_Idx).Wire_Sess);
      PG_Wire.Session.Send_Simple_Startup
        (State            => Core.Backends (B_Idx).Wire_Sess,
         User             => User,
         Database         => Database,
         Application_Name => PG_Wire.Types.From_String ("ada4microservices"),
         Output           => Pkt,
         Last             => Last,
         Status           => W_Stat,
         Version          => PG_Wire.Types.Protocol_Version_3_2);
      if not PG_Wire.Types.Is_OK (W_Stat) then
         return;
      end if;

      Append_Backend_Tx (Core, B_Idx, Pkt, Last, App_OK);
      if not App_OK then
         return;
      end if;

      Core.Backends (B_Idx).State := Slot_Authenticating;
      OK := True;
   end Prepare_Startup_Packet;

   procedure Reset_Query_Slot_Fields
     (Core  : in out PG_Core_State;
      Q_Idx : Query_Index)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core)
                  and then not Core.Queries (Q_Idx).Active
                  and then Core.Queries (Q_Idx).Resp_Pool_Idx = 0;

   procedure Reset_Query_Slot_Fields
     (Core  : in out PG_Core_State;
      Q_Idx : Query_Index)
   is
   begin
      Free_Resp_Buf (Core.Resp_Pool, Core.Queries (Q_Idx).Resp_Pool_Idx);
      Core.Queries (Q_Idx).Active            := False;
      Core.Queries (Q_Idx).Orphaned          := False;
      Core.Queries (Q_Idx).In_Tx             := False;
      Core.Queries (Q_Idx).Waiting_Reply     := False;
      Core.Queries (Q_Idx).Req_Len           := 0;
      Core.Queries (Q_Idx).Req_Offset        := 0;
      Core.Queries (Q_Idx).Resp_Len          := 0;
      Core.Queries (Q_Idx).Resp_Overflow     := False;
      Core.Queries (Q_Idx).Query_Deadline_Ms := 0;
      Core.Queries (Q_Idx).Tx_Deadline_Ms    := 0;
   end Reset_Query_Slot_Fields;

   procedure Free_Query_Slot
     (Core                : in out PG_Core_State;
      Q_Idx               : Query_Index;
      Send_Cancel         : Boolean;
      Immediate_Reconnect : Boolean;
      Actions             : in out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core)
                  and then not Core.Queries (Q_Idx).Active
                  and then Core.Queries (Q_Idx).Resp_Pool_Idx = 0;

   procedure Free_Query_Slot
     (Core                : in out PG_Core_State;
      Q_Idx               : Query_Index;
      Send_Cancel         : Boolean;
      Immediate_Reconnect : Boolean;
      Actions             : in out PG_Action_Set)
   is
      Tainted : Boolean;
      S_Id    : PG_Pooler.Types.Server_Id;
      B_Found : Boolean;
      B_Idx   : Backend_Index;
   begin
      if Core.Queries (Q_Idx).Registered then
         PG_Pooler.Pool.Disconnect_Client
           (Core.Pool, Core.Queries (Q_Idx).PG_Client, Tainted, S_Id);
         Core.Queries (Q_Idx).Registered := False;
         if Tainted then
            Find_Backend_By_Server (Core, S_Id, B_Found, B_Idx);
            if B_Found then
               if Send_Cancel then
                  Actions.Cancel_Backend (B_Idx) := True;
               end if;
               Actions.Drop_Backend (B_Idx) := True;
               if Immediate_Reconnect then
                  Actions.Immediate_Reconn (B_Idx) := True;
               end if;
            end if;
         end if;
      end if;
      Reset_Query_Slot_Fields (Core, Q_Idx);
   end Free_Query_Slot;

   procedure Handle_Backend_Dropped
     (Core  : in out PG_Core_State;
      B_Idx : Backend_Index)
   is
      Has_C   : Boolean;
      C_Id    : PG_Pooler.Types.Client_Id;
      Q_Found : Boolean;
      Q_Idx   : Query_Index;
      Tainted : Boolean;
      Dummy_S : PG_Pooler.Types.Server_Id;
   begin
      if Core.Backends (B_Idx).Registered then
         PG_Pooler.Pool.Disconnect_Server
           (Core.Pool, Core.Backends (B_Idx).Pool_Server, Has_C, C_Id);
         Core.Backends (B_Idx).Registered := False;
         if Has_C then
            Find_Query_By_Client (Core, C_Id, Q_Found, Q_Idx);
            if Q_Found then
               if not Core.Queries (Q_Idx).Orphaned then
                  Enqueue_Error_Reply
                    (Core.Reply_Q,
                     Core.Queries (Q_Idx).HTTP_Conn,
                     Core.Queries (Q_Idx).Stream_ID,
                     Core.Queries (Q_Idx).Query_Tag,
                     Core.Queries (Q_Idx).Head_Only,
                     HTTP2_Router.Types.Status_503_Service_Unavailable,
                     "db_backend_disconnected");
               end if;
               if Core.Queries (Q_Idx).Registered then
                  PG_Pooler.Pool.Disconnect_Client
                    (Core.Pool, Core.Queries (Q_Idx).PG_Client,
                     Tainted, Dummy_S);
                  Core.Queries (Q_Idx).Registered := False;
                  if Tainted then
                     Core.Queries (Q_Idx).Orphaned := False;
                  end if;
               end if;
               Reset_Query_Slot_Fields (Core, Q_Idx);
            end if;
         end if;
      end if;

      Core.Backends (B_Idx).Registered := False;
      Core.Backends (B_Idx).State      := Slot_Disconnected;
      Core.Backends (B_Idx).Rx_Len     := 0;
      Core.Backends (B_Idx).Tx_Len     := 0;
   end Handle_Backend_Dropped;

   procedure Pump_Client_Frames
     (Core    : in out PG_Core_State;
      Q_Idx   : Query_Index;
      Actions : in out PG_Action_Set)
     with Pre  => Core_Valid (Core),
          Post => Core_Valid (Core);

   procedure Pump_Client_Frames
     (Core    : in out PG_Core_State;
      Q_Idx   : Query_Index;
      Actions : in out PG_Action_Set)
   is
      Kind    : PG_Pooler.Wire.Frontend_Message_Kind;
      Hdr     : PG_Wire.Codec.Message_Header;
      W_Stat  : PG_Wire.Types.Wire_Status;
      Res     : PG_Pooler.Types.Client_Step_Result;
      B_Found : Boolean;
      B_Idx   : Backend_Index;
      App_OK  : Boolean;
   begin
      while Core.Queries (Q_Idx).Active
        and then Core.Queries (Q_Idx).Registered
        and then Core.Queries (Q_Idx).Req_Offset < Core.Queries (Q_Idx).Req_Len
      loop
         pragma Loop_Invariant (Core_Valid (Core));
         declare
            Frame_Start : constant Positive :=
              Core.Queries (Q_Idx).Req_Offset + 1;
            Req_End     : constant DB_Query_Len_Type :=
              Core.Queries (Q_Idx).Req_Len;
         begin
            PG_Pooler.Wire.Inspect_Frontend_Frame
              (Core.Queries (Q_Idx).Req_Buf (Frame_Start .. Req_End),
               Kind, Hdr, W_Stat);
            if not PG_Wire.Types.Is_OK (W_Stat)
              or else Kind = PG_Pooler.Wire.FMsg_Unknown
              or else Hdr.Total_Size = 0
              or else Hdr.Total_Size > Req_End - Frame_Start + 1
            then
               if not Core.Queries (Q_Idx).Orphaned then
                  Enqueue_Error_Reply
                    (Core.Reply_Q,
                     Core.Queries (Q_Idx).HTTP_Conn,
                     Core.Queries (Q_Idx).Stream_ID,
                     Core.Queries (Q_Idx).Query_Tag,
                     Core.Queries (Q_Idx).Head_Only,
                     HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_frame_invalid");
               end if;
               Free_Query_Slot (Core, Q_Idx, False, False, Actions);
               return;
            end if;

            declare
               Frame_End : constant Positive :=
                 Frame_Start + Hdr.Total_Size - 1;
            begin
               PG_Pooler.Pool.On_Client_Frame
                 (Core.Pool, Core.Queries (Q_Idx).PG_Client,
                  Core.Queries (Q_Idx).Req_Buf (Frame_Start .. Frame_End),
                  Res);

               case Res.Action is
                  when PG_Pooler.Types.Client_Act_Forward_To_Server =>
                     Find_Backend_By_Server
                       (Core, Res.Target_Server, B_Found, B_Idx);
                     if not B_Found then
                        if not Core.Queries (Q_Idx).Orphaned then
                           Enqueue_Error_Reply
                             (Core.Reply_Q,
                              Core.Queries (Q_Idx).HTTP_Conn,
                              Core.Queries (Q_Idx).Stream_ID,
                              Core.Queries (Q_Idx).Query_Tag,
                              Core.Queries (Q_Idx).Head_Only,
                              HTTP2_Router.Types
                                .Status_503_Service_Unavailable,
                              "db_backend_missing");
                        end if;
                        Free_Query_Slot (Core, Q_Idx, False, False, Actions);
                        return;
                     end if;
                     declare
                        Tx_L : Natural := Core.Backends (B_Idx).Tx_Len;
                     begin
                        Append_PG_Bytes
                          (Core.Backends (B_Idx).Tx_Buf, Tx_L,
                           Core.Queries (Q_Idx).Req_Buf
                             (Frame_Start .. Frame_End),
                           Hdr.Total_Size, App_OK);
                        Core.Backends (B_Idx).Tx_Len := Tx_L;
                     end;
                     if not App_OK then
                        Actions.Drop_Backend (B_Idx) := True;
                        return;
                     end if;
                     if Res.Consumed <=
                       Core.Queries (Q_Idx).Req_Len -
                         Core.Queries (Q_Idx).Req_Offset
                     then
                        Core.Queries (Q_Idx).Req_Offset :=
                          Core.Queries (Q_Idx).Req_Offset + Res.Consumed;
                     else
                        Core.Queries (Q_Idx).Req_Offset :=
                          Core.Queries (Q_Idx).Req_Len;
                     end if;
                     Actions.Flush_Backend (B_Idx) := True;

                  when PG_Pooler.Types.Client_Act_Queued =>
                     return;

                  when PG_Pooler.Types.Client_Act_Queue_Full =>
                     Actions.Log_Kind := Log_Pool_Queue_Full;
                     if not Core.Queries (Q_Idx).Orphaned then
                        Enqueue_Error_Reply
                          (Core.Reply_Q,
                           Core.Queries (Q_Idx).HTTP_Conn,
                           Core.Queries (Q_Idx).Stream_ID,
                           Core.Queries (Q_Idx).Query_Tag,
                           Core.Queries (Q_Idx).Head_Only,
                           HTTP2_Router.Types.Status_503_Service_Unavailable,
                           "db_pool_busy");
                     end if;
                     Free_Query_Slot (Core, Q_Idx, False, False, Actions);
                     return;

                  when PG_Pooler.Types.Client_Act_Close_Client
                     | PG_Pooler.Types.Client_Act_Close_Both
                     | PG_Pooler.Types.Client_Act_None =>
                     Actions.Log_Kind := Log_Pool_Rejected_Frame;
                     if not Core.Queries (Q_Idx).Orphaned then
                        Enqueue_Error_Reply
                          (Core.Reply_Q,
                           Core.Queries (Q_Idx).HTTP_Conn,
                           Core.Queries (Q_Idx).Stream_ID,
                           Core.Queries (Q_Idx).Query_Tag,
                           Core.Queries (Q_Idx).Head_Only,
                           HTTP2_Router.Types.Status_503_Service_Unavailable,
                           "db_pool_error");
                     end if;
                     Free_Query_Slot (Core, Q_Idx, False, False, Actions);
                     return;
               end case;
            end;
         end;
      end loop;
   end Pump_Client_Frames;

   procedure Process_Auth_Frame
     (Core      : in out PG_Core_State;
      B_Idx     : Backend_Index;
      Kind      : PG_Wire.Backend.Backend_Message_Kind;
      Pay_First : Positive;
      Pay_Last  : Natural;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Actions   : in out PG_Action_Set;
      OK        : out Boolean)
     with Pre  => Core_Valid (Core)
                  and then Pay_First <= Max_PG_Buf + 1
                  and then Pay_Last <= Max_PG_Buf
                  and then User'Length <= 256
                  and then Pass'Length <= 256,
          Post => Core_Valid (Core);

   procedure Process_Auth_Frame
     (Core      : in out PG_Core_State;
      B_Idx     : Backend_Index;
      Kind      : PG_Wire.Backend.Backend_Message_Kind;
      Pay_First : Positive;
      Pay_Last  : Natural;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Actions   : in out PG_Action_Set;
      OK        : out Boolean)
   is
      Out_P     : Auth_Response_Buffer;
      Out_Len   : Natural;
      Ready_Now : Boolean;
      Step_OK   : Boolean;
      App_OK    : Boolean;
   begin
      OK := False;

      Step_Auth_Message
        (Wire_Sess => Core.Backends (B_Idx).Wire_Sess,
         SCRAM     => Core.Backends (B_Idx).SCRAM,
         Kind      => Kind,
         Payload   => Core.Backends (B_Idx).Rx_Buf (Pay_First .. Pay_Last),
         User      => User,
         Pass      => Pass,
         Raw_Nonce => Raw_Nonce,
         Has_Nonce => Has_Nonce,
         Out_Buf   => Out_P,
         Out_Len   => Out_Len,
         Ready_Now => Ready_Now,
         OK        => Step_OK);
      if not Step_OK then
         return;
      end if;

      if Out_Len > 0 then
         Append_Backend_Tx (Core, B_Idx, Out_P, Out_Len, App_OK);
         if not App_OK then
            return;
         end if;
      end if;

      if Ready_Now then
         declare
            Key     : PG_Wire.Types.Cancel_Key;
            Ver     : PG_Wire.Types.Protocol_Version :=
              Core.Backends (B_Idx).Wire_Sess.Negotiated_Version;
            S_Id    : PG_Pooler.Types.Server_Id;
            Wakeup  : PG_Pooler.Types.Wakeup_Result;
            P_Err   : PG_Pooler.Types.Pool_Error;
            Q_Found : Boolean;
            Q_Idx   : Query_Index;
         begin
            if Core.Backends (B_Idx).Wire_Sess.Has_Backend_Key then
               Key := Core.Backends (B_Idx).Wire_Sess.Backend_Key;
            else
               Ver := PG_Wire.Types.Protocol_Version_3_0;
               Key := Fallback_Backend_Key (B_Idx);
            end if;

            PG_Pooler.Pool.Register_Server
              (Core.Pool, Ver, Key, S_Id, Wakeup, P_Err);
            if P_Err /= PG_Pooler.Types.Pool_OK then
               return;
            end if;

            Core.Backends (B_Idx).Pool_Server := S_Id;
            Core.Backends (B_Idx).Registered  := True;
            Core.Backends (B_Idx).State       := Slot_Ready;

            if Wakeup.Has_Woken_Client then
               Find_Query_By_Client
                 (Core, Wakeup.Woken_Client, Q_Found, Q_Idx);
               if Q_Found then
                  Pump_Client_Frames (Core, Q_Idx, Actions);
               end if;
            end if;
         end;
      end if;

      OK := True;
      Actions.Flush_Backend (B_Idx) := True;
   end Process_Auth_Frame;

   procedure Process_Backend_Rx
     (Core      : in out PG_Core_State;
      B_Idx     : Backend_Index;
      User      : PG_Wire.Types.Octet_Array;
      Pass      : PG_Wire.Types.Octet_Array;
      Raw_Nonce : SCRAM_Nonce_Bytes;
      Has_Nonce : Boolean;
      Actions   : out PG_Action_Set)
   is
      Kind    : PG_Wire.Backend.Backend_Message_Kind;
      Hdr     : PG_Wire.Codec.Message_Header;
      W_Stat  : PG_Wire.Types.Wire_Status;
      Res     : PG_Pooler.Types.Backend_Step_Result;
      Auth_OK : Boolean;
      Q_Found : Boolean;
      Q_Idx   : Query_Index;
   begin
      Actions := No_PG_Actions;

      while Core.Backends (B_Idx).State in Slot_Authenticating | Slot_Ready
        and then Core.Backends (B_Idx).Rx_Len >= 5
      loop
         pragma Loop_Invariant (Core_Valid (Core));
         declare
            Cur_Rx_Len : constant PG_Buf_Len_Type :=
              Core.Backends (B_Idx).Rx_Len;
         begin
            PG_Pooler.Wire.Inspect_Backend_Frame
              (Core.Backends (B_Idx).Rx_Buf (1 .. Cur_Rx_Len),
               Kind, Hdr, W_Stat);
            if not PG_Wire.Types.Is_OK (W_Stat) then
               exit when W_Stat.Error = PG_Wire.Types.Need_More_Data;
               Actions.Drop_Backend (B_Idx) := True;
               return;
            end if;

            if Hdr.Total_Size = 0
              or else Hdr.Total_Size > Cur_Rx_Len
              or else Hdr.Payload_Length > Cur_Rx_Len - 5
            then
               Actions.Drop_Backend (B_Idx) := True;
               return;
            end if;

            declare
               Frame_Len : constant Positive := Hdr.Total_Size;
               Pay_First : constant Positive := 6;
               Pay_Last  : constant Natural  := 5 + Hdr.Payload_Length;
            begin
               if Core.Backends (B_Idx).State = Slot_Authenticating then
                  Process_Auth_Frame
                    (Core      => Core,
                     B_Idx     => B_Idx,
                     Kind      => Kind,
                     Pay_First => Pay_First,
                     Pay_Last  => Pay_Last,
                     User      => User,
                     Pass      => Pass,
                     Raw_Nonce => Raw_Nonce,
                     Has_Nonce => Has_Nonce,
                     Actions   => Actions,
                     OK        => Auth_OK);
                  if not Auth_OK then
                     Actions.Log_Kind             := Log_Auth_Failed;
                     Actions.Drop_Backend (B_Idx) := True;
                     return;
                  end if;

               elsif Core.Backends (B_Idx).State = Slot_Ready
                 and then Core.Backends (B_Idx).Registered
               then
                  PG_Pooler.Pool.On_Backend_Frame
                    (Core.Pool, Core.Backends (B_Idx).Pool_Server,
                     Core.Backends (B_Idx).Rx_Buf (1 .. Frame_Len), Res);

                  if Res.Has_Target_Client then
                     Find_Query_By_Client
                       (Core, Res.Target_Client, Q_Found, Q_Idx);
                     if Q_Found then
                        if Frame_Len <=
                          HTTP2_Webserver.Config.Max_DB_Resp_Bytes -
                            Core.Queries (Q_Idx).Resp_Len
                        then
                           if Core.Queries (Q_Idx).Resp_Pool_Idx = 0 then
                              Alloc_Resp_Buf
                                (Core.Resp_Pool,
                                 Core.Queries (Q_Idx).Resp_Pool_Idx);
                           end if;
                           if Core.Queries (Q_Idx).Resp_Pool_Idx = 0 then
                              Core.Queries (Q_Idx).Resp_Overflow := True;
                           else
                              declare
                                 P_Idx : constant DB_Resp_Pool_Slot_ID :=
                                   Core.Queries (Q_Idx).Resp_Pool_Idx;
                                 R_Len : constant DB_Resp_Len_Type :=
                                   Core.Queries (Q_Idx).Resp_Len;
                              begin
                                 for I in 1 .. Frame_Len loop
                                    Core.Resp_Pool (P_Idx).Data (R_Len + I) :=
                                      Core.Backends (B_Idx).Rx_Buf (I);
                                 end loop;
                                 Core.Queries (Q_Idx).Resp_Len :=
                                   R_Len + Frame_Len;
                              end;
                           end if;
                        else
                           Core.Queries (Q_Idx).Resp_Overflow := True;
                        end if;
                     end if;
                  end if;

                  case Res.Action is
                     when PG_Pooler.Types.Backend_Act_Forward_And_Release =>
                        if Res.Has_Target_Client then
                           Find_Query_By_Client
                             (Core, Res.Target_Client, Q_Found, Q_Idx);
                           if Q_Found then
                              Enqueue_Success_Reply (Core, Q_Idx);
                              Free_Query_Slot
                                (Core, Q_Idx, False, False, Actions);
                           end if;
                        end if;
                        if Res.Has_Woken_Client then
                           Find_Query_By_Client
                             (Core, Res.Woken_Client, Q_Found, Q_Idx);
                           if Q_Found then
                              Pump_Client_Frames (Core, Q_Idx, Actions);
                           end if;
                        end if;

                     when PG_Pooler.Types.Backend_Act_Forward_And_Taint
                        | PG_Pooler.Types.Backend_Act_Taint_Server =>
                        Actions.Log_Kind := Log_Backend_Tainted;
                        if Res.Has_Target_Client then
                           Find_Query_By_Client
                             (Core, Res.Target_Client, Q_Found, Q_Idx);
                           if Q_Found then
                              if not Core.Queries (Q_Idx).Orphaned then
                                 Enqueue_Error_Reply
                                   (Core.Reply_Q,
                                    Core.Queries (Q_Idx).HTTP_Conn,
                                    Core.Queries (Q_Idx).Stream_ID,
                                    Core.Queries (Q_Idx).Query_Tag,
                                    Core.Queries (Q_Idx).Head_Only,
                                    HTTP2_Router.Types
                                      .Status_503_Service_Unavailable,
                                    "db_server_tainted");
                              end if;
                              Free_Query_Slot
                                (Core, Q_Idx, False, False, Actions);
                           end if;
                        end if;
                        Actions.Drop_Backend (B_Idx) := True;
                        return;

                     when PG_Pooler.Types.Backend_Act_Forward_To_Client =>
                        if Kind = PG_Wire.Backend.Msg_Ready_For_Query
                          and then Res.Has_Target_Client
                        then
                           Find_Query_By_Client
                             (Core, Res.Target_Client, Q_Found, Q_Idx);
                           if Q_Found
                             and then Core.Queries (Q_Idx).In_Tx
                             and then Core.Queries (Q_Idx).Waiting_Reply
                           then
                              declare
                                 Has_B     : constant Boolean :=
                                   (Pay_First <= Pay_Last);
                                 Tx_B      : constant PG_Wire.Types.Octet :=
                                   (if Has_B
                                    then Core.Backends (B_Idx).Rx_Buf
                                           (Pay_First)
                                    else 0);
                                 Failed_Tx : constant Boolean :=
                                   Is_Tx_Failed_Ready_Byte (Has_B, Tx_B);
                              begin
                                 Enqueue_Success_Reply
                                   (Core, Q_Idx,
                                    In_Transaction => True,
                                    Tx_Failed      => Failed_Tx);
                                 Core.Queries (Q_Idx).Resp_Len          := 0;
                                 Core.Queries (Q_Idx).Resp_Overflow     :=
                                   False;
                                 Core.Queries (Q_Idx).Waiting_Reply     :=
                                   False;
                                 Core.Queries (Q_Idx).Query_Deadline_Ms := 0;
                              end;
                           end if;
                        end if;

                     when PG_Pooler.Types.Backend_Act_None
                        | PG_Pooler.Types.Backend_Act_Consume =>
                        null;
                  end case;
               end if;

               declare
                  L : Natural := Core.Backends (B_Idx).Rx_Len;
               begin
                  Shift_PG_Bytes (Core.Backends (B_Idx).Rx_Buf, L, Frame_Len);
                  Core.Backends (B_Idx).Rx_Len := L;
               end;
            end;
         end;
      end loop;
   end Process_Backend_Rx;

   procedure Submit_Query
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Wire_Req         : PG_Wire.Types.Octet_Array;
      Req_Len          : Natural;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
   is
      Q_Idx  : Natural := 0;
      Key    : PG_Wire.Types.Cancel_Key;
      C_Id   : PG_Pooler.Types.Client_Id;
      P_Err  : PG_Pooler.Types.Pool_Error;
      Eff_Ms : Positive;
   begin
      Accepted := False;
      Actions  := No_PG_Actions;
      if PG_Pooler.Pool.Active_Server_Count (Core.Pool) = 0
        or else Req_Len = 0
        or else Req_Len > HTTP2_Webserver.Config.Max_DB_Query_Bytes
      then
         return;
      end if;

      for I in Query_Index loop
         if not Core.Queries (I).Active then
            Q_Idx := I;
            exit;
         end if;
      end loop;
      if Q_Idx = 0 then
         return;
      end if;

      Key := Make_Client_Cancel_Key (Q_Idx, 1);
      PG_Pooler.Pool.Register_Client
        (Core.Pool, PG_Wire.Types.Protocol_Version_3_0, Key, C_Id, P_Err);
      if P_Err /= PG_Pooler.Types.Pool_OK then
         return;
      end if;

      Eff_Ms := Effective_Step_Timeout (Requested_Ms, Query_Timeout_Ms);

      Core.Queries (Q_Idx).Active        := True;
      Core.Queries (Q_Idx).Orphaned      := False;
      Core.Queries (Q_Idx).Registered    := True;
      Core.Queries (Q_Idx).In_Tx         := False;
      Core.Queries (Q_Idx).Waiting_Reply := True;
      Core.Queries (Q_Idx).PG_Client     := C_Id;
      Core.Queries (Q_Idx).HTTP_Conn     := HTTP_Conn;
      Core.Queries (Q_Idx).Stream_ID     := Stream_ID;
      Core.Queries (Q_Idx).Query_Tag     := Query_Tag;
      Core.Queries (Q_Idx).Head_Only     := Head_Only;
      for I in 1 .. Req_Len loop
         Core.Queries (Q_Idx).Req_Buf (I) :=
           Wire_Req (Wire_Req'First + (I - 1));
      end loop;
      Core.Queries (Q_Idx).Req_Len           := Req_Len;
      Core.Queries (Q_Idx).Req_Offset        := 0;
      Core.Queries (Q_Idx).Resp_Len          := 0;
      Core.Queries (Q_Idx).Resp_Overflow     := False;
      Core.Queries (Q_Idx).Query_Deadline_Ms :=
        Server_Logic.Compute_Deadline_Ms (Now_Ms, Eff_Ms);
      Core.Queries (Q_Idx).Tx_Deadline_Ms    := 0;

      Accepted := True;
      Pump_Client_Frames (Core, Query_Index (Q_Idx), Actions);
   end Submit_Query;

   procedure Submit_Tx_Begin
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Tx_Timeout_Ms    : Positive;
      Tx_Opts          : PG_Pooler.Transaction.Tx_Options;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
   is
      Existing : Boolean;
      Dummy    : Query_Index;
      Q_Idx    : Natural := 0;
      Key      : PG_Wire.Types.Cancel_Key;
      C_Id     : PG_Pooler.Types.Client_Id;
      P_Err    : PG_Pooler.Types.Pool_Error;
      Begin_B  : PG_Wire.Types.Octet_Array (1 .. 128) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      W_Stat   : PG_Wire.Types.Wire_Status;
      Q_Eff_Ms : Positive;
      T_Eff_Ms : Positive;
   begin
      Accepted := False;
      Actions  := No_PG_Actions;
      if PG_Pooler.Pool.Active_Server_Count (Core.Pool) = 0
        or else not PG_Pooler.Transaction.Is_Valid_Tx_Options (Tx_Opts)
      then
         return;
      end if;

      Find_Tx_Slot (Core, HTTP_Conn, Stream_ID, Existing, Dummy);
      if Existing then
         return;
      end if;

      PG_Pooler.Transaction.Encode_Begin_Frame
        (Tx_Opts, Begin_B, Last, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat)
        or else Last = 0
        or else Last > HTTP2_Webserver.Config.Max_DB_Query_Bytes
      then
         return;
      end if;

      for I in Query_Index loop
         if not Core.Queries (I).Active then
            Q_Idx := I;
            exit;
         end if;
      end loop;
      if Q_Idx = 0 then
         return;
      end if;

      Key := Make_Client_Cancel_Key (Q_Idx, 2);
      PG_Pooler.Pool.Register_Client
        (Core.Pool, PG_Wire.Types.Protocol_Version_3_0, Key, C_Id, P_Err);
      if P_Err /= PG_Pooler.Types.Pool_OK then
         return;
      end if;

      Q_Eff_Ms := Effective_Step_Timeout (Requested_Ms, Query_Timeout_Ms);
      T_Eff_Ms := Effective_Step_Timeout (Requested_Ms, Tx_Timeout_Ms);

      Core.Queries (Q_Idx).Active        := True;
      Core.Queries (Q_Idx).Orphaned      := False;
      Core.Queries (Q_Idx).Registered    := True;
      Core.Queries (Q_Idx).In_Tx         := True;
      Core.Queries (Q_Idx).Waiting_Reply := True;
      Core.Queries (Q_Idx).PG_Client     := C_Id;
      Core.Queries (Q_Idx).HTTP_Conn     := HTTP_Conn;
      Core.Queries (Q_Idx).Stream_ID     := Stream_ID;
      Core.Queries (Q_Idx).Query_Tag     := Query_Tag;
      Core.Queries (Q_Idx).Head_Only     := Head_Only;
      for I in 1 .. Last loop
         Core.Queries (Q_Idx).Req_Buf (I) := Begin_B (I);
      end loop;
      Core.Queries (Q_Idx).Req_Len           := Last;
      Core.Queries (Q_Idx).Req_Offset        := 0;
      Core.Queries (Q_Idx).Resp_Len          := 0;
      Core.Queries (Q_Idx).Resp_Overflow     := False;
      Core.Queries (Q_Idx).Query_Deadline_Ms :=
        Server_Logic.Compute_Deadline_Ms (Now_Ms, Q_Eff_Ms);
      Core.Queries (Q_Idx).Tx_Deadline_Ms    :=
        Server_Logic.Compute_Deadline_Ms (Now_Ms, T_Eff_Ms);

      Accepted := True;
      Pump_Client_Frames (Core, Query_Index (Q_Idx), Actions);
   end Submit_Tx_Begin;

   procedure Submit_Tx_Query
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      Wire_Req         : PG_Wire.Types.Octet_Array;
      Req_Len          : Natural;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
   is
      Found  : Boolean;
      Q_Idx  : Query_Index;
      Eff_Ms : Positive;
   begin
      Accepted := False;
      Actions  := No_PG_Actions;
      if Req_Len = 0
        or else Req_Len > HTTP2_Webserver.Config.Max_DB_Query_Bytes
      then
         return;
      end if;

      Find_Tx_Slot (Core, HTTP_Conn, Stream_ID, Found, Q_Idx);
      if not Found or else Core.Queries (Q_Idx).Waiting_Reply then
         return;
      end if;

      Eff_Ms := Effective_Step_Timeout (Requested_Ms, Query_Timeout_Ms);

      Core.Queries (Q_Idx).Query_Tag := Query_Tag;
      Core.Queries (Q_Idx).Head_Only := Head_Only;
      for I in 1 .. Req_Len loop
         Core.Queries (Q_Idx).Req_Buf (I) :=
           Wire_Req (Wire_Req'First + (I - 1));
      end loop;
      Core.Queries (Q_Idx).Req_Len           := Req_Len;
      Core.Queries (Q_Idx).Req_Offset        := 0;
      Core.Queries (Q_Idx).Resp_Len          := 0;
      Core.Queries (Q_Idx).Resp_Overflow     := False;
      Core.Queries (Q_Idx).Waiting_Reply     := True;
      Core.Queries (Q_Idx).Query_Deadline_Ms :=
        Server_Logic.Compute_Deadline_Ms (Now_Ms, Eff_Ms);

      Accepted := True;
      Pump_Client_Frames (Core, Q_Idx, Actions);
   end Submit_Tx_Query;

   procedure Submit_Tx_Control
     (Core             : in out PG_Core_State;
      HTTP_Conn        : Positive;
      Stream_ID        : HTTP2.Types.Non_Zero_Stream_ID;
      Query_Tag        : Query_Tag_Type;
      Head_Only        : Boolean;
      SQL_Cmd          : String;
      Now_Ms           : Interfaces.Unsigned_64;
      Requested_Ms     : Natural;
      Query_Timeout_Ms : Positive;
      Accepted         : out Boolean;
      Actions          : out PG_Action_Set)
   is
      Cmd_Buf : PG_Wire.Types.Octet_Array (1 .. 32) := [others => 0];
      Last    : PG_Wire.Types.Byte_Count;
      W_Stat  : PG_Wire.Types.Wire_Status;
   begin
      Accepted := False;
      Actions  := No_PG_Actions;
      PG_Wire.Frontend.Encode_Query
        (PG_Wire.Types.From_String (SQL_Cmd), Cmd_Buf, Last, W_Stat);
      if not PG_Wire.Types.Is_OK (W_Stat) or else Last = 0 then
         return;
      end if;
      Submit_Tx_Query
        (Core             => Core,
         HTTP_Conn        => HTTP_Conn,
         Stream_ID        => Stream_ID,
         Query_Tag        => Query_Tag,
         Head_Only        => Head_Only,
         Wire_Req         => Cmd_Buf,
         Req_Len          => Last,
         Now_Ms           => Now_Ms,
         Requested_Ms     => Requested_Ms,
         Query_Timeout_Ms => Query_Timeout_Ms,
         Accepted         => Accepted,
         Actions          => Actions);
   end Submit_Tx_Control;

   procedure Abort_Tx_For_Stream
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Actions   : out PG_Action_Set)
   is
      Found : Boolean;
      Q_Idx : Query_Index;
   begin
      Actions := No_PG_Actions;
      Find_Tx_Slot (Core, HTTP_Conn, Stream_ID, Found, Q_Idx);
      if Found then
         Free_Query_Slot (Core, Q_Idx, False, False, Actions);
      end if;
   end Abort_Tx_For_Stream;

   procedure Cancel_For_Stream
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Stream_ID : HTTP2.Types.Non_Zero_Stream_ID;
      Actions   : out PG_Action_Set)
   is
   begin
      Actions := No_PG_Actions;
      for I in Query_Index loop
         pragma Loop_Invariant (Core_Valid (Core));
         if Core.Queries (I).Active
           and then Core.Queries (I).HTTP_Conn = HTTP_Conn
           and then Core.Queries (I).Stream_ID = Stream_ID
         then
            Free_Query_Slot (Core, I, True, True, Actions);
         end if;
      end loop;
   end Cancel_For_Stream;

   procedure Cancel_For_HTTP_Connection
     (Core      : in out PG_Core_State;
      HTTP_Conn : Positive;
      Actions   : out PG_Action_Set)
   is
   begin
      Actions := No_PG_Actions;
      for I in Query_Index loop
         pragma Loop_Invariant (Core_Valid (Core));
         if Core.Queries (I).Active
           and then Core.Queries (I).HTTP_Conn = HTTP_Conn
         then
            if Core.Queries (I).Registered
              and then PG_Pooler.Pool.Client_Status
                         (Core.Pool, Core.Queries (I).PG_Client) =
                       PG_Pooler.Types.Client_Assigned
            then
               Core.Queries (I).Orphaned := True;
            else
               Free_Query_Slot (Core, I, False, False, Actions);
            end if;
         end if;
      end loop;
   end Cancel_For_HTTP_Connection;

   procedure Sweep_Query_Timeouts
     (Core    : in out PG_Core_State;
      Now_Ms  : Interfaces.Unsigned_64;
      Actions : out PG_Action_Set)
   is
      T_Kind : Query_Timeout_Kind;
   begin
      Actions := No_PG_Actions;
      for I in Query_Index loop
         pragma Loop_Invariant (Core_Valid (Core));
         T_Kind := Classify_Query_Timeout
           (Active            => Core.Queries (I).Active,
            Waiting_Reply     => Core.Queries (I).Waiting_Reply,
            In_Tx             => Core.Queries (I).In_Tx,
            Now_Ms            => Now_Ms,
            Query_Deadline_Ms => Core.Queries (I).Query_Deadline_Ms,
            Tx_Deadline_Ms    => Core.Queries (I).Tx_Deadline_Ms);

         if T_Kind /= Timeout_None then
            if T_Kind = Timeout_Tx then
               Actions.Log_Kind := Log_Tx_Timeout;
            else
               Actions.Log_Kind := Log_Query_Timeout;
            end if;

            if not Core.Queries (I).Orphaned
              and then Core.Queries (I).Waiting_Reply
            then
               Enqueue_Error_Reply
                 (Core.Reply_Q,
                  Core.Queries (I).HTTP_Conn,
                  Core.Queries (I).Stream_ID,
                  Core.Queries (I).Query_Tag,
                  Core.Queries (I).Head_Only,
                  App.Status_504_Gateway_Timeout,
                  Timeout_Error_Code (T_Kind));
            end if;

            Free_Query_Slot (Core, I, True, True, Actions);
         end if;
      end loop;
   end Sweep_Query_Timeouts;

   procedure Clear_Replies (Core : in out PG_Core_State) is
   begin
      for I in Reply_Slot_Index loop
         Free_Resp_Buf
           (Core.Resp_Pool, Core.Reply_Q.Replies (I).Resp_Pool_Idx);
      end loop;
      Core.Reply_Q.Count := 0;
   end Clear_Replies;

   procedure Consume_Completed_Reply_Core (Core : in out PG_Core_State) is
   begin
      Consume_Completed_Reply (Core.Reply_Q, Core.Resp_Pool);
   end Consume_Completed_Reply_Core;

   function Compute_Readiness
     (Core          : PG_Core_State;
      Shutting_Down : Boolean;
      PG_Enabled    : Boolean;
      Active_HTTP   : Natural;
      Max_HTTP      : Natural) return HTTP2_Router.Health.Readiness_State
   is
   begin
      return App.Compute_Readiness
        (Shutting_Down => Shutting_Down,
         PG_Enabled    => PG_Enabled,
         Pool          => Core.Pool,
         Active_HTTP   => Active_HTTP,
         Max_HTTP      => Max_HTTP);
   end Compute_Readiness;

end HTTP2_Webserver.PG_Core;
