--  Implementation of HTTP2_Webserver.Server (SPARK_Mode => Off).

with Ada.Real_Time;
with Ada.Text_IO;
with Interfaces;
with Interfaces.C;
with GNAT.OS_Lib;
with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2.Connection;
with HTTP2_Router.Types;
with HTTP2_Router.Dispatch;
with HTTP2_Router.Health;
with HTTP2_Router.Static_Files;
with HTTP2_Router.Session;
with PG_Wire.Types;
with PG_Data.Types;
with HTTP2_Webserver.App;
with HTTP2_Webserver.POSIX;
with HTTP2_Webserver.PG_Driver;

package body HTTP2_Webserver.Server
  with SPARK_Mode => Off
is
   use Ada.Real_Time;
   use Interfaces;
   use HTTP2_Webserver.Config;
   use type HTTP2.Types.Stream_ID;
   use type HTTP2.Connection.Connection_State;
   use type HTTP2_Router.Types.HTTP_Method;
   use type HTTP2_Router.Dispatch.Route_Target_Kind;
   use type HTTP2_Router.Static_Files.Path_Validation_Status;
   use type HTTP2_Router.Static_Files.Descriptor_Status;
   use type HTTP2_Router.Session.Slot_Phase;
   use type PG_Data.Types.Data_Status;
   use type PG_Driver.DB_Query_Kind;
   use type POSIX.FD_Type;

   Tx_Buf_Cap : constant := 65_536;

   type HTTP_Conn_Slot is record
      Active         : Boolean                         := False;
      FD             : POSIX.FD_Type                   := POSIX.Invalid_FD;
      Sess           : HTTP2_Router.Session.Routed_Session;
      Tx_Buf         : HTTP2.Types.Octet_Array (1 .. Tx_Buf_Cap) :=
        [others => 0];
      Tx_Len         : Natural                         := 0;
      Last_Activity  : Time                            := Time_First;
      GoAway_Queued  : Boolean                         := False;
      Close_After_Tx : Boolean                         := False;
      Pending_DB     : Natural                         := 0;
   end record;

   type HTTP_Conn_Access is access HTTP_Conn_Slot;
   type HTTP_Conn_Array is array (1 .. Max_HTTP_Connections) of
     HTTP_Conn_Access;

   type File_Stream_Slot is record
      Active   : Boolean                                := False;
      Conn_Idx : Positive                               := 1;
      SID      : HTTP2.Types.Non_Zero_Stream_ID         := 1;
      FD       : GNAT.OS_Lib.File_Descriptor            :=
        GNAT.OS_Lib.Invalid_FD;
      Desc     : HTTP2_Router.Static_Files.Stream_Descriptor;
   end record;

   type File_Stream_Array is array (1 .. Max_Active_File_Streams) of
     File_Stream_Slot;

   type Server_State is record
      Cfg           : Runtime_Config;
      Table         : HTTP2_Router.Dispatch.Route_Table;
      Static_Cfg    : HTTP2_Router.Static_Files.Static_Mount_Config;
      Listen_FD     : POSIX.FD_Type := POSIX.Invalid_FD;
      Sig_FD        : POSIX.FD_Type := POSIX.Invalid_FD;
      Conns         : HTTP_Conn_Array := [others => null];
      Files         : File_Stream_Array;
      PG            : PG_Driver.Driver_Access := null;
      Shutting_Down : Boolean := False;
      Deadline      : Time := Time_Last;
      Scratch_Body  : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Max_Request_Body_Size) := [others => 0];
      Scratch_Resp  : HTTP2.Types.Octet_Array (1 .. App.Max_JSON_Resp_Bytes) :=
        [others => 0];
      Scratch_Chunk : HTTP2.Types.Octet_Array
        (1 .. HTTP2_Router.Types.Default_Stream_Chunk_Size) := [others => 0];
      Scratch_PG    : PG_Wire.Types.Octet_Array (1 .. App.Max_DB_Query_Bytes)
        := [others => 0];
   end record;

   type Server_Access is access Server_State;

   procedure Shift_Out
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural);

   function Active_HTTP_Count (Srv : Server_Access) return Natural;

   function Count_Active_Files
     (Srv      : Server_Access;
      Conn_Idx : Positive) return Natural;

   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean;

   function Is_External_Slot_Open
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Boolean;

   procedure Pull_Outbound (C : HTTP_Conn_Access);

   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean);

   procedure Close_File_Stream
     (Srv : Server_Access;
      Idx : Positive);

   procedure Close_HTTP_Conn
     (Srv      : Server_Access;
      Conn_Idx : Positive);

   procedure Send_Buffered
     (C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural);

   procedure Dispatch_Static_Request
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Head     : HTTP2_Router.Types.Request_Head);

   procedure Drain_Pending_Requests
     (Srv      : Server_Access;
      Conn_Idx : Positive);

   procedure Pump_File_Streams (Srv : Server_Access);

   procedure Deliver_DB_Replies (Srv : Server_Access);

   procedure Accept_Pending_Clients (Srv : Server_Access);

   procedure Handle_HTTP_IO
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Revents  : Interfaces.C.short);

   procedure Begin_Graceful_Shutdown (Srv : Server_Access);

   function All_Drained (Srv : Server_Access) return Boolean;

   procedure Shift_Out
     (Buf   : in out HTTP2.Types.Octet_Array;
      Len   : in out Natural;
      Count : Natural)
   is
      Rem_Len : Natural;
   begin
      if Count = 0 then
         return;
      end if;
      if Count >= Len then
         Len := 0;
         return;
      end if;
      Rem_Len := Len - Count;
      for I in 1 .. Rem_Len loop
         Buf (I) := Buf (I + Count);
      end loop;
      Len := Rem_Len;
   end Shift_Out;

   function Active_HTTP_Count (Srv : Server_Access) return Natural is
      Cnt : Natural := 0;
   begin
      for I in Srv.Conns'Range loop
         if Srv.Conns (I) /= null and then Srv.Conns (I).Active then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Active_HTTP_Count;

   function Count_Active_Files
     (Srv      : Server_Access;
      Conn_Idx : Positive) return Natural
   is
      Cnt : Natural := 0;
   begin
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active and then Srv.Files (I).Conn_Idx = Conn_Idx
         then
            Cnt := Cnt + 1;
         end if;
      end loop;
      return Cnt;
   end Count_Active_Files;

   function Has_Open_Stream_Slots (C : HTTP_Conn_Access) return Boolean is
   begin
      for I in HTTP2_Router.Session.Session_Slot_Index loop
         if C.Sess.Slots (I).Phase /= HTTP2_Router.Session.Slot_Unused then
            return True;
         end if;
      end loop;
      return False;
   end Has_Open_Stream_Slots;

   function Is_External_Slot_Open
     (C   : HTTP_Conn_Access;
      SID : HTTP2.Types.Non_Zero_Stream_ID) return Boolean
   is
   begin
      for I in HTTP2_Router.Session.Session_Slot_Index loop
         if C.Sess.Slots (I).Phase =
              HTTP2_Router.Session.Slot_Streaming_External
           and then C.Sess.Slots (I).ID = SID
         then
            return True;
         end if;
      end loop;
      return False;
   end Is_External_Slot_Open;

   procedure Pull_Outbound (C : HTTP_Conn_Access) is
      Out_Len : Natural;
   begin
      while HTTP2_Router.Session.Has_Pending_Outbound (C.Sess) loop
         exit when Tx_Buf_Cap - C.Tx_Len <
           HTTP2.Connection.Max_Outbound_Buffer_Size;
         declare
            Out_Buf : HTTP2.Types.Octet_Array
              (1 .. HTTP2.Connection.Max_Outbound_Buffer_Size);
         begin
            HTTP2_Router.Session.Take_Outbound (C.Sess, Out_Buf, Out_Len);
            exit when Out_Len = 0;
            for I in 0 .. Out_Len - 1 loop
               C.Tx_Buf (C.Tx_Len + 1 + I) := Out_Buf (1 + I);
            end loop;
            C.Tx_Len := C.Tx_Len + Out_Len;
         end;
      end loop;
   end Pull_Outbound;

   procedure Flush_HTTP_Tx (C : HTTP_Conn_Access; OK : out Boolean) is
      Written : Natural;
      WBlock  : Boolean;
      Step_OK : Boolean;
   begin
      OK := True;
      Pull_Outbound (C);
      while C.FD /= POSIX.Invalid_FD and then C.Tx_Len > 0 loop
         POSIX.Write_Non_Blocking
           (C.FD, C.Tx_Buf, C.Tx_Len, Written, WBlock, Step_OK);
         if not Step_OK then
            OK := False;
            return;
         end if;
         exit when WBlock or else Written = 0;
         Shift_Out (C.Tx_Buf, C.Tx_Len, Written);
         C.Last_Activity := Clock;
         Pull_Outbound (C);
      end loop;
   end Flush_HTTP_Tx;

   procedure Close_File_Stream
     (Srv : Server_Access;
      Idx : Positive)
   is
   begin
      if Srv.Files (Idx).Active then
         POSIX.Close_File (Srv.Files (Idx).FD);
         Srv.Files (Idx).Active := False;
      end if;
   end Close_File_Stream;

   procedure Close_HTTP_Conn
     (Srv      : Server_Access;
      Conn_Idx : Positive)
   is
      C : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
   begin
      if C = null or else not C.Active then
         return;
      end if;

      for I in Srv.Files'Range loop
         if Srv.Files (I).Active and then Srv.Files (I).Conn_Idx = Conn_Idx
         then
            Close_File_Stream (Srv, I);
         end if;
      end loop;

      PG_Driver.Cancel_For_HTTP_Connection (Srv.PG, Conn_Idx);
      C.Pending_DB := 0;

      if C.FD /= POSIX.Invalid_FD then
         POSIX.Shutdown_Write (C.FD);
         POSIX.Close_FD (C.FD);
      end if;

      C.Active         := False;
      C.Tx_Len         := 0;
      C.GoAway_Queued  := False;
      C.Close_After_Tx := False;
   end Close_HTTP_Conn;

   procedure Send_Buffered
     (C        : HTTP_Conn_Access;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Headers  : HTTP2.HPACK.Field_List;
      Body_Buf : HTTP2.Types.Octet_Array;
      Body_Len : Natural)
   is
      OK : Boolean;
   begin
      HTTP2_Router.Session.Submit_Buffered_Response
        (C.Sess, SID, Headers, Body_Buf, Body_Len, OK);
      if OK then
         HTTP2_Router.Session.Flush_Pending_Responses (C.Sess);
         Pull_Outbound (C);
      end if;
   end Send_Buffered;

   procedure Dispatch_Static_Request
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Head     : HTTP2_Router.Types.Request_Head)
   is
      use HTTP2_Router.Static_Files;
      C         : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Head_Only : constant Boolean :=
        (Head.Method = HTTP2_Router.Types.Method_HEAD);
      Rel_Path  : HTTP2_Router.Types.Bounded_Path;
      P_Stat    : Path_Validation_Status;
      Hdrs      : HTTP2.HPACK.Field_List;
      Body_Len  : Natural;
      File_FD   : GNAT.OS_Lib.File_Descriptor := GNAT.OS_Lib.Invalid_FD;
      File_Size : Unsigned_64 := 0;
      Exists    : Boolean := False;
      IO_OK     : Boolean := True;
      Meta      : Static_File_Metadata;
      Desc      : Stream_Descriptor;
      HTTP_Code : HTTP2_Router.Types.HTTP_Status_Code;
      D_Stat    : Descriptor_Status;
      Begin_OK  : Boolean;
      Slot_Idx  : Natural := 0;
   begin
      Resolve_Static_Path
        (Srv.Static_Cfg, Head.Path, Head.Path_Too_Long, Rel_Path, P_Stat);
      if P_Stat /= Path_Valid then
         App.Build_Static_Path_Error_Response
           (P_Stat, Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         return;
      end if;

      declare
         Root_Str : constant String := To_String (Srv.Cfg.Static_Root);
         Rel_Str  : String (1 .. Rel_Path.Length);
      begin
         for I in 1 .. Rel_Path.Length loop
            Rel_Str (I) := Character'Val (Rel_Path.Data (I));
         end loop;
         POSIX.Open_Static_File_Read_Only
           (Root_Str, Rel_Str, File_FD, File_Size, Exists, IO_OK);
      end;

      Meta :=
        (Exists            => Exists and then IO_OK,
         File_Size         => File_Size,
         Has_ETag          => False,
         ETag              => HTTP2_Router.Types.Empty_Header_Text,
         Has_Cache_Control => False,
         Cache_Control     => HTTP2_Router.Types.Empty_Header_Text);

      Build_Stream_Descriptor
        (Srv.Static_Cfg, Head.Method, Rel_Path, Meta,
         Desc, Hdrs, HTTP_Code, D_Stat);

      if D_Stat /= Desc_OK then
         POSIX.Close_File (File_FD);
         App.Build_Static_Desc_Error_Response
           (D_Stat, Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         return;
      end if;
      pragma Assert (HTTP_Code = HTTP2_Router.Types.Status_200_OK);

      if Desc.Head_Only or else Desc.Content_Length = 0 then
         POSIX.Close_File (File_FD);
         HTTP2_Router.Session.Begin_Stream_Response
           (C.Sess, SID, Hdrs, End_Stream => True, OK => Begin_OK);
         if Begin_OK then
            Pull_Outbound (C);
         end if;
         return;
      end if;

      for I in Srv.Files'Range loop
         if not Srv.Files (I).Active then
            Slot_Idx := I;
            exit;
         end if;
      end loop;

      if Slot_Idx = 0 then
         POSIX.Close_File (File_FD);
         App.Build_Service_Error_Response
           (HTTP2_Router.Types.Status_503_Service_Unavailable,
            "too_many_streams", Head_Only, Hdrs, Srv.Scratch_Resp, Body_Len);
         Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Body_Len);
         return;
      end if;

      HTTP2_Router.Session.Begin_Stream_Response
        (C.Sess, SID, Hdrs, End_Stream => False, OK => Begin_OK);
      if not Begin_OK then
         POSIX.Close_File (File_FD);
         return;
      end if;

      Srv.Files (Slot_Idx) :=
        (Active   => True,
         Conn_Idx => Conn_Idx,
         SID      => SID,
         FD       => File_FD,
         Desc     => Desc);
      Pull_Outbound (C);
   end Dispatch_Static_Request;

   procedure Drain_Pending_Requests
     (Srv      : Server_Access;
      Conn_Idx : Positive)
   is
      C        : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Found    : Boolean;
      SID      : HTTP2.Types.Non_Zero_Stream_ID;
      Match    : HTTP2_Router.Dispatch.Match_Result;
      Head     : HTTP2_Router.Types.Request_Head;
      Body_Len : HTTP2_Router.Types.Request_Body_Len_Type;
      Overflow : Boolean;
      Hdrs     : HTTP2.HPACK.Field_List;
      Resp_Len : Natural;
      Code     : HTTP2_Router.Types.HTTP_Status_Code;
      PG_Last  : PG_Wire.Types.Byte_Count;
      D_Stat   : PG_Data.Types.Data_Status;
      Ready_DB : Boolean;
      Accepted : Boolean;
   begin
      loop
         HTTP2_Router.Session.Take_Pending_Request
           (C.Sess, Found, SID, Match, Head,
            Srv.Scratch_Body, Body_Len, Overflow);
         exit when not Found;
         C.Last_Activity := Clock;

         declare
            Head_Only : constant Boolean :=
              (Head.Method = HTTP2_Router.Types.Method_HEAD);
         begin
            if Match.Target = HTTP2_Router.Dispatch.Target_Static_Prefix then
               Dispatch_Static_Request (Srv, Conn_Idx, SID, Head);
            elsif Match.Handler = App.Handler_Root then
               App.Handle_Root
                 (Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               pragma Assert (Code in 200 | 500);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            elsif Match.Handler = App.Handler_Options then
               App.Handle_Options (Hdrs, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            elsif Match.Handler = App.Handler_Echo then
               App.Handle_Echo
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               pragma Assert (Code in 200 | 400 | 413 | 415 | 422 | 500);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            elsif Match.Handler = App.Handler_DB_Ping then
               App.Encode_DB_Ping_Query (Srv.Scratch_PG, PG_Last, D_Stat);
               if D_Stat /= PG_Data.Types.Data_OK then
                  App.Build_Service_Error_Response
                    (HTTP2_Router.Types.Status_500_Internal_Server_Error,
                     "db_encode_failed", Head_Only,
                     Hdrs, Srv.Scratch_Resp, Resp_Len);
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Ping, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                  else
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  end if;
               end if;
            elsif Match.Handler = App.Handler_DB_Echo then
               App.Prepare_DB_Echo_Query
                 (Head, Srv.Scratch_Body (1 .. Body_Len), Overflow,
                  Srv.Scratch_PG, PG_Last, Ready_DB,
                  Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               pragma Assert (if Ready_DB then Code = 200 else Code >= 400);
               if not Ready_DB then
                  Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
               else
                  PG_Driver.Submit_Query
                    (Srv.PG, Conn_Idx, SID, PG_Driver.Query_Echo, Head_Only,
                     Srv.Scratch_PG, PG_Last, Accepted);
                  if Accepted then
                     C.Pending_DB := C.Pending_DB + 1;
                  else
                     App.Build_Service_Error_Response
                       (HTTP2_Router.Types.Status_503_Service_Unavailable,
                        "db_unavailable", Head_Only,
                        Hdrs, Srv.Scratch_Resp, Resp_Len);
                     Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
                  end if;
               end if;
            else
               App.Build_Service_Error_Response
                 (HTTP2_Router.Types.Status_404_Not_Found,
                  "not_found", Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered (C, SID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            end if;
         end;
      end loop;
   end Drain_Pending_Requests;

   procedure Pump_File_Streams (Srv : Server_Access) is
      use HTTP2_Router.Static_Files;
      C         : HTTP_Conn_Access;
      Win       : Natural;
      Out_Free  : Natural;
      Budget    : Natural;
      Plan      : Chunk_Plan;
      N_Read    : Natural;
      Read_OK   : Boolean;
      Send_OK   : Boolean;
   begin
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active then
            C := Srv.Conns (Srv.Files (I).Conn_Idx);
            if C = null
              or else not C.Active
              or else HTTP2_Router.Session.Should_Close_Session (C.Sess)
              or else not Is_External_Slot_Open (C, Srv.Files (I).SID)
            then
               Close_File_Stream (Srv, I);
            else
               Pull_Outbound (C);
               if C.Sess.Conn.Out_Len <
                 HTTP2.Connection.Max_Outbound_Buffer_Size - 256
               then
                  Out_Free :=
                    (HTTP2.Connection.Max_Outbound_Buffer_Size - 256)
                    - C.Sess.Conn.Out_Len;
                  Win := HTTP2_Router.Session.Available_Send_Window
                    (C.Sess, Srv.Files (I).SID);
                  Budget := Natural'Min
                    (Win,
                     Natural'Min (Srv.Scratch_Chunk'Length, Out_Free));

                  if Budget > 0 then
                     Next_Chunk_Plan (Srv.Files (I).Desc, Budget, Plan);
                     if Plan.Done then
                        Close_File_Stream (Srv, I);
                     else
                        POSIX.Read_File_Chunk
                          (Srv.Files (I).FD, Srv.Scratch_Chunk,
                           Plan.Length, N_Read, Read_OK);
                        if not Read_OK or else N_Read = 0 then
                           Close_File_Stream (Srv, I);
                        else
                           declare
                              Is_End : constant Boolean :=
                                Plan.Is_Final and then N_Read = Plan.Length;
                           begin
                              HTTP2_Router.Session.Send_Stream_Chunk
                                (C.Sess, Srv.Files (I).SID,
                                 Srv.Scratch_Chunk (1 .. N_Read),
                                 End_Stream => Is_End,
                                 OK         => Send_OK);
                              Pull_Outbound (C);
                              C.Last_Activity := Clock;
                              if not Send_OK then
                                 Close_File_Stream (Srv, I);
                              else
                                 Advance_Stream (Srv.Files (I).Desc, N_Read);
                                 if Is_End then
                                    Close_File_Stream (Srv, I);
                                 end if;
                              end if;
                           end;
                        end if;
                     end if;
                  end if;
               end if;
            end if;
         end if;
      end loop;
   end Pump_File_Streams;

   procedure Deliver_DB_Replies (Srv : Server_Access) is
      Found    : Boolean;
      Reply    : PG_Driver.Completed_Reply;
      C        : HTTP_Conn_Access;
      Hdrs     : HTTP2.HPACK.Field_List;
      Resp_Len : Natural;
      Code     : HTTP2_Router.Types.HTTP_Status_Code;
   begin
      loop
         PG_Driver.Take_Completed_Reply (Srv.PG, Found, Reply);
         exit when not Found;

         C := Srv.Conns (Reply.HTTP_Conn);
         if C /= null and then C.Active then
            if C.Pending_DB > 0 then
               C.Pending_DB := C.Pending_DB - 1;
            end if;
            C.Last_Activity := Clock;

            if Reply.Service_Error then
               App.Build_Service_Error_Response
                 (Reply.HTTP_Status,
                  Reply.Error_Code (1 .. Reply.Error_Len),
                  Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len);
               Send_Buffered
                 (C, Reply.Stream_ID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            else
               if Reply.Kind = PG_Driver.Query_Ping then
                  App.Decode_DB_Ping_Response
                    (Reply.Resp_Buf (1 .. Reply.Resp_Len),
                     Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               else
                  App.Decode_DB_Echo_Response
                    (Reply.Resp_Buf (1 .. Reply.Resp_Len),
                     Reply.Head_Only, Hdrs, Srv.Scratch_Resp, Resp_Len, Code);
               end if;
               pragma Assert (Code in 200 | 500);
               Send_Buffered
                 (C, Reply.Stream_ID, Hdrs, Srv.Scratch_Resp, Resp_Len);
            end if;
         end if;
      end loop;
   end Deliver_DB_Replies;

   procedure Accept_Pending_Clients (Srv : Server_Access) is
      Client_FD   : POSIX.FD_Type;
      Would_Block : Boolean;
      OK          : Boolean;
      Slot_Idx    : Natural;
   begin
      if Srv.Shutting_Down or else Srv.Listen_FD = POSIX.Invalid_FD then
         return;
      end if;

      loop
         POSIX.Accept_Client (Srv.Listen_FD, Client_FD, Would_Block, OK);
         exit when not OK or else Would_Block;

         Slot_Idx := 0;
         for I in Srv.Conns'Range loop
            if Srv.Conns (I) = null or else not Srv.Conns (I).Active then
               Slot_Idx := I;
               exit;
            end if;
         end loop;

         if Slot_Idx = 0 then
            POSIX.Close_FD (Client_FD);
         else
            if Srv.Conns (Slot_Idx) = null then
               Srv.Conns (Slot_Idx) := new HTTP_Conn_Slot;
            end if;
            declare
               C       : constant HTTP_Conn_Access := Srv.Conns (Slot_Idx);
               Send_OK : Boolean;
            begin
               C.Active         := True;
               C.FD             := Client_FD;
               C.Tx_Len         := 0;
               C.Last_Activity  := Clock;
               C.GoAway_Queued  := False;
               C.Close_After_Tx := False;
               C.Pending_DB     := 0;
               HTTP2_Router.Session.Initialize_Session (C.Sess);
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Slot_Idx);
               end if;
            end;
         end if;
      end loop;
   end Accept_Pending_Clients;

   procedure Handle_HTTP_IO
     (Srv      : Server_Access;
      Conn_Idx : Positive;
      Revents  : Interfaces.C.short)
   is
      C          : constant HTTP_Conn_Access := Srv.Conns (Conn_Idx);
      Read_Buf   : HTTP2.Types.Octet_Array (1 .. 4_096);
      Empty_Data : constant HTTP2.Types.Octet_Array (1 .. 0) := [others => 0];
      N_Read     : Natural;
      EOF        : Boolean;
      WBlock     : Boolean;
      IO_OK      : Boolean;
      Consumed   : Natural;
      Offset     : Natural;
      Send_OK    : Boolean;
      R_State    : HTTP2_Router.Health.Readiness_State;
   begin
      if C = null or else not C.Active then
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLNVAL) then
         Close_HTTP_Conn (Srv, Conn_Idx);
         return;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLOUT) then
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
      end if;

      if POSIX.Event_Set (Revents, POSIX.POLLIN)
        or else POSIX.Event_Set (Revents, POSIX.POLLHUP)
        or else POSIX.Event_Set (Revents, POSIX.POLLERR)
      then
         loop
            POSIX.Read_Non_Blocking
              (C.FD, Read_Buf, N_Read, EOF, WBlock, IO_OK);
            if not IO_OK then
               Close_HTTP_Conn (Srv, Conn_Idx);
               return;
            end if;
            if EOF then
               Flush_HTTP_Tx (C, Send_OK);
               Close_HTTP_Conn (Srv, Conn_Idx);
               return;
            end if;
            exit when WBlock or else N_Read = 0;

            C.Last_Activity := Clock;
            R_State := PG_Driver.Readiness
              (Srv.PG, Srv.Shutting_Down,
               Active_HTTP_Count (Srv), Max_HTTP_Connections);

            Offset := 0;
            while Offset < N_Read
              and then not HTTP2_Router.Session.Should_Close_Session (C.Sess)
            loop
               HTTP2_Router.Session.Feed_Bytes
                 (C.Sess, Srv.Table, R_State,
                  Read_Buf (Offset + 1 .. N_Read), Consumed);
               Offset := Offset + Consumed;
               Drain_Pending_Requests (Srv, Conn_Idx);
               HTTP2_Router.Session.Flush_Pending_Responses (C.Sess);
               Flush_HTTP_Tx (C, Send_OK);
               if not Send_OK then
                  Close_HTTP_Conn (Srv, Conn_Idx);
                  return;
               end if;
               exit when Consumed = 0;
            end loop;

            exit when HTTP2_Router.Session.Should_Close_Session (C.Sess);
         end loop;
      end if;

      --  Drain any buffered pipelined frames or flow-controlled responses.
      R_State := PG_Driver.Readiness
        (Srv.PG, Srv.Shutting_Down,
         Active_HTTP_Count (Srv), Max_HTTP_Connections);
      for Step in 1 .. 4 loop
         exit when HTTP2_Router.Session.Should_Close_Session (C.Sess);
         exit when not HTTP2_Router.Session.Has_Buffered_Input (C.Sess)
           and then not HTTP2_Router.Session.Has_Pending_Outbound (C.Sess);
         HTTP2_Router.Session.Feed_Bytes
           (C.Sess, Srv.Table, R_State, Empty_Data, Consumed);
         Drain_Pending_Requests (Srv, Conn_Idx);
         HTTP2_Router.Session.Flush_Pending_Responses (C.Sess);
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK then
            Close_HTTP_Conn (Srv, Conn_Idx);
            return;
         end if;
      end loop;

      if HTTP2_Router.Session.Should_Close_Session (C.Sess) then
         Flush_HTTP_Tx (C, Send_OK);
         if not Send_OK or else C.Tx_Len = 0 then
            Close_HTTP_Conn (Srv, Conn_Idx);
         else
            C.Close_After_Tx := True;
         end if;
      end if;
   end Handle_HTTP_IO;

   procedure Begin_Graceful_Shutdown (Srv : Server_Access) is
      Stat    : HTTP2.Types.Protocol_Status;
      Send_OK : Boolean;
   begin
      if Srv.Shutting_Down then
         return;
      end if;
      Srv.Shutting_Down := True;
      Srv.Deadline := Clock + Milliseconds (Srv.Cfg.Shutdown_Timeout_Ms);
      POSIX.Close_FD (Srv.Listen_FD);
      PG_Driver.Begin_Shutdown (Srv.PG);

      for I in Srv.Conns'Range loop
         declare
            C : constant HTTP_Conn_Access := Srv.Conns (I);
         begin
            if C /= null and then C.Active and then not C.GoAway_Queued then
               if C.Sess.Conn.State = HTTP2.Connection.Open then
                  --  RFC 9113 Sec 6.8 phase 1: signal graceful shutdown with
                  --  Last_Stream_ID = 2^31 - 1 so in-flight requests and
                  --  /readyz probes on existing connections still complete.
                  HTTP2.Connection.Queue_GoAway
                    (C.Sess.Conn,
                     HTTP2.Types.Stream_ID'Last,
                     HTTP2.Types.Err_No_Error,
                     Stat);
                  if HTTP2.Types.Is_OK (Stat) then
                     C.GoAway_Queued := True;
                  end if;
                  Flush_HTTP_Tx (C, Send_OK);
                  if not Send_OK then
                     Close_HTTP_Conn (Srv, I);
                  end if;
               end if;
            end if;
         end;
      end loop;
   end Begin_Graceful_Shutdown;

   function All_Drained (Srv : Server_Access) return Boolean is
      C : HTTP_Conn_Access;
   begin
      if PG_Driver.In_Flight_Count (Srv.PG) > 0 then
         return False;
      end if;
      for I in Srv.Files'Range loop
         if Srv.Files (I).Active then
            return False;
         end if;
      end loop;
      for I in Srv.Conns'Range loop
         C := Srv.Conns (I);
         if C /= null and then C.Active then
            if C.Tx_Len > 0
              or else HTTP2_Router.Session.Has_Pending_Outbound (C.Sess)
              or else HTTP2_Router.Session.Has_Pending_Request (C.Sess)
              or else C.Pending_DB > 0
              or else Has_Open_Stream_Slots (C)
            then
               return False;
            end if;
         end if;
      end loop;
      return True;
   end All_Drained;

   procedure Run
     (Cfg : Runtime_Config;
      OK  : out Boolean)
   is
      use Interfaces.C;
      Srv          : constant Server_Access := new Server_State;
      Sig_OK       : Boolean;
      Listen_OK    : Boolean;
      Max_Poll_FDs : constant :=
        2 + Max_HTTP_Connections + Max_PG_Servers;
      FDs          : POSIX.Poll_FD_Array (1 .. Max_Poll_FDs);
      HTTP_Map     : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      PG_Map       : HTTP2.Types.Octet_Array (1 .. Max_Poll_FDs);
      Count        : Natural;
      Sig_Pos      : Natural;
      Listen_Pos   : Natural;
      HTTP_First   : Natural;
      HTTP_Last    : Natural;
      PG_First     : Natural;
      PG_Last      : Natural;
      Ready        : Integer;
      Poll_OK      : Boolean;
      Got_Sig      : Boolean;
      Timeout_Ms   : Integer;
      Now          : Time;
      Idle_Span    : constant Time_Span := Milliseconds (Cfg.Idle_Timeout_Ms);
      Send_OK      : Boolean;
      Mask         : short;
   begin
      OK := False;
      Srv.Cfg := Cfg;
      App.Build_Route_Table (To_String (Cfg.Static_Prefix), Srv.Table);
      Srv.Static_Cfg := App.Build_Static_Config
        (To_String (Cfg.Static_Prefix), To_String (Cfg.Static_Root));

      POSIX.Setup_Shutdown_Signal_FD (Srv.Sig_FD, Sig_OK);
      if not Sig_OK then
         Ada.Text_IO.Put_Line ("Failed to initialize signalfd");
         return;
      end if;

      POSIX.Create_TCP_Listener
        (To_String (Cfg.Host), Cfg.Port, Srv.Listen_FD, Listen_OK);
      if not Listen_OK then
         Ada.Text_IO.Put_Line
           ("Failed to bind " & To_String (Cfg.Host)
            & ":" & Positive'Image (Cfg.Port));
         POSIX.Close_FD (Srv.Sig_FD);
         return;
      end if;

      PG_Driver.Initialize (Srv.PG, Cfg);
      OK := True;

      Event_Loop :
      loop
         PG_Driver.Maintain_Connections (Srv.PG);
         Deliver_DB_Replies (Srv);
         Pump_File_Streams (Srv);

         Now := Clock;
         for I in Srv.Conns'Range loop
            declare
               C : constant HTTP_Conn_Access := Srv.Conns (I);
            begin
               if C /= null and then C.Active then
                  if C.Close_After_Tx
                    and then C.Tx_Len = 0
                    and then not HTTP2_Router.Session
                                   .Has_Pending_Outbound (C.Sess)
                  then
                     Close_HTTP_Conn (Srv, I);
                  elsif not Srv.Shutting_Down
                    and then C.Pending_DB = 0
                    and then Count_Active_Files (Srv, I) = 0
                    and then C.Tx_Len = 0
                    and then Now - C.Last_Activity >= Idle_Span
                  then
                     Close_HTTP_Conn (Srv, I);
                  end if;
               end if;
            end;
         end loop;

         if Srv.Shutting_Down then
            exit Event_Loop when All_Drained (Srv)
              or else Clock >= Srv.Deadline;
         end if;

         Count      := 0;
         Sig_Pos    := 0;
         Listen_Pos := 0;

         if Srv.Sig_FD /= POSIX.Invalid_FD then
            Count := Count + 1;
            Sig_Pos := Count;
            FDs (Count) :=
              (FD => Srv.Sig_FD, Events => POSIX.POLLIN, Revents => 0);
         end if;

         if not Srv.Shutting_Down and then Srv.Listen_FD /= POSIX.Invalid_FD
         then
            Count := Count + 1;
            Listen_Pos := Count;
            FDs (Count) :=
              (FD => Srv.Listen_FD, Events => POSIX.POLLIN, Revents => 0);
         end if;

         HTTP_First := Count + 1;
         HTTP_Last  := Count;
         for I in Srv.Conns'Range loop
            declare
               C : constant HTTP_Conn_Access := Srv.Conns (I);
            begin
               if C /= null and then C.Active then
                  Pull_Outbound (C);
                  if C.Tx_Len > 0 then
                     Mask := short (Unsigned_16 (POSIX.POLLIN)
                                    or Unsigned_16 (POSIX.POLLOUT));
                  else
                     Mask := POSIX.POLLIN;
                  end if;
                  Count := Count + 1;
                  FDs (Count) := (FD => C.FD, Events => Mask, Revents => 0);
                  HTTP_Map (Count) := HTTP2.Types.Octet (I);
                  HTTP_Last := Count;
               end if;
            end;
         end loop;

         PG_Driver.Append_Poll_FDs
           (Srv.PG, FDs, Count, PG_Map, PG_First, PG_Last);

         Timeout_Ms := 100;
         for I in Srv.Files'Range loop
            if Srv.Files (I).Active then
               Timeout_Ms := 1;
               exit;
            end if;
         end loop;
         Timeout_Ms := PG_Driver.Next_Reconnect_Timeout_Ms
           (Srv.PG, Timeout_Ms);

         if Srv.Shutting_Down then
            if Clock >= Srv.Deadline then
               exit Event_Loop;
            end if;
            declare
               Rem_Ms : constant Integer :=
                 Integer (To_Duration (Srv.Deadline - Clock) * 1_000.0);
            begin
               Timeout_Ms := Integer'Max (1, Integer'Min (Timeout_Ms, Rem_Ms));
            end;
         end if;

         POSIX.Poll_FDs (FDs, Count, Timeout_Ms, Ready, Poll_OK);
         exit Event_Loop when not Poll_OK;

         if Ready > 0 then
            if Sig_Pos > 0
              and then POSIX.Event_Set (FDs (Sig_Pos).Revents, POSIX.POLLIN)
            then
               POSIX.Drain_Signal_FD (Srv.Sig_FD, Got_Sig);
               if Got_Sig then
                  Begin_Graceful_Shutdown (Srv);
               end if;
            end if;

            if Listen_Pos > 0
              and then POSIX.Event_Set (FDs (Listen_Pos).Revents, POSIX.POLLIN)
            then
               Accept_Pending_Clients (Srv);
            end if;

            if HTTP_Last >= HTTP_First then
               for P in HTTP_First .. HTTP_Last loop
                  if FDs (P).Revents /= 0 then
                     Handle_HTTP_IO
                       (Srv, Positive (HTTP_Map (P)), FDs (P).Revents);
                  end if;
               end loop;
            end if;

            if PG_Last >= PG_First then
               PG_Driver.Step (Srv.PG, FDs, PG_First, PG_Last, PG_Map);
               Deliver_DB_Replies (Srv);
            end if;
         end if;
      end loop Event_Loop;

      --  Final clean GOAWAY (phase 2), flush & close for all sockets.
      for I in Srv.Conns'Range loop
         declare
            C    : constant HTTP_Conn_Access := Srv.Conns (I);
            Stat : HTTP2.Types.Protocol_Status;
         begin
            if C /= null and then C.Active then
               if C.Sess.Conn.State /= HTTP2.Connection.Closed then
                  HTTP2.Connection.Queue_GoAway
                    (C.Sess.Conn,
                     C.Sess.Conn.Streams.Last_Peer_Stream_ID,
                     HTTP2.Types.Err_No_Error,
                     Stat);
                  if not HTTP2.Types.Is_OK (Stat) then
                     null;
                  end if;
               end if;
               Flush_HTTP_Tx (C, Send_OK);
               Close_HTTP_Conn (Srv, I);
            end if;
         end;
      end loop;

      PG_Driver.Shutdown_And_Close_All (Srv.PG);
      POSIX.Close_FD (Srv.Listen_FD);
      POSIX.Close_FD (Srv.Sig_FD);
   end Run;

end HTTP2_Webserver.Server;
