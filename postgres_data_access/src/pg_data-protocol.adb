--  Implementation of pooler-safe unnamed Extended Query encoding and strict
--  ReadyForQuery backend response framing.

package body PG_Data.Protocol
  with SPARK_Mode => On
is

   function Map_Wire_Error (W : Wire_Status) return Data_Status
     with Post =>
       (Map_Wire_Error'Result = Data_OK) = (W.Error = No_Error)
       and then Map_Wire_Error'Result in
         Data_OK | Data_Buffer_Overflow | Data_Invalid_SQL
         | Data_Incomplete_Response | Data_Wire_Error;

   function Map_Wire_Error (W : Wire_Status) return Data_Status is
   begin
      case W.Error is
         when No_Error =>
            return Data_OK;
         when Buffer_Too_Small =>
            return Data_Buffer_Overflow;
         when Embedded_Null_Byte =>
            return Data_Invalid_SQL;
         when Need_More_Data =>
            return Data_Incomplete_Response;
         when others =>
            return Data_Wire_Error;
      end case;
   end Map_Wire_Error;

   procedure Encode_Extended_Query
     (SQL              : Octet_Array;
      Params           : Param_List;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Data_Status;
      Result_Format    : Format_Code := Format_Binary;
      Include_Describe : Boolean     := True;
      Max_Rows         : Row_Limit   := 0)
   is
      Pos      : Byte_Count;
      Seg_Last : Byte_Count;
      W_Status : Wire_Status;
      Empty_RF : constant Format_Code_Array (1 .. 0) := [];
      One_RF   : constant Format_Code_Array (1 .. 1) := [1 => Result_Format];
   begin
      Last := 0;
      if Has_Embedded_Null (SQL) then
         Status := Data_Invalid_SQL;
         return;
      end if;

      --  1. Parse ("", SQL, Param_OIDs)
      Encode_Parse
        (Statement       => Empty_Octets,
         Query           => SQL,
         Param_Type_OIDs => Params.OIDs (1 .. Params.Count),
         Output          => Output,
         Last            => Seg_Last,
         Status          => W_Status);
      if not Is_OK (W_Status) then
         Status := Map_Wire_Error (W_Status);
         return;
      end if;
      Pos := Seg_Last;
      pragma Assert (Pos >= 9);
      pragma Assert (Output (Output'First) = Frontend_Tag_Parse);

      if Pos >= Output'Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;

      --  2. Bind ("", "", Param_Formats, Param_Values, Param_Buf, RF)
      if Include_Describe then
         Encode_Bind
           (Portal         => Empty_Octets,
            Statement      => Empty_Octets,
            Param_Formats  => Params.Formats (1 .. Params.Count),
            Param_Values   => Params.Values (1 .. Params.Count),
            Param_Buf      => Params.Buf,
            Result_Formats => One_RF,
            Output         => Output (Output'First + Pos .. Output'Last),
            Last           => Seg_Last,
            Status         => W_Status);
      else
         Encode_Bind
           (Portal         => Empty_Octets,
            Statement      => Empty_Octets,
            Param_Formats  => Params.Formats (1 .. Params.Count),
            Param_Values   => Params.Values (1 .. Params.Count),
            Param_Buf      => Params.Buf,
            Result_Formats => Empty_RF,
            Output         => Output (Output'First + Pos .. Output'Last),
            Last           => Seg_Last,
            Status         => W_Status);
      end if;
      if not Is_OK (W_Status) then
         Status := Map_Wire_Error (W_Status);
         return;
      end if;
      Pos := Pos + Seg_Last;
      pragma Assert (Pos >= 22);
      pragma Assert (Output (Output'First) = Frontend_Tag_Parse);

      --  3. Optional Describe (Portal, "")
      if Include_Describe then
         if Pos >= Output'Length then
            Status := Data_Buffer_Overflow;
            return;
         end if;
         Encode_Describe
           (Target => Target_Portal,
            Name   => Empty_Octets,
            Output => Output (Output'First + Pos .. Output'Last),
            Last   => Seg_Last,
            Status => W_Status);
         if not Is_OK (W_Status) then
            Status := Map_Wire_Error (W_Status);
            return;
         end if;
         Pos := Pos + Seg_Last;
         pragma Assert (Pos >= 29);
         pragma Assert (Output (Output'First) = Frontend_Tag_Parse);
      end if;

      --  4. Execute ("", Max_Rows)
      if Pos >= Output'Length then
         Status := Data_Buffer_Overflow;
         return;
      end if;
      Encode_Execute
        (Portal   => Empty_Octets,
         Max_Rows => Max_Rows,
         Output   => Output (Output'First + Pos .. Output'Last),
         Last     => Seg_Last,
         Status   => W_Status);
      if not Is_OK (W_Status) then
         Status := Map_Wire_Error (W_Status);
         return;
      end if;
      Pos := Pos + Seg_Last;
      pragma Assert
        (if Include_Describe then Pos >= 39 else Pos >= 32);
      pragma Assert (Output (Output'First) = Frontend_Tag_Parse);

      --  5. Sync
      if Output'Length - Pos < 5 then
         Status := Data_Buffer_Overflow;
         return;
      end if;
      Encode_Sync
        (Output => Output (Output'First + Pos .. Output'Last),
         Last   => Seg_Last,
         Status => W_Status);
      if not Is_OK (W_Status) then
         Status := Map_Wire_Error (W_Status);
         return;
      end if;

      Last   := Pos + Seg_Last;
      Status := Data_OK;
      pragma Assert
        (if Include_Describe then Last >= 44 else Last >= 37);
   end Encode_Extended_Query;

   procedure Encode_Transaction_Command
     (Cmd    : Transaction_Command;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Data_Status)
   is
      Empty_Params : Param_List;
   begin
      Clear (Empty_Params);
      case Cmd is
         when Tx_Cmd_Begin =>
            Encode_Extended_Query
              (SQL              => From_String ("BEGIN"),
               Params           => Empty_Params,
               Output           => Output,
               Last             => Last,
               Status           => Status,
               Include_Describe => False);
         when Tx_Cmd_Commit =>
            Encode_Extended_Query
              (SQL              => From_String ("COMMIT"),
               Params           => Empty_Params,
               Output           => Output,
               Last             => Last,
               Status           => Status,
               Include_Describe => False);
         when Tx_Cmd_Rollback =>
            Encode_Extended_Query
              (SQL              => From_String ("ROLLBACK"),
               Params           => Empty_Params,
               Output           => Output,
               Last             => Last,
               Status           => Status,
               Include_Describe => False);
      end case;
   end Encode_Transaction_Command;

   procedure Verify_Pooler_Safe_Batch
     (Data        : Octet_Array;
      Is_Safe     : out Boolean;
      Frame_Count : out Natural;
      Status      : out Data_Status)
   is
      Pos      : Byte_Count := 0;
      Header   : Message_Header;
      W_Status : Wire_Status;
      Saw_Sync : Boolean := False;
      Pay_Off  : Cursor_Index;
      Span_1   : Byte_Span;
      Span_2   : Byte_Span;
      Next_Pos : Cursor_Index;
   begin
      Is_Safe     := False;
      Frame_Count := 0;

      if Data'Length = 0 then
         Status := Data_Incomplete_Response;
         return;
      end if;

      while Pos < Data'Length loop
         pragma Loop_Invariant (Frame_Count <= Pos);
         Inspect_Typed_Frame
           (Data (Data'First + Pos .. Data'Last), Header, W_Status);
         if not Is_OK (W_Status) then
            Status := Map_Wire_Error (W_Status);
            return;
         end if;

         if Saw_Sync then
            --  Frames trailing Sync violate single-batch framing.
            Status := Data_Protocol_Error;
            return;
         end if;

         Frame_Count := Frame_Count + 1;
         Pay_Off     := Data'First + Pos + 5;

         if Header.Tag = Frontend_Tag_Parse then
            if Header.Payload_Length = 0 then
               Status := Data_Wire_Error;
               return;
            end if;
            Decode_CString
              (Data (Pay_Off .. Data'First + Pos + Header.Total_Size - 1),
               Pay_Off, Span_1, Next_Pos, W_Status);
            if not Is_OK (W_Status)
              or else Next_Pos > Data'First + Pos + Header.Total_Size
            then
               Status := Data_Wire_Error;
               return;
            end if;
            if Span_1.Length /= 0 then
               Status := Data_OK;
               return;
            end if;
         elsif Header.Tag = Frontend_Tag_Bind then
            if Header.Payload_Length < 2 then
               Status := Data_Wire_Error;
               return;
            end if;
            Decode_CString
              (Data (Pay_Off .. Data'First + Pos + Header.Total_Size - 1),
               Pay_Off, Span_1, Next_Pos, W_Status);
            if not Is_OK (W_Status) then
               Status := Data_Wire_Error;
               return;
            end if;
            if Next_Pos > Data'First + Pos + Header.Total_Size - 1 then
               Status := Data_Wire_Error;
               return;
            end if;
            Decode_CString
              (Data (Pay_Off .. Data'First + Pos + Header.Total_Size - 1),
               Next_Pos, Span_2, Next_Pos, W_Status);
            if not Is_OK (W_Status)
              or else Next_Pos > Data'First + Pos + Header.Total_Size
            then
               Status := Data_Wire_Error;
               return;
            end if;
            if Span_1.Length /= 0 or else Span_2.Length /= 0 then
               Status := Data_OK;
               return;
            end if;
         elsif Header.Tag = Frontend_Tag_Describe
           or else Header.Tag = Frontend_Tag_Close
         then
            if Header.Payload_Length < 2 then
               Status := Data_Wire_Error;
               return;
            end if;
            Decode_CString
              (Data (Pay_Off .. Data'First + Pos + Header.Total_Size - 1),
               Pay_Off + 1, Span_1, Next_Pos, W_Status);
            if not Is_OK (W_Status)
              or else Next_Pos > Data'First + Pos + Header.Total_Size
            then
               Status := Data_Wire_Error;
               return;
            end if;
            if Span_1.Length /= 0 then
               Status := Data_OK;
               return;
            end if;
         elsif Header.Tag = Frontend_Tag_Execute then
            if Header.Payload_Length < 5 then
               Status := Data_Wire_Error;
               return;
            end if;
            Decode_CString
              (Data (Pay_Off .. Data'First + Pos + Header.Total_Size - 1),
               Pay_Off, Span_1, Next_Pos, W_Status);
            if not Is_OK (W_Status)
              or else Next_Pos > Data'First + Pos + Header.Total_Size
            then
               Status := Data_Wire_Error;
               return;
            end if;
            if Span_1.Length /= 0 then
               Status := Data_OK;
               return;
            end if;
         elsif Header.Tag = Frontend_Tag_Sync then
            if Header.Payload_Length /= 0 then
               Status := Data_Wire_Error;
               return;
            end if;
            Saw_Sync := True;
         elsif Header.Tag = Frontend_Tag_Flush then
            null;
         else
            --  Simple Query, FunctionCall, Terminate, etc. are disallowed.
            Status := Data_OK;
            return;
         end if;

         Pos := Pos + Header.Total_Size;
      end loop;

      Is_Safe := Saw_Sync;
      Status  := Data_OK;
   end Verify_Pooler_Safe_Batch;

   procedure Begin_Exchange
     (Ex              : out Query_Exchange;
      Expect_Describe : Boolean := True)
   is
   begin
      Ex :=
        (Phase            => Ex_Awaiting_Parse,
         Expect_Describe  => Expect_Describe,
         Has_Row_Desc     => False,
         Column_Count     => 0,
         Columns          =>
           [others =>
              (Name           => (Length => 0, Data => [others => 0]),
               Type_OID       => OID_Unspecified,
               Format         => Format_Text,
               Name_Truncated => False)],
         Row_Count        => 0,
         Has_Command_Tag  => False,
         Command_Kind     => Cmd_Other,
         Has_Row_Count    => False,
         Affected_Rows    => 0,
         Portal_Suspended => False,
         Has_Error        => False,
         Backend_Error    => Empty_Backend_Error,
         Has_Ready        => False,
         Tx_Status        => Tx_Idle,
         Notice_Count     => 0,
         Last_Status      => Data_OK,
         Last_Wire_Error  => No_Error);
   end Begin_Exchange;

   procedure Fail_Exchange
     (Ex       : in out Query_Exchange;
      Event    : out Exchange_Event;
      Status   : Data_Status;
      Wire_Err : Error_Kind := No_Error)
     with Pre  => Ex.Has_Error =
                    (Ex.Phase in Ex_Error_Awaiting_Ready
                               | Ex_Completed_With_Error)
                  and then Ex.Backend_Error.Has_Error = Ex.Has_Error
                  and then (if not Ex.Has_Row_Desc then Ex.Column_Count = 0),
          Post => Exchange_Invariant (Ex)
                  and then Ex.Phase = Ex_Protocol_Error
                  and then not Ex.Has_Ready
                  and then Event.Kind = Event_Protocol_Error
                  and then Event.Consumed = 0
                  and then not Event.Has_Ready;

   procedure Fail_Exchange
     (Ex       : in out Query_Exchange;
      Event    : out Exchange_Event;
      Status   : Data_Status;
      Wire_Err : Error_Kind := No_Error)
   is
   begin
      Ex.Phase           := Ex_Protocol_Error;
      Ex.Has_Ready       := False;
      Ex.Has_Error       := False;
      Ex.Backend_Error   := Empty_Backend_Error;
      Ex.Last_Status     := Status;
      Ex.Last_Wire_Error := Wire_Err;
      Event :=
        (Kind            => Event_Protocol_Error,
         Consumed        => 0,
         Has_Ready       => False,
         Tx_Status       => Ex.Tx_Status,
         Status          => Status,
         Wire_Error      => Wire_Err,
         Column_Overflow => False);
   end Fail_Exchange;

   procedure Handle_Async_Frame
     (Kind     : Backend_Message_Kind;
      Payload  : Octet_Array;
      Ex       : in out Query_Exchange;
      Consumed : Byte_Count;
      Event    : out Exchange_Event)
     with Pre  => Exchange_Invariant (Ex)
                  and then Is_Exchange_Active (Ex)
                  and then Consumed > 0
                  and then Kind in Msg_Notice_Response | Msg_Parameter_Status
                                 | Msg_Notification_Response,
          Post => Exchange_Invariant (Ex)
                  and then
                    (if Event.Kind = Event_Protocol_Error then
                       Ex.Phase = Ex_Protocol_Error
                       and then Event.Consumed = 0
                       and then not Ex.Has_Ready
                       and then not Event.Has_Ready
                     else
                       Event.Kind = Event_Progress
                       and then Event.Consumed = Consumed
                       and then not Ex.Has_Ready
                       and then Is_Exchange_Active (Ex));

   procedure Handle_Async_Frame
     (Kind     : Backend_Message_Kind;
      Payload  : Octet_Array;
      Ex       : in out Query_Exchange;
      Consumed : Byte_Count;
      Event    : out Exchange_Event)
   is
      Fields   : Error_Notice_Fields;
      P_Info   : Parameter_Status_Info;
      N_Info   : Notification_Info;
      W_Status : Wire_Status;
   begin
      case Kind is
         when Msg_Notice_Response =>
            Decode_Error_Or_Notice (Payload, Fields, W_Status);
            if not Is_OK (W_Status) then
               Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
               return;
            end if;
            if Fields.Field_Count > 0 and then Ex.Notice_Count < Natural'Last
            then
               Ex.Notice_Count := Ex.Notice_Count + 1;
            end if;
         when Msg_Parameter_Status =>
            Decode_Parameter_Status (Payload, P_Info, W_Status);
            if not Is_OK (W_Status) or else P_Info.Name.Length = 0 then
               Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
               return;
            end if;
         when Msg_Notification_Response =>
            Decode_Notification_Response (Payload, N_Info, W_Status);
            if not Is_OK (W_Status) or else N_Info.Channel.Length = 0 then
               Fail_Exchange
                 (Ex, Event, Data_Wire_Error,
                  (if Is_OK (W_Status) then Malformed_Payload
                   else W_Status.Error));
               return;
            end if;
         when others =>
            null;
      end case;

      Event :=
        (Kind            => Event_Progress,
         Consumed        => Consumed,
         Has_Ready       => False,
         Tx_Status       => Ex.Tx_Status,
         Status          => Data_OK,
         Wire_Error      => No_Error,
         Column_Overflow => False);
   end Handle_Async_Frame;

   procedure Decode_Row_Description_Frame
     (Payload      : Octet_Array;
      Columns      : out Column_Meta_Array;
      Column_Count : out Column_Count_Type;
      Overflow     : out Boolean;
      Status       : out Data_Status;
      Wire_Err     : out Error_Kind);

   procedure Decode_Row_Description_Frame
     (Payload      : Octet_Array;
      Columns      : out Column_Meta_Array;
      Column_Count : out Column_Count_Type;
      Overflow     : out Boolean;
      Status       : out Data_Status;
      Wire_Err     : out Error_Kind)
   is
      Info      : Row_Description_Info;
      W_Status  : Wire_Status;
      Cursor    : Cursor_Index;
      Remaining : Natural;
      Col       : Column_Description;
      Has_More  : Boolean;
      Idx       : Column_Count_Type := 0;
      Trunc     : Boolean;
   begin
      Columns :=
        [others =>
           (Name           => (Length => 0, Data => [others => 0]),
            Type_OID       => OID_Unspecified,
            Format         => Format_Text,
            Name_Truncated => False)];
      Column_Count := 0;
      Overflow     := False;
      Status       := Data_OK;
      Wire_Err     := No_Error;

      Decode_Row_Description (Payload, Info, W_Status);
      if not Is_OK (W_Status) then
         Status   := Data_Wire_Error;
         Wire_Err := W_Status.Error;
         return;
      end if;

      if Info.Column_Count > Max_Columns then
         Overflow := True;
      end if;

      Cursor    := Info.Fields_Offset;
      Remaining := Info.Column_Count;

      loop
         pragma Loop_Invariant (Idx <= Max_Columns);
         pragma Loop_Invariant
           (Payload'Length = 0
            or else (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1));
         Next_Row_Field
           (Payload, Cursor, Remaining, Col, Has_More, W_Status);
         if not Is_OK (W_Status) then
            Columns  :=
              [others =>
                 (Name           => (Length => 0, Data => [others => 0]),
                  Type_OID       => OID_Unspecified,
                  Format         => Format_Text,
                  Name_Truncated => False)];
            Status   := Data_Wire_Error;
            Wire_Err := W_Status.Error;
            return;
         end if;
         exit when not Has_More;

         if Idx < Max_Columns then
            Idx := Idx + 1;
            Copy_Span_To_Ident
              (Payload, Col.Name, Columns (Idx).Name, Trunc);
            Columns (Idx).Type_OID       := Col.Type_OID;
            Columns (Idx).Format         := Col.Format;
            Columns (Idx).Name_Truncated := Trunc;
         end if;
      end loop;

      if Cursor /= Payload'Last + 1 then
         Columns  :=
           [others =>
              (Name           => (Length => 0, Data => [others => 0]),
               Type_OID       => OID_Unspecified,
               Format         => Format_Text,
               Name_Truncated => False)];
         Status   := Data_Wire_Error;
         Wire_Err := Trailing_Bytes;
         return;
      end if;

      Column_Count := Idx;
   end Decode_Row_Description_Frame;

   procedure Decode_Data_Row_Frame
     (Payload       : Octet_Array;
      Ex            : Query_Exchange;
      Row           : out Row_View;
      Col_Overflow  : out Boolean;
      Status        : out Data_Status;
      Wire_Err      : out Error_Kind)
     with Pre  => Exchange_Invariant (Ex),
          Post =>
            (if Status = Data_OK and then not Col_Overflow then
               Row_Spans_In_Bounds (Row, Payload));

   procedure Decode_Data_Row_Frame
     (Payload       : Octet_Array;
      Ex            : Query_Exchange;
      Row           : out Row_View;
      Col_Overflow  : out Boolean;
      Status        : out Data_Status;
      Wire_Err      : out Error_Kind)
   is
      Info      : Data_Row_Info;
      W_Status  : Wire_Status;
      Cursor    : Cursor_Index;
      Remaining : Natural;
      Cell      : Nullable_Span;
      Has_More  : Boolean;
      Idx       : Column_Count_Type := 0;
   begin
      Row          := Empty_Row_View;
      Col_Overflow := False;
      Status       := Data_OK;
      Wire_Err     := No_Error;

      Decode_Data_Row (Payload, Info, W_Status);
      if not Is_OK (W_Status) then
         Status   := Data_Wire_Error;
         Wire_Err := W_Status.Error;
         return;
      end if;

      if Info.Column_Count > Max_Columns then
         Col_Overflow := True;
      end if;

      if Ex.Has_Row_Desc
        and then Info.Column_Count <= Max_Columns
        and then Info.Column_Count /= Ex.Column_Count
      then
         Status := Data_Protocol_Error;
         return;
      end if;

      Cursor    := Info.Columns_Offset;
      Remaining := Info.Column_Count;

      loop
         pragma Loop_Invariant (Idx <= Max_Columns);
         pragma Loop_Invariant
           (Payload'Length = 0
            or else (Cursor >= Payload'First
                     and then Cursor <= Payload'Last + 1));
         pragma Loop_Invariant
           (for all C in 1 .. Idx =>
              Row.Values (C).Is_Null
              or else Span_In_Bounds (Row.Values (C).Span, Payload));
         Next_Data_Column
           (Payload, Cursor, Remaining, Cell, Has_More, W_Status);
         if not Is_OK (W_Status) then
            Row      := Empty_Row_View;
            Status   := Data_Wire_Error;
            Wire_Err := W_Status.Error;
            return;
         end if;
         exit when not Has_More;

         if Idx < Max_Columns then
            Idx := Idx + 1;
            Row.Values (Idx) := Cell;
         end if;
      end loop;

      if Cursor /= Payload'Last + 1 then
         Row      := Empty_Row_View;
         Status   := Data_Wire_Error;
         Wire_Err := Trailing_Bytes;
         return;
      end if;

      Row.Column_Count := Idx;
      Row.Has_Meta     := Ex.Has_Row_Desc;
      if Ex.Has_Row_Desc then
         Row.Meta := Ex.Columns;
      end if;
   end Decode_Data_Row_Frame;

   procedure Step_Backend
     (Ex    : in out Query_Exchange;
      Data  : Octet_Array;
      Event : out Exchange_Event;
      Row   : out Row_View)
   is
      Header    : Message_Header;
      W_Status  : Wire_Status;
      Kind      : Backend_Message_Kind;
      Pay_First : Cursor_Index;
      Pay_Last  : Byte_Count;
      Tx        : Transaction_Status;
      Err_F     : Error_Notice_Fields;
      Tag_Info  : Command_Tag_Info;
      Overflow  : Boolean;
      D_Status  : Data_Status;
      D_Wire    : Error_Kind;
      Dec_Cols  : Column_Meta_Array;
      Dec_Count : Column_Count_Type;
   begin
      Row := Empty_Row_View;
      Event :=
        (Kind            => Event_Need_More_Data,
         Consumed        => 0,
         Has_Ready       => False,
         Tx_Status       => Ex.Tx_Status,
         Status          => Data_OK,
         Wire_Error      => No_Error,
         Column_Overflow => False);

      Inspect_Typed_Frame (Data, Header, W_Status);
      if not Is_OK (W_Status) then
         if W_Status.Error = Need_More_Data then
            return;
         end if;
         Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
         return;
      end if;

      Kind := Classify_Backend_Tag (Header.Tag);
      if Kind = Msg_Unknown then
         Fail_Exchange (Ex, Event, Data_Wire_Error, Invalid_Tag);
         return;
      end if;

      Pay_First := Data'First + 5;
      Pay_Last  := Data'First + Header.Total_Size - 1;

      if Kind in Msg_Notice_Response | Msg_Parameter_Status
               | Msg_Notification_Response
      then
         Handle_Async_Frame
           (Kind, Data (Pay_First .. Pay_Last), Ex, Header.Total_Size, Event);
         return;
      end if;

      if Kind = Msg_Error_Response then
         if Ex.Phase = Ex_Error_Awaiting_Ready then
            Fail_Exchange (Ex, Event, Data_Protocol_Error);
            return;
         end if;
         Decode_Error_Or_Notice
           (Data (Pay_First .. Pay_Last), Err_F, W_Status);
         if not Is_OK (W_Status) then
            Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
            return;
         end if;
         Ex.Has_Error := True;
         Populate_Backend_Error
           (Data (Pay_First .. Pay_Last), Err_F, Ex.Backend_Error);
         Ex.Phase := Ex_Error_Awaiting_Ready;
         Event :=
           (Kind            => Event_Error_Response,
            Consumed        => Header.Total_Size,
            Has_Ready       => False,
            Tx_Status       => Ex.Tx_Status,
            Status          => Data_OK,
            Wire_Error      => No_Error,
            Column_Overflow => False);
         return;
      end if;

      case Ex.Phase is
         when Ex_Awaiting_Parse =>
            if Kind /= Msg_Parse_Complete then
               Fail_Exchange (Ex, Event, Data_Protocol_Error);
               return;
            end if;
            Decode_Empty_Frame (Data (Pay_First .. Pay_Last), W_Status);
            if not Is_OK (W_Status) then
               Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
               return;
            end if;
            Ex.Phase := Ex_Awaiting_Bind;
            Event :=
              (Kind            => Event_Progress,
               Consumed        => Header.Total_Size,
               Has_Ready       => False,
               Tx_Status       => Ex.Tx_Status,
               Status          => Data_OK,
               Wire_Error      => No_Error,
               Column_Overflow => False);

         when Ex_Awaiting_Bind =>
            if Kind /= Msg_Bind_Complete then
               Fail_Exchange (Ex, Event, Data_Protocol_Error);
               return;
            end if;
            Decode_Empty_Frame (Data (Pay_First .. Pay_Last), W_Status);
            if not Is_OK (W_Status) then
               Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
               return;
            end if;
            Ex.Phase :=
              (if Ex.Expect_Describe then Ex_Awaiting_Describe
               else Ex_Reading_Rows);
            Event :=
              (Kind            => Event_Progress,
               Consumed        => Header.Total_Size,
               Has_Ready       => False,
               Tx_Status       => Ex.Tx_Status,
               Status          => Data_OK,
               Wire_Error      => No_Error,
               Column_Overflow => False);

         when Ex_Awaiting_Describe =>
            if Kind = Msg_No_Data then
               Decode_Empty_Frame (Data (Pay_First .. Pay_Last), W_Status);
               if not Is_OK (W_Status) then
                  Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
                  return;
               end if;
               Ex.Phase := Ex_Reading_Rows;
               Event :=
                 (Kind            => Event_Progress,
                  Consumed        => Header.Total_Size,
                  Has_Ready       => False,
                  Tx_Status       => Ex.Tx_Status,
                  Status          => Data_OK,
                  Wire_Error      => No_Error,
                  Column_Overflow => False);
            elsif Kind = Msg_Row_Description then
               Decode_Row_Description_Frame
                 (Data (Pay_First .. Pay_Last), Dec_Cols, Dec_Count,
                  Overflow, D_Status, D_Wire);
               if D_Status /= Data_OK then
                  Fail_Exchange (Ex, Event, D_Status, D_Wire);
                  return;
               end if;
               Ex.Columns      := Dec_Cols;
               Ex.Column_Count := Dec_Count;
               Ex.Has_Row_Desc := True;
               Ex.Phase        := Ex_Reading_Rows;
               Event :=
                 (Kind            => Event_Row_Description,
                  Consumed        => Header.Total_Size,
                  Has_Ready       => False,
                  Tx_Status       => Ex.Tx_Status,
                  Status          =>
                    (if Overflow then Data_Column_Limit_Exceeded
                     else Data_OK),
                  Wire_Error      => No_Error,
                  Column_Overflow => Overflow);
            else
               Fail_Exchange (Ex, Event, Data_Protocol_Error);
               return;
            end if;

         when Ex_Reading_Rows =>
            if Kind = Msg_Data_Row then
               Decode_Data_Row_Frame
                 (Data (Pay_First .. Pay_Last), Ex, Row, Overflow, D_Status,
                  D_Wire);
               if D_Status /= Data_OK then
                  Fail_Exchange (Ex, Event, D_Status, D_Wire);
                  return;
               end if;
               if Ex.Row_Count < UInt64'Last then
                  Ex.Row_Count := Ex.Row_Count + 1;
               end if;
               if Overflow then
                  Event :=
                    (Kind            => Event_Progress,
                     Consumed        => Header.Total_Size,
                     Has_Ready       => False,
                     Tx_Status       => Ex.Tx_Status,
                     Status          => Data_Column_Limit_Exceeded,
                     Wire_Error      => No_Error,
                     Column_Overflow => True);
               else
                  Event :=
                    (Kind            => Event_Data_Row,
                     Consumed        => Header.Total_Size,
                     Has_Ready       => False,
                     Tx_Status       => Ex.Tx_Status,
                     Status          => Data_OK,
                     Wire_Error      => No_Error,
                     Column_Overflow => False);
               end if;
            elsif Kind = Msg_Command_Complete then
               Decode_Command_Complete
                 (Data (Pay_First .. Pay_Last), Tag_Info, W_Status);
               if not Is_OK (W_Status) then
                  Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
                  return;
               end if;
               Ex.Has_Command_Tag := True;
               Ex.Command_Kind    := Tag_Info.Kind;
               Ex.Has_Row_Count   := Tag_Info.Has_Row_Count;
               Ex.Affected_Rows   := Tag_Info.Row_Count;
               Ex.Phase           := Ex_Awaiting_Ready;
               Event :=
                 (Kind            => Event_Command_Complete,
                  Consumed        => Header.Total_Size,
                  Has_Ready       => False,
                  Tx_Status       => Ex.Tx_Status,
                  Status          => Data_OK,
                  Wire_Error      => No_Error,
                  Column_Overflow => False);
            elsif Kind = Msg_Empty_Query_Response then
               Decode_Empty_Frame (Data (Pay_First .. Pay_Last), W_Status);
               if not Is_OK (W_Status) then
                  Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
                  return;
               end if;
               Ex.Phase := Ex_Awaiting_Ready;
               Event :=
                 (Kind            => Event_Progress,
                  Consumed        => Header.Total_Size,
                  Has_Ready       => False,
                  Tx_Status       => Ex.Tx_Status,
                  Status          => Data_OK,
                  Wire_Error      => No_Error,
                  Column_Overflow => False);
            elsif Kind = Msg_Portal_Suspended then
               Decode_Empty_Frame (Data (Pay_First .. Pay_Last), W_Status);
               if not Is_OK (W_Status) then
                  Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
                  return;
               end if;
               Ex.Portal_Suspended := True;
               Ex.Phase            := Ex_Awaiting_Ready;
               Event :=
                 (Kind            => Event_Progress,
                  Consumed        => Header.Total_Size,
                  Has_Ready       => False,
                  Tx_Status       => Ex.Tx_Status,
                  Status          => Data_OK,
                  Wire_Error      => No_Error,
                  Column_Overflow => False);
            else
               Fail_Exchange (Ex, Event, Data_Protocol_Error);
               return;
            end if;

         when Ex_Awaiting_Ready | Ex_Error_Awaiting_Ready =>
            if Kind /= Msg_Ready_For_Query then
               Fail_Exchange (Ex, Event, Data_Protocol_Error);
               return;
            end if;
            Decode_Ready_For_Query
              (Data (Pay_First .. Pay_Last), Tx, W_Status);
            if not Is_OK (W_Status) then
               Fail_Exchange (Ex, Event, Data_Wire_Error, W_Status.Error);
               return;
            end if;
            Ex.Tx_Status := Tx;
            Ex.Has_Ready := True;
            if Ex.Phase = Ex_Error_Awaiting_Ready then
               Ex.Phase := Ex_Completed_With_Error;
            else
               Ex.Phase := Ex_Completed;
            end if;
            Event :=
              (Kind            => Event_Completed,
               Consumed        => Header.Total_Size,
               Has_Ready       => True,
               Tx_Status       => Tx,
               Status          => Data_OK,
               Wire_Error      => No_Error,
               Column_Overflow => False);

         when Ex_Idle | Ex_Completed | Ex_Completed_With_Error
            | Ex_Protocol_Error =>
            Fail_Exchange (Ex, Event, Data_Protocol_Error);
      end case;
   end Step_Backend;

   procedure Decode_Command_Response
     (Buffer          : Octet_Array;
      Result          : out Command_Result;
      Consumed        : out Byte_Count;
      Expect_Describe : Boolean := False)
   is
      Ex        : Query_Exchange;
      Event     : Exchange_Event;
      Row       : Row_View;
      Offset    : Byte_Count := 0;
      Seen_Rows : UInt64 := 0;
   begin
      Result :=
        (Outcome       => Outcome_Protocol_Error,
         Status        => Data_Incomplete_Response,
         Has_Ready     => False,
         Tx_Status     => Tx_Idle,
         Command_Kind  => Cmd_Other,
         Has_Row_Count => False,
         Affected_Rows => 0,
         Backend_Error => Empty_Backend_Error);
      Consumed := 0;

      Begin_Exchange (Ex, Expect_Describe => Expect_Describe);

      while Offset < Buffer'Length loop
         pragma Loop_Invariant (Exchange_Invariant (Ex));
         pragma Loop_Invariant (Is_Exchange_Active (Ex));
         pragma Loop_Invariant (Offset < Buffer'Length);
         Step_Backend
           (Ex, Buffer (Buffer'First + Offset .. Buffer'Last), Event, Row);
         if Event.Kind = Event_Data_Row
           and then Row.Column_Count > 0
           and then Seen_Rows < UInt64'Last
         then
            Seen_Rows := Seen_Rows + 1;
         end if;
         if Event.Kind = Event_Need_More_Data then
            Result.Status := Data_Incomplete_Response;
            return;
         elsif Event.Kind = Event_Protocol_Error then
            Result.Status := Event.Status;
            return;
         end if;

         Offset := Offset + Event.Consumed;

         if Event.Kind = Event_Completed then
            Consumed             := Offset;
            Result.Has_Ready     := True;
            Result.Tx_Status     := Ex.Tx_Status;
            Result.Command_Kind  := Ex.Command_Kind;
            Result.Has_Row_Count := Ex.Has_Row_Count;
            Result.Affected_Rows :=
              (if Ex.Has_Row_Count then Ex.Affected_Rows else Seen_Rows);
            Result.Backend_Error := Ex.Backend_Error;
            if Ex.Phase = Ex_Completed_With_Error then
               Result.Status := Data_OK;
               if Is_Constraint_Violation (Ex.Backend_Error) then
                  Result.Outcome := Outcome_Constraint_Error;
               else
                  Result.Outcome := Outcome_Backend_Error;
               end if;
            else
               Result.Status  := Data_OK;
               Result.Outcome := Outcome_OK;
            end if;
            return;
         end if;
      end loop;

      Result.Status := Data_Incomplete_Response;
   end Decode_Command_Response;

end PG_Data.Protocol;
