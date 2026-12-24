--  Unit tests for the PG_Pooler SPARK Gold transaction-mode connection
--  pooler crate.

with Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Codec;
with PG_Wire.Frontend;
with PG_Wire.Backend;
with PG_Pooler.Types;
with PG_Pooler.Queue;
with PG_Pooler.Wire;
with PG_Pooler.Pool;
with PG_Pooler.RLS;
with PG_Pooler.Transaction;

procedure Test_PG_Pooler is
   use PG_Wire.Types;
   use PG_Wire.Codec;
   use PG_Wire.Frontend;
   use PG_Wire.Backend;
   use PG_Pooler.Types;
   use PG_Pooler.Queue;
   use PG_Pooler.Wire;
   use PG_Pooler.Pool;
   use PG_Pooler.RLS;
   use PG_Pooler.Transaction;
   use type Interfaces.Unsigned_8;

   procedure Assert (Cond : Boolean; Msg : String);
   function Make_Key
     (PID  : Int32;
      Len  : Cancel_Key_Length;
      Seed : Octet) return Cancel_Key;
   procedure Build_Ready_Frame
     (Tx   : Transaction_Status;
      Buf  : out Octet_Array;
      Last : out Byte_Count);
   procedure Build_Empty_Backend_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count);
   procedure Build_Command_Complete_Frame
     (Buf  : out Octet_Array;
      Last : out Byte_Count);
   procedure Build_Error_Frame
     (Severity : String;
      Code     : String;
      Buf      : out Octet_Array;
      Last     : out Byte_Count);
   procedure Build_Copy_Response_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count);
   procedure Build_Copy_Data_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count);

   procedure Test_Types;
   procedure Test_Queue;
   procedure Test_Wire;
   procedure Test_Pool_Mutual_Exclusion;
   procedure Test_Pool_Strict_Release;
   procedure Test_Pool_Wait_Queue;
   procedure Test_Pool_Cancel_Routing;
   procedure Test_RLS;
   procedure Test_Transaction_UoW;

   procedure Assert (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Ada.Text_IO.Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Assert;

   function Make_Key
     (PID  : Int32;
      Len  : Cancel_Key_Length;
      Seed : Octet) return Cancel_Key
   is
      K : Cancel_Key :=
        (Backend_PID => PID,
         Key_Length  => Len,
         Key_Bytes   => [others => 0]);
   begin
      for I in 1 .. Len loop
         K.Key_Bytes (I) := Octet ((Natural (Seed) + I * 17) mod 256);
      end loop;
      return K;
   end Make_Key;

   procedure Build_Ready_Frame
     (Tx   : Transaction_Status;
      Buf  : out Octet_Array;
      Last : out Byte_Count)
   is
   begin
      Buf := [others => 0];
      Write_Typed_Header (Buf, Buf'First, Backend_Tag_Ready_For_Query, 1);
      Buf (Buf'First + 5) := To_Wire (Tx);
      Last := 6;
   end Build_Ready_Frame;

   procedure Build_Empty_Backend_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count)
   is
   begin
      Buf := [others => 0];
      Write_Typed_Header (Buf, Buf'First, Tag, 0);
      Last := 5;
   end Build_Empty_Backend_Frame;

   procedure Build_Command_Complete_Frame
     (Buf  : out Octet_Array;
      Last : out Byte_Count)
   is
      Tag_Str : constant Octet_Array := From_String ("SELECT 1");
      Next_P  : Cursor_Index;
      Status  : Wire_Status;
   begin
      Buf := [others => 0];
      Write_Typed_Header
        (Buf, Buf'First, Backend_Tag_Command_Complete, Tag_Str'Length + 1);
      Encode_CString (Tag_Str, Buf, Buf'First + 5, Next_P, Status);
      Assert (Is_OK (Status), "Build_Command_Complete_Frame");
      Last := Next_P - Buf'First;
   end Build_Command_Complete_Frame;

   procedure Build_Error_Frame
     (Severity : String;
      Code     : String;
      Buf      : out Octet_Array;
      Last     : out Byte_Count)
   is
      Sev_B  : constant Octet_Array := From_String (Severity);
      Code_B : constant Octet_Array := From_String (Code);
      Pos    : Cursor_Index;
      Next_P : Cursor_Index;
      Status : Wire_Status;
      Pay    : Byte_Count;
   begin
      Buf := [others => 0];
      Pos := Buf'First + 5;
      Buf (Pos) := Err_Field_Severity_Unloc;
      Encode_CString (Sev_B, Buf, Pos + 1, Next_P, Status);
      Assert (Is_OK (Status), "Build_Error_Frame sev");
      Pos := Next_P;
      Buf (Pos) := Err_Field_Code;
      Encode_CString (Code_B, Buf, Pos + 1, Next_P, Status);
      Assert (Is_OK (Status), "Build_Error_Frame code");
      Pos := Next_P;
      Buf (Pos) := 0;
      Pay := (Pos + 1) - (Buf'First + 5);
      Write_Typed_Header (Buf, Buf'First, Backend_Tag_Error_Response, Pay);
      Last := 5 + Pay;
   end Build_Error_Frame;

   procedure Build_Copy_Response_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count)
   is
   begin
      Buf := [others => 0];
      Write_Typed_Header (Buf, Buf'First, Tag, 5);
      Buf (Buf'First + 5) := 0;
      Encode_Int16 (Buf, Buf'First + 6, 1);
      Encode_Int16 (Buf, Buf'First + 8, 0);
      Last := 10;
   end Build_Copy_Response_Frame;

   procedure Build_Copy_Data_Frame
     (Tag  : Octet;
      Buf  : out Octet_Array;
      Last : out Byte_Count)
   is
   begin
      Buf := [others => 0];
      Write_Typed_Header (Buf, Buf'First, Tag, 2);
      Buf (Buf'First + 5) := Character'Pos ('a');
      Buf (Buf'First + 6) := Character'Pos ('b');
      Last := 7;
   end Build_Copy_Data_Frame;

   procedure Test_Types is
      K1, K2, K3 : Cancel_Key;
   begin
      K1 := (Backend_PID => 42,
             Key_Length  => 8,
             Key_Bytes   => [1 => 10, 2 => 20, 3 => 30, 4 => 40,
                             5 => 50, 6 => 60, 7 => 70, 8 => 80,
                             others => 99]);
      K2 := (Backend_PID => 42,
             Key_Length  => 8,
             Key_Bytes   => [1 => 10, 2 => 20, 3 => 30, 4 => 40,
                             5 => 50, 6 => 60, 7 => 70, 8 => 80,
                             others => 11]);
      Assert (Cancel_Keys_Equal (K1, K2),
              "Cancel_Keys_Equal ignores trailing unused bytes");

      K3 := Normalize_Cancel_Key (K1);
      Assert (Cancel_Keys_Equal (K1, K3),
              "Normalized key equals original");
      Assert (K3.Key_Bytes (9) = 0 and then K3.Key_Bytes (256) = 0,
              "Normalized key zeroes trailing bytes");

      K2.Key_Bytes (8) := 81;
      Assert (not Cancel_Keys_Equal (K1, K2),
              "Cancel_Keys_Equal detects byte mismatch");

      K2.Key_Bytes (8) := 80;
      K2.Key_Length := 9;
      Assert (not Cancel_Keys_Equal (K1, K2),
              "Cancel_Keys_Equal detects length mismatch");

      K2.Key_Length := 8;
      K2.Backend_PID := 43;
      Assert (not Cancel_Keys_Equal (K1, K2),
              "Cancel_Keys_Equal detects PID mismatch");
   end Test_Types;

   procedure Test_Queue is
      Q       : Wait_Queue;
      Ok      : Boolean;
      Removed : Boolean;
      Pos     : Queue_Count;
      C       : Client_Id;
   begin
      Initialize (Q, Capacity => 4);
      Assert (Is_Empty (Q) and then not Is_Full (Q),
              "Queue starts empty");

      Dequeue (Q, C, Ok);
      Assert (not Ok, "Dequeue on empty returns Found=False");

      Enqueue (Q, 10, Ok);
      Assert (Ok, "Enqueue 10");
      Enqueue (Q, 20, Ok);
      Assert (Ok, "Enqueue 20");
      Enqueue (Q, 30, Ok);
      Assert (Ok, "Enqueue 30");
      Enqueue (Q, 40, Ok);
      Assert (Ok and then Is_Full (Q), "Enqueue 40 fills queue");

      Enqueue (Q, 50, Ok);
      Assert (not Ok and then Q.Count = 4,
              "Enqueue on full queue fails without mutating");

      Dequeue (Q, C, Ok);
      Assert (Ok and then C = 10, "Dequeue 1 -> 10");
      Dequeue (Q, C, Ok);
      Assert (Ok and then C = 20, "Dequeue 2 -> 20");

      Enqueue (Q, 50, Ok);
      Assert (Ok, "Enqueue 50 wrapped");
      Enqueue (Q, 60, Ok);
      Assert (Ok and then Is_Full (Q), "Enqueue 60 wrapped");

      Remove (Q, 40, Removed, Pos);
      Assert (Removed and then Pos = 1 and then Q.Count = 3,
              "Remove middle element 40");
      Assert (not Contains (Q, 40), "40 no longer in queue");

      Remove (Q, 64, Removed, Pos);
      Assert (not Removed and then Pos = 0 and then Q.Count = 3,
              "Remove missing element returns False");

      Remove (Q, 30, Removed, Pos);
      Assert (Removed and then Pos = 0 and then Q.Count = 2,
              "Remove head 30");
      Remove (Q, 60, Removed, Pos);
      Assert (Removed and then Pos = 1 and then Q.Count = 1,
              "Remove tail 60");

      Dequeue (Q, C, Ok);
      Assert (Ok and then C = 50 and then Is_Empty (Q),
              "Final remaining element is 50");
   end Test_Queue;

   procedure Test_Wire is
      Buf      : Octet_Array (1 .. 512) := [others => 0];
      Last     : Byte_Count := 0;
      Status   : Wire_Status;
      F_Kind   : Frontend_Message_Kind;
      B_Kind   : Backend_Message_Kind;
      Hdr      : Message_Header;
      Key_In   : Cancel_Key;
      Key_Out  : Cancel_Key;
      Fields   : Error_Notice_Fields;
      Tx       : Transaction_Status;
      Is_Fatal : Boolean;
      Sync_Bad : constant Octet_Array (1 .. 6) :=
        [1 => Frontend_Tag_Sync, 2 => 0, 3 => 0, 4 => 0, 5 => 5, 6 => 0];
      Bad_Tag  : constant Octet_Array (1 .. 5) :=
        [1 => 16#7F#, 2 => 0, 3 => 0, 4 => 0, 5 => 4];
      Fatal_Pl : constant Octet_Array :=
        [1  => Err_Field_Severity_Unloc,
         2  => Character'Pos ('F'), 3 => Character'Pos ('A'),
         4  => Character'Pos ('T'), 5 => Character'Pos ('A'),
         6  => Character'Pos ('L'), 7 => 0,
         8  => Err_Field_Code,
         9  => Character'Pos ('5'), 10 => Character'Pos ('7'),
         11 => Character'Pos ('P'), 12 => Character'Pos ('0'),
         13 => Character'Pos ('1'), 14 => 0,
         15 => 0];
      Panic_Pl : constant Octet_Array :=
        [1  => Err_Field_Severity,
         2  => Character'Pos ('P'), 3 => Character'Pos ('A'),
         4  => Character'Pos ('N'), 5 => Character'Pos ('I'),
         6  => Character'Pos ('C'), 7 => 0,
         8  => 0];
   begin
      Encode_Query (From_String ("SELECT 1"), Buf, Last, Status);
      Assert (Is_OK (Status), "Encode_Query OK");
      Inspect_Frontend_Frame (Buf (1 .. Last), F_Kind, Hdr, Status);
      Assert (Is_OK (Status) and then F_Kind = FMsg_Query
                and then Hdr.Total_Size = Last,
              "Inspect_Frontend_Frame Query");

      Encode_Sync (Buf, Last, Status);
      Assert (Is_OK (Status), "Encode_Sync OK");
      Inspect_Frontend_Frame (Buf (1 .. Last), F_Kind, Hdr, Status);
      Assert (Is_OK (Status) and then F_Kind = FMsg_Sync
                and then Hdr.Total_Size = 5,
              "Inspect_Frontend_Frame Sync");

      Inspect_Frontend_Frame (Sync_Bad, F_Kind, Hdr, Status);
      Assert (Status.Error = Invalid_Frame_Length,
              "Reject Sync with non-zero payload");

      Inspect_Frontend_Frame (Bad_Tag, F_Kind, Hdr, Status);
      Assert (Status.Error = Invalid_Tag,
              "Reject unknown frontend tag");

      Key_In := (Backend_PID => 12_345,
                 Key_Length  => 4,
                 Key_Bytes   => [1 => 1, 2 => 2, 3 => 3, 4 => 4, others => 0]);
      Encode_Backend_Key_Data
        (Key_In, Protocol_Version_3_0, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 13,
              "Encode_Backend_Key_Data v3.0");
      Inspect_Backend_Frame (Buf (1 .. Last), B_Kind, Hdr, Status);
      Assert (Is_OK (Status) and then B_Kind = Msg_Backend_Key_Data,
              "Inspect_Backend_Frame BackendKeyData v3.0");
      Decode_Backend_Key_Data
        (Buf (6 .. Last), Protocol_Version_3_0, Key_Out, Status);
      Assert (Is_OK (Status) and then Cancel_Keys_Equal (Key_In, Key_Out),
              "Round-trip BackendKeyData v3.0");

      Key_In.Key_Length := 32;
      for I in 1 .. 32 loop
         Key_In.Key_Bytes (I) := Octet (I * 3);
      end loop;
      Encode_Backend_Key_Data
        (Key_In, Protocol_Version_3_2, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 41,
              "Encode_Backend_Key_Data v3.2 32B");
      Decode_Backend_Key_Data
        (Buf (6 .. Last), Protocol_Version_3_2, Key_Out, Status);
      Assert (Is_OK (Status) and then Cancel_Keys_Equal (Key_In, Key_Out),
              "Round-trip BackendKeyData v3.2 32B");

      Key_In.Key_Length := 256;
      for I in 1 .. 256 loop
         Key_In.Key_Bytes (I) := Octet (I mod 251);
      end loop;
      Encode_Backend_Key_Data
        (Key_In, Protocol_Version_3_2, Buf, Last, Status);
      Assert (Is_OK (Status) and then Last = 265,
              "Encode_Backend_Key_Data v3.2 256B");
      Decode_Backend_Key_Data
        (Buf (6 .. Last), Protocol_Version_3_2, Key_Out, Status);
      Assert (Is_OK (Status) and then Cancel_Keys_Equal (Key_In, Key_Out),
              "Round-trip BackendKeyData v3.2 256B");

      Encode_Error_And_Ready
        (From_String ("53300"), From_String ("wait queue full"),
         Buf, Last, Status);
      Assert (Is_OK (Status), "Encode_Error_And_Ready OK");
      Inspect_Backend_Frame (Buf (1 .. Last), B_Kind, Hdr, Status);
      Assert (Is_OK (Status) and then B_Kind = Msg_Error_Response
                and then Hdr.Total_Size = Last - 6,
              "ErrorResponse frame precedes ReadyForQuery");
      Decode_Error_Or_Notice (Buf (6 .. Hdr.Total_Size), Fields, Status);
      Check_Fatal_Error_Response
        (Buf (6 .. Hdr.Total_Size), Is_Fatal, Status);
      Assert (Is_OK (Status) and then Fields.Has_Code
                and then Span_Equals
                           (Buf (6 .. Hdr.Total_Size),
                            Fields.Code, From_String ("53300"))
                and then not Is_Fatal,
              "Non-fatal ERROR decoded");
      Inspect_Backend_Frame
        (Buf (Hdr.Total_Size + 1 .. Last), B_Kind, Hdr, Status);
      Assert (Is_OK (Status) and then B_Kind = Msg_Ready_For_Query
                and then Hdr.Total_Size = 6,
              "ReadyForQuery frame follows ErrorResponse");
      Decode_Ready_For_Query
        (Buf (Last .. Last), Tx, Status);
      Assert (Is_OK (Status) and then Tx = Tx_Idle,
              "ReadyForQuery Tx = Tx_Idle");

      Check_Fatal_Error_Response (Fatal_Pl, Is_Fatal, Status);
      Assert (Is_OK (Status) and then Is_Fatal,
              "Detects FATAL severity");
      Check_Fatal_Error_Response (Panic_Pl, Is_Fatal, Status);
      Assert (Is_OK (Status) and then Is_Fatal,
              "Detects PANIC severity");
   end Test_Wire;

   procedure Test_Pool_Mutual_Exclusion is
      Pool   : Pool_State;
      Cfg    : constant Pool_Config :=
        (Client_Cap => 4, Server_Cap => 2, Queue_Cap => 2);
      C1, C2, C3, C4, Extra_C : Client_Id;
      S1, S2, Extra_S         : Server_Id;
      Wake   : Wakeup_Result;
      Err    : Pool_Error;
      Buf    : Octet_Array (1 .. 256) := [others => 0];
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      C_Res  : Client_Step_Result;
      B_Res  : Backend_Step_Result;
   begin
      Initialize (Pool, Cfg);
      Assert (Pool_Invariant (Pool), "Initial invariant");

      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (101, 16, 1), S1, Wake, Err);
      Assert (Err = Pool_OK and then not Wake.Has_Woken_Client, "Reg S1");
      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (102, 16, 2), S2, Wake, Err);
      Assert (Err = Pool_OK and then not Wake.Has_Woken_Client, "Reg S2");
      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (103, 16, 3),
         Extra_S, Wake, Err);
      Assert (Err = Pool_Full, "Server cap enforced");

      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (201, 16, 4), C1, Err);
      Assert (Err = Pool_OK, "Reg C1");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (202, 16, 5), C2, Err);
      Assert (Err = Pool_OK, "Reg C2");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (203, 16, 6), C3, Err);
      Assert (Err = Pool_OK, "Reg C3");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (204, 16, 7), C4, Err);
      Assert (Err = Pool_OK, "Reg C4");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (205, 16, 8), Extra_C, Err);
      Assert (Err = Pool_Full, "Client cap enforced");

      Assert (Active_Client_Count (Pool) = 4
                and then Active_Server_Count (Pool) = 2
                and then Idle_Server_Count (Pool) = 2,
              "Active/idle counts match");

      Encode_Query (From_String ("SELECT 1"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Encode query");

      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server
                and then C_Res.Target_Server = S1,
              "C1 -> S1");
      On_Client_Frame (Pool, C2, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server
                and then C_Res.Target_Server = S2,
              "C2 -> S2 (disjoint from S1)");
      Assert (Idle_Server_Count (Pool) = 0, "No idle servers left");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released and then B_Res.Target_Client = C1
                and then Server_Status (Pool, S1) = Server_Idle
                and then Client_Status (Pool, C1) = Client_Idle,
              "S1 released from C1");
      Assert (Server_Status (Pool, S2) = Server_Assigned
                and then Client_Status (Pool, C2) = Client_Assigned,
              "C2 <-> S2 unaffected");

      Encode_Query (From_String ("SELECT 2"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Encode query 2");
      On_Client_Frame (Pool, C3, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server
                and then C_Res.Target_Server = S1,
              "C3 gets freed S1 while S2 remains exclusively C2's");
      Assert (Pool_Invariant (Pool), "Invariant preserved");
   end Test_Pool_Mutual_Exclusion;

   procedure Test_Pool_Strict_Release is
      Pool   : Pool_State;
      Cfg    : constant Pool_Config :=
        (Client_Cap => 4, Server_Cap => 4, Queue_Cap => 4);
      C1, C2 : Client_Id;
      S1, S2 : Server_Id;
      Wake   : Wakeup_Result;
      Err    : Pool_Error;
      Buf    : Octet_Array (1 .. 512) := [others => 0];
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      C_Res  : Client_Step_Result;
      B_Res  : Backend_Step_Result;
      Taint  : Boolean;
      Aff_S  : Server_Id;
      Aff_F  : Boolean;
      Aff_C  : Client_Id;
      Empty_O : constant OID_Array (1 .. 0) := [others => 0];
      Empty_F : constant Format_Code_Array (1 .. 0) := [others => Format_Text];
      Empty_V : constant Nullable_Span_Array (1 .. 0) :=
        [others => (Is_Null => True, Span => (1, 0))];
      Empty_B : constant Octet_Array (1 .. 0) := [others => 0];
   begin
      Initialize (Pool, Cfg);
      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (10, 16, 1), S1, Wake, Err);
      Assert (Err = Pool_OK, "Reg S1");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (20, 16, 2), C1, Err);
      Assert (Err = Pool_OK, "Reg C1");

      --  1. Explicit transaction: 'T' must NOT release; 'I' on COMMIT releases
      Encode_Query (From_String ("BEGIN"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "BEGIN");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Forward BEGIN");

      Build_Command_Complete_Frame (Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released,
              "CommandComplete keeps link");

      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Assigned,
              "ReadyForQuery('T') MUST NOT release");

      --  2. Failed transaction ('E') must NOT release until ROLLBACK -> 'I'
      Encode_Query (From_String ("BAD SQL"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "BAD SQL");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Forward BAD SQL");

      Build_Error_Frame ("ERROR", "42601", Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released,
              "Non-fatal ERROR keeps link");

      Build_Ready_Frame (Tx_Failed_Transaction, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Assigned,
              "ReadyForQuery('E') MUST NOT release");

      Encode_Query (From_String ("ROLLBACK"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "ROLLBACK");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Forward ROLLBACK");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_And_Release
                and then B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Idle
                and then Client_Status (Pool, C1) = Client_Idle,
              "ReadyForQuery('I') after ROLLBACK releases");

      --  3. Extended query pipelining (2 Syncs) + Flush + trailing Parse
      Encode_Parse
        (From_String ("s1"), From_String ("SELECT 1"), Empty_O,
         Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Parse 1");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd Parse 1");

      Encode_Flush (Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Flush");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd Flush");

      Encode_Sync (Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Sync 1");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd Sync 1");

      Encode_Bind
        (From_String (""), From_String ("s1"), Empty_F, Empty_V, Empty_B,
         Empty_F, Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Bind 2");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd Bind 2");

      --  ReadyForQuery('I') for Sync 1 must NOT release due to unsynced Bind
      Build_Empty_Backend_Frame (Backend_Tag_Parse_Complete, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client, "ParseComplete");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Assigned,
              "ReadyForQuery('I') MUST NOT release with unsynced Bind");

      Encode_Sync (Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Sync 2");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd Sync 2");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Idle,
              "Second Sync ReadyForQuery('I') releases");

      --  4. COPY IN (CopyData + CopyDone) & COPY IN aborted by CopyFail
      Encode_Query (From_String ("COPY t FROM STDIN"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "COPY IN");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd COPY IN");

      Build_Copy_Response_Frame (Backend_Tag_Copy_In_Response, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_To_Client
                and then not B_Res.Server_Released,
              "CopyInResponse keeps link");

      Build_Copy_Data_Frame (Frontend_Tag_Copy_Data, Buf, Last);
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd CopyData");

      Encode_Copy_Done (Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "CopyDone");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd CopyDone");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Idle,
              "COPY IN releases after CopyDone + ReadyForQuery('I')");

      --  COPY IN aborted via CopyFail
      Encode_Query (From_String ("COPY t FROM STDIN"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "COPY IN 2");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Build_Copy_Response_Frame (Backend_Tag_Copy_In_Response, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Encode_Copy_Fail (From_String ("abort"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "CopyFail");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "Fwd CopyFail");
      Build_Error_Frame ("ERROR", "57014", Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (not B_Res.Server_Released, "Error after CopyFail");
      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released, "ReadyForQuery('I') after CopyFail");

      --  5. COPY OUT
      Encode_Query (From_String ("COPY t TO STDOUT"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "COPY OUT");
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Build_Copy_Response_Frame (Backend_Tag_Copy_Out_Response, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Build_Copy_Data_Frame (Backend_Tag_Copy_Data, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Build_Empty_Backend_Frame (Backend_Tag_Copy_Done, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released,
              "COPY OUT releases on ReadyForQuery('I')");

      --  6. Idle server async Notice consumed; unexpected DataRow taints
      Build_Error_Frame ("NOTICE", "00000", Buf, Last);
      Buf (Buf'First) := Backend_Tag_Notice_Response;
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Consume
                and then Server_Status (Pool, S1) = Server_Idle,
              "Idle NoticeResponse consumed");

      --  7. FATAL error response forward-and-taint
      Encode_Query (From_String ("SELECT 1"), Buf, Last, W_Stat);
      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Build_Error_Frame ("FATAL", "57P01", Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Action = Backend_Act_Forward_And_Taint
                and then not B_Res.Server_Released
                and then Server_Status (Pool, S1) = Server_Tainted
                and then Client_Status (Pool, C1) = Client_Errored,
              "FATAL error taints server and errors client");

      --  8. Client Terminate ('X') while assigned taints server
      Disconnect_Client (Pool, C1, Taint, Aff_S);
      Assert (not Taint, "C1 already unlinked");
      Disconnect_Server (Pool, S1, Aff_F, Aff_C);
      Assert (not Aff_F, "S1 already unlinked");

      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (11, 16, 3), S2, Wake, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (21, 16, 4), C2, Err);
      Encode_Query (From_String ("BEGIN"), Buf, Last, W_Stat);
      On_Client_Frame (Pool, C2, Buf (1 .. Last), C_Res);
      Encode_Terminate (Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Encode Terminate");
      On_Client_Frame (Pool, C2, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Close_Both
                and then C_Res.Target_Server = S2
                and then Server_Status (Pool, S2) = Server_Tainted
                and then Client_Status (Pool, C2) = Client_Terminated,
              "Terminate while assigned taints server");
      Assert (Pool_Invariant (Pool), "Invariant preserved");
   end Test_Pool_Strict_Release;

   procedure Test_Pool_Wait_Queue is
      Pool   : Pool_State;
      Cfg    : constant Pool_Config :=
        (Client_Cap => 6, Server_Cap => 2, Queue_Cap => 3);
      C1, C2, C3, C4, C5 : Client_Id;
      S1, S2             : Server_Id;
      Wake   : Wakeup_Result;
      Err    : Pool_Error;
      W_Err  : Error_Kind;
      Buf    : Octet_Array (1 .. 256) := [others => 0];
      Last   : Byte_Count;
      W_Stat : Wire_Status;
      C_Res  : Client_Step_Result;
      B_Res  : Backend_Step_Result;
      Taint  : Boolean;
      Aff_S  : Server_Id;
   begin
      Initialize (Pool, Cfg);
      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (101, 16, 1), S1, Wake, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (201, 16, 2), C1, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (202, 16, 3), C2, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (203, 16, 4), C3, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (204, 16, 5), C4, Err);
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (205, 16, 6), C5, Err);

      Encode_Query (From_String ("SELECT 1"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Query");

      On_Client_Frame (Pool, C1, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "C1 gets S1");

      On_Client_Frame (Pool, C2, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Queued, "C2 queued (1/3)");
      On_Client_Frame (Pool, C3, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Queued, "C3 queued (2/3)");
      On_Client_Frame (Pool, C4, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Queued, "C4 queued (3/3)");
      Assert (Wait_Queue_Length (Pool) = 3, "Queue full at 3");

      On_Client_Frame (Pool, C5, Buf (1 .. Last), C_Res);
      Assert (C_Res.Action = Client_Act_Queue_Full
                and then C_Res.Error = Pool_Wait_Queue_Full
                and then Client_Status (Pool, C5) = Client_Idle,
              "C5 rejected with Queue_Full and stays Client_Idle");

      --  Disconnect middle waiter C3; remaining FIFO order is [C2, C4]
      Disconnect_Client (Pool, C3, Taint, Aff_S);
      Assert (not Taint and then Wait_Queue_Length (Pool) = 2,
              "Waiter C3 removed cleanly");

      --  S1 ReadyForQuery('I') wakes C2 (FIFO head)
      Build_Ready_Frame (Tx_Idle, Buf, Last);
      On_Backend_Frame (Pool, S1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Server_Released
                and then B_Res.Target_Client = C1
                and then B_Res.Has_Woken_Client
                and then B_Res.Woken_Client = C2
                and then Client_Status (Pool, C2) = Client_Assigned
                and then Wait_Queue_Length (Pool) = 1,
              "S1 release wakes FIFO head C2");

      --  Register second server from BackendKeyData -> wakes C4
      Encode_Backend_Key_Data
        (Make_Key (102, 32, 9), Protocol_Version_3_2, Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Encode BackendKeyData");
      Register_Server_From_Key_Data
        (Pool, Protocol_Version_3_2, Buf (6 .. Last),
         S2, Wake, Err, W_Err);
      Assert (Err = Pool_OK and then W_Err = No_Error
                and then Wake.Has_Woken_Client
                and then Wake.Woken_Client = C4
                and then Wait_Queue_Length (Pool) = 0,
              "Register_Server_From_Key_Data wakes FIFO head C4");
      Assert (Pool_Invariant (Pool), "Invariant preserved");
   end Test_Pool_Wait_Queue;

   procedure Test_Pool_Cancel_Routing is
      Pool    : Pool_State;
      Cfg     : constant Pool_Config :=
        (Client_Cap => 4, Server_Cap => 2, Queue_Cap => 2);
      C1, C2  : Client_Id;
      S1      : Server_Id;
      Wake    : Wakeup_Result;
      Err     : Pool_Error;
      Syn_1   : constant Cancel_Key := Make_Key (9001, 4, 11);
      Syn_2   : constant Cancel_Key := Make_Key (9002, 256, 22);
      Real_1  : constant Cancel_Key := Make_Key (5001, 32, 33);
      Bad_Key : Cancel_Key := Syn_1;
      Pkt     : Octet_Array (1 .. 300) := [others => 0];
      Out_Pkt : Octet_Array (1 .. 300) := [others => 0];
      Pkt_Len : Byte_Count;
      Out_Len : Byte_Count;
      W_Stat  : Wire_Status;
      C_Res   : Client_Step_Result;
      B_Res   : Backend_Step_Result;
      R_Res   : Cancel_Route_Result;
      Dec_Key : Cancel_Key;
      Bad_Pkt : constant Octet_Array (1 .. 15) := [others => 0];
   begin
      Initialize (Pool, Cfg);
      Register_Server (Pool, Protocol_Version_3_2, Real_1, S1, Wake, Err);
      Assert (Err = Pool_OK, "Reg S1 (v3.2, 32B)");

      --  v3.0 client (4B key) + v3.2 client (256B key)
      Register_Client (Pool, Protocol_Version_3_0, Syn_1, C1, Err);
      Assert (Err = Pool_OK, "Reg C1 (v3.0, 4B)");
      Register_Client (Pool, Protocol_Version_3_2, Syn_1, C2, Err);
      Assert (Err = Pool_Duplicate_Cancel_Key,
              "Duplicate synthetic cancel key rejected");
      Register_Client (Pool, Protocol_Version_3_2, Syn_2, C2, Err);
      Assert (Err = Pool_OK, "Reg C2 (v3.2, 256B)");

      --  Unlinked Client_Idle drops CancelRequest
      Encode_Cancel_Request
        (Syn_1, Protocol_Version_3_0, Pkt, Pkt_Len, W_Stat);
      Assert (Is_OK (W_Stat), "Encode Syn_1 cancel");
      Route_Cancel_Packet
        (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Drop_Unlinked and then Out_Len = 0,
              "Drop cancel when client is idle");

      --  Unknown (1-bit flipped) drops CancelRequest
      Bad_Key.Key_Bytes (1) := Bad_Key.Key_Bytes (1) xor 16#01#;
      Encode_Cancel_Request
        (Bad_Key, Protocol_Version_3_0, Pkt, Pkt_Len, W_Stat);
      Route_Cancel_Packet (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Drop_Unknown and then Out_Len = 0,
              "Drop cancel for 1-bit flipped key");

      --  Malformed packet drops CancelRequest
      Route_Cancel_Packet (Pool, Bad_Pkt, Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Drop_Invalid and then Out_Len = 0,
              "Drop malformed cancel packet");

      --  Assign C1 -> S1, queue C2
      Encode_Query (From_String ("SELECT pg_sleep(5)"), Pkt, Pkt_Len, W_Stat);
      On_Client_Frame (Pool, C1, Pkt (1 .. Pkt_Len), C_Res);
      Assert (C_Res.Action = Client_Act_Forward_To_Server, "C1 -> S1");
      On_Client_Frame (Pool, C2, Pkt (1 .. Pkt_Len), C_Res);
      Assert (C_Res.Action = Client_Act_Queued, "C2 queued");

      --  C2 (waiting/unlinked) drops CancelRequest
      Encode_Cancel_Request
        (Syn_2, Protocol_Version_3_2, Pkt, Pkt_Len, W_Stat);
      Assert (Is_OK (W_Stat) and then Pkt_Len = 268, "Encode 256B cancel");
      Route_Cancel_Packet (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Drop_Unlinked and then Out_Len = 0,
              "Drop cancel when client is waiting");

      --  C1 (assigned to S1) routes Syn_1 -> Real_1 with S1's version/PID
      Encode_Cancel_Request
        (Syn_1, Protocol_Version_3_0, Pkt, Pkt_Len, W_Stat);
      Route_Cancel_Packet
        (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Forward
                and then R_Res.Matched_Client = C1
                and then R_Res.Target_Server = S1
                and then Out_Len = 12 + 32,
              "Route C1 v3.0 cancel to S1 v3.2 32B real key");
      Decode_Cancel_Request (Out_Pkt (1 .. Out_Len), Dec_Key, W_Stat);
      Assert (Is_OK (W_Stat) and then Cancel_Keys_Equal (Dec_Key, Real_1),
              "Decoded routed CancelRequest matches S1 Real_Key");

      --  Release S1 from C1 -> wakes C2; C1 cancel now drops, C2 forwards
      Build_Ready_Frame (Tx_Idle, Pkt, Pkt_Len);
      On_Backend_Frame (Pool, S1, Pkt (1 .. Pkt_Len), B_Res);
      Assert (B_Res.Server_Released and then B_Res.Woken_Client = C2,
              "S1 handed off to C2");

      Encode_Cancel_Request
        (Syn_1, Protocol_Version_3_0, Pkt, Pkt_Len, W_Stat);
      Route_Cancel_Packet
        (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Drop_Unlinked and then Out_Len = 0,
              "Stale C1 cancel immediately dropped after release");

      Encode_Cancel_Request
        (Syn_2, Protocol_Version_3_2, Pkt, Pkt_Len, W_Stat);
      Route_Cancel_Packet
        (Pool, Pkt (1 .. Pkt_Len), Out_Pkt, Out_Len, R_Res);
      Assert (R_Res.Action = Cancel_Forward
                and then R_Res.Matched_Client = C2
                and then R_Res.Target_Server = S1,
              "C2 256B cancel now routes to S1");
      Decode_Cancel_Request (Out_Pkt (1 .. Out_Len), Dec_Key, W_Stat);
      Assert (Is_OK (W_Stat) and then Cancel_Keys_Equal (Dec_Key, Real_1),
              "Decoded C2 routed CancelRequest matches S1 Real_Key");
   end Test_Pool_Cancel_Routing;

   procedure Test_RLS is
      B1, B2  : RLS_Binding;
      Ctx     : RLS_Context;
      Ok      : Boolean;
      Buf     : Octet_Array (1 .. 512) := [others => 0];
      Small   : Octet_Array (1 .. 20)  := [others => 0];
      Frames  : Set_Config_Frames;
      W_Stat  : Wire_Status;
      F_Kind  : Frontend_Message_Kind;
      Hdr     : Message_Header;
      Null_V  : constant Octet_Array (1 .. 3) :=
        [1 => Character'Pos ('a'), 2 => 0, 3 => Character'Pos ('b')];
      Too_Big : constant String (1 .. Max_Setting_Value_Length + 1) :=
        [others => 'x'];
      Long_N  : constant String (1 .. Max_Setting_Segment_Length + 1) :=
        [others => 'a'];
   begin
      --  Setting name syntax validation
      Assert (Is_Valid_Setting_Name (From_String ("app.tenant_id")),
              "Valid GUC name app.tenant_id");
      Assert (Is_Valid_Setting_Name (From_String ("_rls.org_123")),
              "Valid GUC name _rls.org_123");
      Assert (not Is_Valid_Setting_Name (From_String ("tenant_id")),
              "Reject unqualified name without dot");
      Assert (not Is_Valid_Setting_Name (From_String (".tenant")),
              "Reject leading dot");
      Assert (not Is_Valid_Setting_Name (From_String ("app.")),
              "Reject trailing dot");
      Assert (not Is_Valid_Setting_Name (From_String ("app.a.b")),
              "Reject multiple dots");
      Assert (not Is_Valid_Setting_Name (From_String ("1app.tenant")),
              "Reject leading digit in prefix");
      Assert (not Is_Valid_Setting_Name (From_String ("app.1tenant")),
              "Reject leading digit in suffix");
      Assert (not Is_Valid_Setting_Name (From_String ("app.x; DROP TABLE")),
              "Reject SQL metacharacters in setting name");
      Assert (not Is_Valid_Setting_Name (From_String (Long_N & ".x")),
              "Reject >63-byte prefix segment");

      --  Setting value validation
      Assert (Is_Valid_Setting_Value (From_String ("")),
              "Empty setting value is valid");
      Assert (Is_Valid_Setting_Value (From_String ("tenant-42; 'quoted'")),
              "Arbitrary non-NUL text value is safely parameterized");
      Assert (not Is_Valid_Setting_Value (Null_V),
              "Reject embedded NUL in setting value");
      Assert (not Is_Valid_Setting_Value (From_String (Too_Big)),
              "Reject setting value > Max_Setting_Value_Length");

      --  Make_Binding & RLS_Context duplicate / capacity checks
      Make_Binding_From_Strings
        ("app.tenant_id", "tenant-abc-123", B1, Ok);
      Assert (Ok and then Is_Valid_Binding (B1), "Make valid tenant binding");

      Make_Binding_From_Strings ("bad_name", "val", B2, Ok);
      Assert (not Ok and then not Is_Valid_Binding (B2),
              "Reject invalid binding name");

      Ctx := Empty_Context;
      Assert (Ctx.Count = 0 and then Is_Valid_Context (Ctx), "Empty context");
      Add_Binding (Ctx, B1, Ok);
      Assert (Ok and then Ctx.Count = 1, "Add first binding");
      Add_Binding (Ctx, B1, Ok);
      Assert (not Ok and then Ctx.Count = 1, "Reject duplicate setting name");

      Make_Tenant_User_Context ("tenant-1", "user-99", Ctx, Ok);
      Assert (Ok and then Ctx.Count = 2 and then Is_Valid_Context (Ctx),
              "Make_Tenant_User_Context builds 2 valid bindings");

      --  Encode_Set_Config Extended Query framing verification
      Encode_Set_Config (Ctx.Bindings (1), Buf, Frames, W_Stat);
      Assert (Is_OK (W_Stat) and then Frames_In_Bounds (Frames, Buf),
              "Encode_Set_Config succeeds");

      Inspect_Frontend_Frame
        (Buf (Frames.Parse_Frame.First ..
                Frames.Parse_Frame.First + Frames.Parse_Frame.Length - 1),
         F_Kind, Hdr, W_Stat);
      Assert (Is_OK (W_Stat) and then F_Kind = FMsg_Parse
                and then Hdr.Total_Size = Frames.Parse_Frame.Length,
              "Parse frame valid");
      --  Parse payload starts with unnamed statement "" (0x00) followed by
      --  "SELECT set_config($1, $2, true)" (0x00)
      Assert (Buf (Frames.Parse_Frame.First + 5) = 0,
              "Parse uses unnamed statement");
      Assert (Span_Equals
                (Buf,
                 (First  => Frames.Parse_Frame.First + 6,
                  Length => Set_Config_SQL'Length),
                 From_String (Set_Config_SQL)),
              "Parse SQL matches SELECT set_config($1, $2, true)");

      Inspect_Frontend_Frame
        (Buf (Frames.Bind_Frame.First ..
                Frames.Bind_Frame.First + Frames.Bind_Frame.Length - 1),
         F_Kind, Hdr, W_Stat);
      Assert (Is_OK (W_Stat) and then F_Kind = FMsg_Bind
                and then Hdr.Total_Size = Frames.Bind_Frame.Length,
              "Bind frame valid");

      Inspect_Frontend_Frame
        (Buf (Frames.Execute_Frame.First ..
                Frames.Execute_Frame.First + Frames.Execute_Frame.Length - 1),
         F_Kind, Hdr, W_Stat);
      Assert (Is_OK (W_Stat) and then F_Kind = FMsg_Execute
                and then Hdr.Total_Size = Frames.Execute_Frame.Length,
              "Execute frame valid");

      Inspect_Frontend_Frame
        (Buf (Frames.Sync_Frame.First ..
                Frames.Sync_Frame.First + Frames.Sync_Frame.Length - 1),
         F_Kind, Hdr, W_Stat);
      Assert (Is_OK (W_Stat) and then F_Kind = FMsg_Sync
                and then Hdr.Total_Size = 5,
              "Sync frame valid");

      --  Small buffer & invalid binding rejected
      Encode_Set_Config (Ctx.Bindings (1), Small, Frames, W_Stat);
      Assert (W_Stat.Error = Buffer_Too_Small and then Frames.Total_Length = 0,
              "Encode_Set_Config rejects too-small buffer");
      Encode_Set_Config (B2, Buf, Frames, W_Stat);
      Assert (not Is_OK (W_Stat) and then Frames.Total_Length = 0,
              "Encode_Set_Config rejects invalid binding");
   end Test_RLS;

   procedure Test_Transaction_UoW is
      Pool    : Pool_State;
      Cfg     : constant Pool_Config :=
        (Client_Cap => 4, Server_Cap => 1, Queue_Cap => 2);
      C1, C2  : Client_Id;
      S1      : Server_Id;
      Wake    : Wakeup_Result;
      Err     : Pool_Error;
      UoW1    : Unit_Of_Work;
      UoW2    : Unit_Of_Work;
      F_Res   : UoW_Frontend_Result;
      B_Res   : UoW_Backend_Result;
      Ctx     : RLS_Context;
      Ok      : Boolean;
      Frames  : Set_Config_Frames;
      Buf     : Octet_Array (1 .. 512) := [others => 0];
      Last    : Byte_Count;
      W_Stat  : Wire_Status;
      Taint   : Boolean;
      Aff_S   : Server_Id;
      Ser_RO  : constant Tx_Options :=
        (Isolation   => Isolation_Serializable,
         Access_Mode => Access_Read_Only,
         Deferrable  => True);
      Bad_Opt : constant Tx_Options :=
        (Isolation   => Isolation_Read_Committed,
         Access_Mode => Access_Read_Write,
         Deferrable  => True);
   begin
      Initialize (Pool, Cfg);
      Register_Server
        (Pool, Protocol_Version_3_2, Make_Key (301, 16, 1), S1, Wake, Err);
      Assert (Err = Pool_OK, "Reg S1");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (401, 16, 2), C1, Err);
      Assert (Err = Pool_OK, "Reg C1");
      Register_Client
        (Pool, Protocol_Version_3_2, Make_Key (402, 16, 3), C2, Err);
      Assert (Err = Pool_OK, "Reg C2");

      --  1. Happy path: BEGIN -> RLS (tenant + user) -> Work -> COMMIT -> 'I'
      Initialize_UoW (Pool, C1, UoW1);
      Assert (UoW_Invariant (UoW1, Pool) and then UoW1.Phase = UoW_Idle,
              "UoW1 initialized");

      --  Invalid options rejected cleanly
      Begin_Unit_Of_Work (Pool, UoW1, Bad_Opt, Buf, F_Res);
      Assert (F_Res.Error = UoW_Invalid_Options
                and then UoW1.Phase = UoW_Idle,
              "Invalid Tx_Options rejected");

      Begin_Unit_Of_Work (Pool, UoW1, Ser_RO, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK
                and then F_Res.Action = Client_Act_Forward_To_Server
                and then UoW1.Phase = UoW_Begin_Pending
                and then UoW1.Has_Server
                and then UoW1.Server = S1,
              "BEGIN forwarded to S1");

      Build_Command_Complete_Frame (Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK and then not B_Res.Server_Released
                and then UoW1.Phase = UoW_Begin_Pending,
              "CommandComplete keeps Begin_Pending");

      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK and then not B_Res.Server_Released
                and then UoW1.Phase = UoW_Active
                and then Server_Status (Pool, S1) = Server_Assigned,
              "ReadyForQuery('T') activates UoW without releasing S1");

      --  Apply tenant + user RLS bindings via SELECT set_config($1, $2, true)
      Make_Tenant_User_Context ("tenant-42", "user-7", Ctx, Ok);
      Assert (Ok, "Build tenant/user RLS context");

      for I in 1 .. Ctx.Count loop
         Apply_RLS_Binding (Pool, UoW1, Ctx.Bindings (I), Buf, Frames, F_Res);
         Assert (F_Res.Error = UoW_OK
                   and then UoW1.Phase = UoW_RLS_Pending
                   and then F_Res.Bytes_Written = Frames.Total_Length,
                 "Apply_RLS_Binding forwards 4 Extended Query frames");

         Build_Empty_Backend_Frame (Backend_Tag_Parse_Complete, Buf, Last);
         PG_Pooler.Transaction.On_Backend_Frame
           (Pool, UoW1, Buf (1 .. Last), B_Res);
         Assert (B_Res.Error = UoW_OK and then UoW1.Phase = UoW_RLS_Pending,
                 "RLS ParseComplete");

         Build_Empty_Backend_Frame (Backend_Tag_Bind_Complete, Buf, Last);
         PG_Pooler.Transaction.On_Backend_Frame
           (Pool, UoW1, Buf (1 .. Last), B_Res);
         Assert (B_Res.Error = UoW_OK and then UoW1.Phase = UoW_RLS_Pending,
                 "RLS BindComplete");

         Build_Command_Complete_Frame (Buf, Last);
         PG_Pooler.Transaction.On_Backend_Frame
           (Pool, UoW1, Buf (1 .. Last), B_Res);
         Assert (B_Res.Error = UoW_OK and then UoW1.Phase = UoW_RLS_Pending,
                 "RLS CommandComplete");

         Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
         PG_Pooler.Transaction.On_Backend_Frame
           (Pool, UoW1, Buf (1 .. Last), B_Res);
         Assert (B_Res.Error = UoW_OK
                   and then not B_Res.Server_Released
                   and then UoW1.Phase = UoW_Active,
                 "RLS ReadyForQuery('T') returns to UoW_Active");
      end loop;
      Assert (UoW1.RLS_Applied = 2, "Both RLS bindings applied");

      --  Application work query inside UoW
      Encode_Query (From_String ("SELECT id FROM items"), Buf, Last, W_Stat);
      Assert (Is_OK (W_Stat), "Encode work query");
      On_Work_Frame (Pool, UoW1, Buf (1 .. Last), F_Res);
      Assert (F_Res.Error = UoW_OK and then UoW1.Phase = UoW_Active,
              "On_Work_Frame forwarded");

      --  Commit rejected while work query still has Pending_Ready > 0
      Commit_Unit_Of_Work (Pool, UoW1, Buf, F_Res);
      Assert (F_Res.Error = UoW_Invalid_State
                and then UoW1.Phase = UoW_Active,
              "Commit rejected while work frame in flight");

      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK and then not B_Res.Server_Released
                and then UoW1.Phase = UoW_Active,
              "Work ReadyForQuery('T') keeps UoW_Active");

      --  Queue C2 BEGIN while C1 still holds the only server S1
      Initialize_UoW (Pool, C2, UoW2);
      Begin_Unit_Of_Work (Pool, UoW2, Default_Tx_Options, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK
                and then F_Res.Action = Client_Act_Queued
                and then UoW2.Phase = UoW_Begin_Queued
                and then not UoW2.Has_Server,
              "C2 BEGIN queued while C1 holds S1");

      --  C1 COMMIT -> ReadyForQuery('I') releases S1 and wakes C2!
      Commit_Unit_Of_Work (Pool, UoW1, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK
                and then UoW1.Phase = UoW_Commit_Pending
                and then F_Res.Bytes_Written = 12,
              "COMMIT forwarded");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK
                and then B_Res.Server_Released
                and then UoW1.Phase = UoW_Committed
                and then not UoW1.Has_Server
                and then Client_Status (Pool, C1) = Client_Idle
                and then B_Res.Has_Woken_Client
                and then B_Res.Woken_Client = C2,
              "COMMIT ReadyForQuery('I') releases S1 and wakes C2");

      --  2. C2 resumes queued BEGIN -> error -> Tx_Status='E' -> ROLLBACK
      Assert (UoW_Invariant (UoW2, Pool),
              "UoW2 invariant holds after wakeup");
      Resume_Queued_Begin (Pool, UoW2, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK
                and then UoW2.Phase = UoW_Begin_Pending
                and then UoW2.Server = S1,
              "C2 Resume_Queued_Begin forwards BEGIN to S1");

      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW2, Buf (1 .. Last), B_Res);
      Assert (UoW2.Phase = UoW_Active, "C2 UoW active");

      Encode_Query (From_String ("BAD SQL"), Buf, Last, W_Stat);
      On_Work_Frame (Pool, UoW2, Buf (1 .. Last), F_Res);
      Assert (F_Res.Error = UoW_OK, "C2 work query sent");

      Build_Error_Frame ("ERROR", "42601", Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW2, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK and then not B_Res.Server_Released,
              "Non-fatal error forwarded");

      Build_Ready_Frame (Tx_Failed_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW2, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK
                and then not B_Res.Server_Released
                and then UoW2.Phase = UoW_Failed,
              "ReadyForQuery('E') moves UoW2 to UoW_Failed without release");

      Rollback_Unit_Of_Work (Pool, UoW2, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK
                and then UoW2.Phase = UoW_Rollback_Pending
                and then F_Res.Bytes_Written = 14,
              "ROLLBACK forwarded from UoW_Failed");

      Build_Ready_Frame (Tx_Idle, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW2, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK
                and then B_Res.Server_Released
                and then UoW2.Phase = UoW_Rolled_Back
                and then Server_Status (Pool, S1) = Server_Idle,
              "ROLLBACK ReadyForQuery('I') releases S1 back to Server_Idle");

      --  3. Deferred constraint / serialization failure on COMMIT -> rollback
      Initialize_UoW (Pool, C1, UoW1);
      Begin_Unit_Of_Work (Pool, UoW1, Default_Tx_Options, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK, "C1 BEGIN #2");
      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (UoW1.Phase = UoW_Active, "C1 UoW #2 active");

      Commit_Unit_Of_Work (Pool, UoW1, Buf, F_Res);
      Assert (F_Res.Error = UoW_OK and then UoW1.Phase = UoW_Commit_Pending,
              "C1 COMMIT #2 pending");
      Build_Error_Frame ("ERROR", "40001", Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_OK and then UoW1.Saw_Error_In_Commit,
              "Serialization error recorded during COMMIT");
      Build_Ready_Frame (Tx_Idle, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (B_Res.Error = UoW_Commit_Aborted
                and then B_Res.Commit_Aborted
                and then B_Res.Server_Released
                and then UoW1.Phase = UoW_Rolled_Back
                and then Server_Status (Pool, S1) = Server_Idle,
              "Aborted COMMIT transitions to UoW_Rolled_Back and releases S1");

      --  4. Mid-transaction Abort_Unit_Of_Work taints assigned server
      Initialize_UoW (Pool, C1, UoW1);
      Begin_Unit_Of_Work (Pool, UoW1, Default_Tx_Options, Buf, F_Res);
      Build_Ready_Frame (Tx_In_Transaction, Buf, Last);
      PG_Pooler.Transaction.On_Backend_Frame
        (Pool, UoW1, Buf (1 .. Last), B_Res);
      Assert (UoW1.Phase = UoW_Active, "C1 UoW #3 active");

      Abort_Unit_Of_Work (Pool, UoW1, Taint, Aff_S);
      Assert (Taint and then Aff_S = S1
                and then UoW1.Phase = UoW_Errored
                and then not UoW1.Has_Server
                and then Server_Status (Pool, S1) = Server_Tainted
                and then Client_Status (Pool, C1) = Client_Free,
              "Abort_Unit_Of_Work taints server and frees client");
      Assert (Pool_Invariant (Pool) and then UoW_Invariant (UoW1, Pool),
              "Final invariants preserved");
   end Test_Transaction_UoW;

begin
   Test_Types;
   Test_Queue;
   Test_Wire;
   Test_Pool_Mutual_Exclusion;
   Test_Pool_Strict_Release;
   Test_Pool_Wait_Queue;
   Test_Pool_Cancel_Routing;
   Test_RLS;
   Test_Transaction_UoW;
   Ada.Text_IO.Put_Line ("ALL PG_POOLER TESTS PASSED");
end Test_PG_Pooler;
