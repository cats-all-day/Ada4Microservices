--  Implementation of PG_Wire.Frontend message encoders and startup inspection.

package body PG_Wire.Frontend
  with SPARK_Mode => On
is

   User_Param_Name : constant Octet_Array (1 .. 4) :=
     [16#75#, 16#73#, 16#65#, 16#72#];  --  "user"

   procedure Copy_Bytes
     (Src    : Octet_Array;
      First  : Byte_Index;
      Len    : Byte_Count;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Offset >= Output'First
                  and then Offset <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               (if Len = 0 then
                  Next = Offset
                else
                  First >= Src'First
                  and then First <= Src'Last
                  and then Src'Last - First >= Len - 1
                  and then Offset <= Output'Last
                  and then Output'Last - Offset >= Len - 1
                  and then Next = Offset + Len
                  and then Next <= Output'Last + 1
                  and then
                    (for all K in Output'Range =>
                       (if K < Offset or else K >= Offset + Len then
                          Output (K) = Output'Old (K)))));

   procedure Write_Int16_Checked
     (Value  : Int16;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Offset >= Output'First
                  and then Offset <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               Offset <= Output'Last
               and then Output'Last - Offset >= 1
               and then Next = Offset + 2
               and then Next <= Output'Last + 1
               and then Decode_Int16 (Output, Offset) = Value
               and then
                 (for all K in Output'Range =>
                    (if K < Offset or else K > Offset + 1 then
                       Output (K) = Output'Old (K))));

   procedure Write_Int32_Checked
     (Value  : Int32;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Offset >= Output'First
                  and then Offset <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               Offset <= Output'Last
               and then Output'Last - Offset >= 3
               and then Next = Offset + 4
               and then Next <= Output'Last + 1
               and then Decode_Int32 (Output, Offset) = Value
               and then
                 (for all K in Output'Range =>
                    (if K < Offset or else K > Offset + 3 then
                       Output (K) = Output'Old (K))));

   procedure Write_UInt32_Checked
     (Value  : UInt32;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
     with Pre  => Offset >= Output'First
                  and then Offset <= Output'Last + 1,
          Post =>
            (if Is_OK (Status) then
               Offset <= Output'Last
               and then Output'Last - Offset >= 3
               and then Next = Offset + 4
               and then Next <= Output'Last + 1
               and then Decode_UInt32 (Output, Offset) = Value
               and then
                 (for all K in Output'Range =>
                    (if K < Offset or else K > Offset + 3 then
                       Output (K) = Output'Old (K))));

   procedure Encode_Pre_Startup_8
     (Code   : UInt32;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 8
          and then Output'Length >= 8
          and then Decode_Int32 (Output, Output'First) = 8
          and then Decode_UInt32 (Output, Output'First + 4) = Code
        else
          Last = 0);

   procedure Encode_Empty_Typed
     (Tag    : Octet;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last = 5
          and then Output'Length >= 5
          and then Output (Output'First) = Tag
          and then Decode_Int32 (Output, Output'First + 1) = 4
        else
          Last = 0);

   procedure Encode_CString_Typed
     (Tag    : Octet;
      Text   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 6
          and then Last <= Output'Length
          and then Output (Output'First) = Tag
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   procedure Encode_Bytes_Typed
     (Tag    : Octet;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 5
          and then Last <= Output'Length
          and then Output (Output'First) = Tag
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
        else
          Last = 0);

   procedure Encode_Target_Typed
     (Tag    : Octet;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
     with Post =>
       (if Is_OK (Status) then
          Last >= 7
          and then Last <= Output'Length
          and then Output (Output'First) = Tag
          and then Decode_Int32 (Output, Output'First + 1) = Int32 (Last - 1)
          and then Output (Output'First + 5) = To_Wire (Target)
          and then Output (Output'First + Last - 1) = 0
        else
          Last = 0);

   procedure Copy_Bytes
     (Src    : Octet_Array;
      First  : Byte_Index;
      Len    : Byte_Count;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Len = 0 then
         Next   := Offset;
         Status := Status_OK;
         return;
      end if;

      if First < Src'First
        or else First > Src'Last
        or else Src'Last - First < Len - 1
      then
         Next   := Offset;
         Status := Make_Error (Malformed_Payload);
         return;
      end if;

      if Offset > Output'Last
        or else Output'Last - Offset < Len - 1
      then
         Next   := Offset;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      for I in 0 .. Len - 1 loop
         pragma Loop_Invariant
           (for all K in Output'Range =>
              (if K < Offset or else K >= Offset + I then
                 Output (K) = Output'Loop_Entry (K)));
         Output (Offset + I) := Src (First + I);
      end loop;

      Next   := Offset + Len;
      Status := Status_OK;
   end Copy_Bytes;

   procedure Write_Int16_Checked
     (Value  : Int16;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Offset > Output'Last or else Output'Last - Offset < 1 then
         Next   := Offset;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_Int16 (Output, Offset, Value);
      Next   := Offset + 2;
      Status := Status_OK;
   end Write_Int16_Checked;

   procedure Write_Int32_Checked
     (Value  : Int32;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Offset > Output'Last or else Output'Last - Offset < 3 then
         Next   := Offset;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_Int32 (Output, Offset, Value);
      Next   := Offset + 4;
      Status := Status_OK;
   end Write_Int32_Checked;

   procedure Write_UInt32_Checked
     (Value  : UInt32;
      Output : in out Octet_Array;
      Offset : Cursor_Index;
      Next   : out Cursor_Index;
      Status : out Wire_Status)
   is
   begin
      if Offset > Output'Last or else Output'Last - Offset < 3 then
         Next   := Offset;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_UInt32 (Output, Offset, Value);
      Next   := Offset + 4;
      Status := Status_OK;
   end Write_UInt32_Checked;

   procedure Encode_Pre_Startup_8
     (Code   : UInt32;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if Output'Length < 8 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_Int32 (Output, Output'First, 8);
      Encode_UInt32 (Output, Output'First + 4, Code);
      Last   := 8;
      Status := Status_OK;
   end Encode_Pre_Startup_8;

   procedure Encode_Empty_Typed
     (Tag    : Octet;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      if Output'Length < 5 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Write_Typed_Header (Output, Output'First, Tag, 0);
      Last   := 5;
      Status := Status_OK;
   end Encode_Empty_Typed;

   procedure Encode_CString_Typed
     (Tag    : Octet;
      Text   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Has_Embedded_Null (Text) then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Text'Length > Max_Frame_Payload - 1 then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 6 + Text'Length then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_CString
        (Text, Output, Output'First + 5, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;

      Pay_Len := Next_Pos - (Output'First + 5);
      Write_Typed_Header (Output, Output'First, Tag, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_CString_Typed;

   procedure Encode_Bytes_Typed
     (Tag    : Octet;
      Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Data'Length > Max_Frame_Payload then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 5 + Data'Length then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Next_Pos := Output'First + 5;

      if Data'Length > 0 then
         Copy_Bytes
           (Data, Data'First, Data'Length,
            Output, Output'First + 5, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
      end if;

      Pay_Len := Next_Pos - (Output'First + 5);
      Write_Typed_Header (Output, Output'First, Tag, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Bytes_Typed;

   procedure Encode_Target_Typed
     (Tag    : Octet;
      Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Has_Embedded_Null (Name) then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Name'Length > Max_Frame_Payload - 2 then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 7 + Name'Length then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Output'First + 5) := To_Wire (Target);
      Encode_CString
        (Name, Output, Output'First + 6, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;

      Pay_Len := Next_Pos - (Output'First + 5);
      Write_Typed_Header (Output, Output'First, Tag, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Target_Typed;

   procedure Encode_SSL_Request
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Pre_Startup_8 (SSL_Request_Code, Output, Last, Status);
   end Encode_SSL_Request;

   procedure Encode_GSSENC_Request
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Pre_Startup_8 (GSSENC_Request_Code, Output, Last, Status);
   end Encode_GSSENC_Request;

   procedure Encode_Cancel_Request
     (Key     : Cancel_Key;
      Version : Protocol_Version;
      Output  : in out Octet_Array;
      Last    : out Byte_Count;
      Status  : out Wire_Status)
   is
      Total : Byte_Count;
   begin
      if not Is_Supported_Version (Version) then
         Last   := 0;
         Status := Make_Error (Unsupported_Version);
         return;
      end if;

      if not Is_Valid_Cancel_Key (Key, Version) then
         Last   := 0;
         Status := Make_Error (Invalid_Cancel_Key_Length);
         return;
      end if;

      Total := 12 + Key.Key_Length;
      if Output'Length < Total then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Encode_Int32 (Output, Output'First, Int32 (Total));
      Encode_UInt32 (Output, Output'First + 4, Cancel_Request_Code);
      Encode_Int32 (Output, Output'First + 8, Key.Backend_PID);

      for I in 1 .. Key.Key_Length loop
         pragma Loop_Invariant
           (for all K in Output'First .. Output'First + 11 =>
              Output (K) = Output'Loop_Entry (K));
         Output (Output'First + 11 + I) := Key.Key_Bytes (I);
      end loop;

      Last   := Total;
      Status := Status_OK;
   end Encode_Cancel_Request;

   procedure Encode_Startup_Message
     (Version   : Protocol_Version;
      Params    : Startup_Param_Array;
      Param_Buf : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
   is
      Raw_Ver  : constant UInt32 := Encode_Version (Version);
      Has_User : Boolean := False;
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Total    : Byte_Count;
   begin
      if Raw_Ver = Cancel_Request_Code
        or else Raw_Ver = SSL_Request_Code
        or else Raw_Ver = GSSENC_Request_Code
      then
         Last   := 0;
         Status := Make_Error (Invalid_Version);
         return;
      end if;

      for I in Params'Range loop
         declare
            N : constant Byte_Span := Params (I).Name;
            V : constant Byte_Span := Params (I).Value;
         begin
            if N.Length = 0 then
               Last   := 0;
               Status := Make_Error (Invalid_Parameter_Name);
               return;
            end if;

            if Has_Embedded_Null
                 (Param_Buf (N.First .. N.First + N.Length - 1))
            then
               Last   := 0;
               Status := Make_Error (Embedded_Null_Byte);
               return;
            end if;

            if V.Length > 0
              and then Has_Embedded_Null
                         (Param_Buf (V.First .. V.First + V.Length - 1))
            then
               Last   := 0;
               Status := Make_Error (Embedded_Null_Byte);
               return;
            end if;

            if Span_Equals (Param_Buf, N, User_Param_Name) then
               Has_User := True;
            end if;
         end;
      end loop;

      if not Has_User then
         Last   := 0;
         Status := Make_Error (Missing_Required_Parameter);
         return;
      end if;

      if Output'Length < 9 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 8;

      for I in Params'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 8 and then Pos <= Output'Last + 1);
         declare
            N : constant Byte_Span := Params (I).Name;
            V : constant Byte_Span := Params (I).Value;
         begin
            Encode_CString
              (Param_Buf (N.First .. N.First + N.Length - 1),
               Output, Pos, Next_Pos, Status);
            if not Is_OK (Status) then
               Last := 0;
               return;
            end if;
            Pos := Next_Pos;

            if V.Length = 0 then
               if Pos > Output'Last then
                  Last   := 0;
                  Status := Make_Error (Buffer_Too_Small);
                  return;
               end if;
               Output (Pos) := 0;
               Pos := Pos + 1;
            else
               Encode_CString
                 (Param_Buf (V.First .. V.First + V.Length - 1),
                  Output, Pos, Next_Pos, Status);
               if not Is_OK (Status) then
                  Last := 0;
                  return;
               end if;
               Pos := Next_Pos;
            end if;
         end;
      end loop;

      if Pos > Output'Last then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Pos) := 0;
      Total := Pos - Output'First + 1;
      Encode_Int32 (Output, Output'First, Int32 (Total));
      Encode_UInt32 (Output, Output'First + 4, Raw_Ver);
      Last   := Total;
      Status := Status_OK;
   end Encode_Startup_Message;

   procedure Encode_Simple_Startup
     (User             : Octet_Array;
      Database         : Octet_Array;
      Application_Name : Octet_Array;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status;
      Version          : Protocol_Version := Protocol_Version_3_2)
   is
      Raw_Ver  : constant UInt32 := Encode_Version (Version);
      Db_Key   : constant Octet_Array (1 .. 8) :=
        [16#64#, 16#61#, 16#74#, 16#61#,
         16#62#, 16#61#, 16#73#, 16#65#];  --  "database"
      App_Key  : constant Octet_Array (1 .. 16) :=
        [16#61#, 16#70#, 16#70#, 16#6C#,
         16#69#, 16#63#, 16#61#, 16#74#,
         16#69#, 16#6F#, 16#6E#, 16#5F#,
         16#6E#, 16#61#, 16#6D#, 16#65#];  --  "application_name"
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Total    : Byte_Count;
   begin
      if Raw_Ver = Cancel_Request_Code
        or else Raw_Ver = SSL_Request_Code
        or else Raw_Ver = GSSENC_Request_Code
      then
         Last   := 0;
         Status := Make_Error (Invalid_Version);
         return;
      end if;

      if User'Length = 0 then
         Last   := 0;
         Status := Make_Error (Missing_Required_Parameter);
         return;
      end if;

      if Has_Embedded_Null (User)
        or else Has_Embedded_Null (Database)
        or else Has_Embedded_Null (Application_Name)
      then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Output'Length < 9 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 8;

      Encode_CString (User_Param_Name, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Encode_CString (User, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      if Database'Length > 0 then
         Encode_CString (Db_Key, Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;

         Encode_CString (Database, Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end if;

      if Application_Name'Length > 0 then
         Encode_CString (App_Key, Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;

         Encode_CString (Application_Name, Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end if;

      if Pos > Output'Last then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Output (Pos) := 0;
      Total := Pos - Output'First + 1;
      Encode_Int32 (Output, Output'First, Int32 (Total));
      Encode_UInt32 (Output, Output'First + 4, Raw_Ver);
      Last   := Total;
      Status := Status_OK;
   end Encode_Simple_Startup;

   procedure Encode_Terminate
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Empty_Typed (Frontend_Tag_Terminate, Output, Last, Status);
   end Encode_Terminate;

   procedure Encode_Password_Message
     (Password : Octet_Array;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
   begin
      Encode_CString_Typed
        (Frontend_Tag_Password_SASL, Password, Output, Last, Status);
   end Encode_Password_Message;

   procedure Encode_SASL_Initial_Response
     (Mechanism        : Octet_Array;
      Initial_Data     : Octet_Array;
      Has_Initial_Data : Boolean;
      Output           : in out Octet_Array;
      Last             : out Byte_Count;
      Status           : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Mechanism'Length = 0 then
         Last   := 0;
         Status := Make_Error (Unsupported_SASL_Mechanism);
         return;
      end if;

      if Has_Embedded_Null (Mechanism) then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Output'Length < 11 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 5;
      Encode_CString (Mechanism, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      if not Has_Initial_Data then
         Write_Int32_Checked (-1, Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      else
         if Initial_Data'Length > Max_Frame_Payload then
            Last   := 0;
            Status := Make_Error (Message_Too_Large);
            return;
         end if;

         Write_Int32_Checked
           (Int32 (Initial_Data'Length), Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;

         if Initial_Data'Length > 0 then
            Copy_Bytes
              (Initial_Data, Initial_Data'First, Initial_Data'Length,
               Output, Pos, Next_Pos, Status);
            if not Is_OK (Status) then
               Last := 0;
               return;
            end if;
            Pos := Next_Pos;
         end if;
      end if;

      Pay_Len := Pos - (Output'First + 5);
      Write_Typed_Header
        (Output, Output'First, Frontend_Tag_Password_SASL, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_SASL_Initial_Response;

   procedure Encode_SASL_Response
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Bytes_Typed
        (Frontend_Tag_Password_SASL, Data, Output, Last, Status);
   end Encode_SASL_Response;

   procedure Encode_GSS_Response
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Bytes_Typed
        (Frontend_Tag_Password_SASL, Data, Output, Last, Status);
   end Encode_GSS_Response;

   procedure Encode_Query
     (SQL    : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_CString_Typed (Frontend_Tag_Query, SQL, Output, Last, Status);
   end Encode_Query;

   procedure Encode_Parse
     (Statement       : Octet_Array;
      Query           : Octet_Array;
      Param_Type_OIDs : OID_Array;
      Output          : in out Octet_Array;
      Last            : out Byte_Count;
      Status          : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Has_Embedded_Null (Statement)
        or else Has_Embedded_Null (Query)
      then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Param_Type_OIDs'Length > 32_767 then
         Last   := 0;
         Status := Make_Error (Invalid_Format_Count);
         return;
      end if;

      if Output'Length < 9 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 5;
      Encode_CString (Statement, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Encode_CString (Query, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Write_Int16_Checked
        (Int16 (Param_Type_OIDs'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Param_Type_OIDs'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 9 and then Pos <= Output'Last + 1);
         Write_UInt32_Checked
           (Param_Type_OIDs (I), Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end loop;

      Pay_Len := Pos - (Output'First + 5);
      Write_Typed_Header
        (Output, Output'First, Frontend_Tag_Parse, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Parse;

   procedure Encode_Bind
     (Portal         : Octet_Array;
      Statement      : Octet_Array;
      Param_Formats  : Format_Code_Array;
      Param_Values   : Nullable_Span_Array;
      Param_Buf      : Octet_Array;
      Result_Formats : Format_Code_Array;
      Output         : in out Octet_Array;
      Last           : out Byte_Count;
      Status         : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Has_Embedded_Null (Portal)
        or else Has_Embedded_Null (Statement)
      then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Param_Values'Length > 32_767
        or else Result_Formats'Length > 32_767
      then
         Last   := 0;
         Status := Make_Error (Invalid_Format_Count);
         return;
      end if;

      if Param_Formats'Length /= 0
        and then Param_Formats'Length /= 1
        and then Param_Formats'Length /= Param_Values'Length
      then
         Last   := 0;
         Status := Make_Error (Invalid_Format_Count);
         return;
      end if;

      if Output'Length < 13 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 5;
      Encode_CString (Portal, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Encode_CString (Statement, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Write_Int16_Checked
        (Int16 (Param_Formats'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Param_Formats'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 9 and then Pos <= Output'Last + 1);
         Write_Int16_Checked
           (To_Wire (Param_Formats (I)), Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end loop;

      Write_Int16_Checked
        (Int16 (Param_Values'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Param_Values'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 11 and then Pos <= Output'Last + 1);
         declare
            P : constant Nullable_Span := Param_Values (I);
         begin
            if P.Is_Null then
               Write_Int32_Checked (-1, Output, Pos, Next_Pos, Status);
               if not Is_OK (Status) then
                  Last := 0;
                  return;
               end if;
               Pos := Next_Pos;
            else
               Write_Int32_Checked
                 (Int32 (P.Span.Length), Output, Pos, Next_Pos, Status);
               if not Is_OK (Status) then
                  Last := 0;
                  return;
               end if;
               Pos := Next_Pos;

               if P.Span.Length > 0 then
                  Copy_Bytes
                    (Param_Buf, P.Span.First, P.Span.Length,
                     Output, Pos, Next_Pos, Status);
                  if not Is_OK (Status) then
                     Last := 0;
                     return;
                  end if;
                  Pos := Next_Pos;
               end if;
            end if;
         end;
      end loop;

      Write_Int16_Checked
        (Int16 (Result_Formats'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Result_Formats'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 13 and then Pos <= Output'Last + 1);
         Write_Int16_Checked
           (To_Wire (Result_Formats (I)), Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end loop;

      Pay_Len := Pos - (Output'First + 5);
      Write_Typed_Header
        (Output, Output'First, Frontend_Tag_Bind, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Bind;

   procedure Encode_Describe
     (Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Target_Typed
        (Frontend_Tag_Describe, Target, Name, Output, Last, Status);
   end Encode_Describe;

   procedure Encode_Execute
     (Portal   : Octet_Array;
      Max_Rows : Row_Limit;
      Output   : in out Octet_Array;
      Last     : out Byte_Count;
      Status   : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Has_Embedded_Null (Portal) then
         Last   := 0;
         Status := Make_Error (Embedded_Null_Byte);
         return;
      end if;

      if Portal'Length > Max_Frame_Payload - 5 then
         Last   := 0;
         Status := Make_Error (Message_Too_Large);
         return;
      end if;

      if Output'Length < 10 + Portal'Length then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 5;
      Encode_CString (Portal, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Write_Int32_Checked (Max_Rows, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Pay_Len := Pos - (Output'First + 5);
      Write_Typed_Header
        (Output, Output'First, Frontend_Tag_Execute, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Execute;

   procedure Encode_Close
     (Target : Target_Kind;
      Name   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Target_Typed
        (Frontend_Tag_Close, Target, Name, Output, Last, Status);
   end Encode_Close;

   procedure Encode_Flush
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Empty_Typed (Frontend_Tag_Flush, Output, Last, Status);
   end Encode_Flush;

   procedure Encode_Sync
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Empty_Typed (Frontend_Tag_Sync, Output, Last, Status);
   end Encode_Sync;

   procedure Encode_Copy_Data
     (Data   : Octet_Array;
      Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Bytes_Typed
        (Frontend_Tag_Copy_Data, Data, Output, Last, Status);
   end Encode_Copy_Data;

   procedure Encode_Copy_Done
     (Output : in out Octet_Array;
      Last   : out Byte_Count;
      Status : out Wire_Status)
   is
   begin
      Encode_Empty_Typed (Frontend_Tag_Copy_Done, Output, Last, Status);
   end Encode_Copy_Done;

   procedure Encode_Copy_Fail
     (Error_Msg : Octet_Array;
      Output    : in out Octet_Array;
      Last      : out Byte_Count;
      Status    : out Wire_Status)
   is
   begin
      Encode_CString_Typed
        (Frontend_Tag_Copy_Fail, Error_Msg, Output, Last, Status);
   end Encode_Copy_Fail;

   procedure Encode_Function_Call
     (Function_OID  : OID;
      Arg_Formats   : Format_Code_Array;
      Arg_Values    : Nullable_Span_Array;
      Arg_Buf       : Octet_Array;
      Result_Format : Format_Code;
      Output        : in out Octet_Array;
      Last          : out Byte_Count;
      Status        : out Wire_Status)
   is
      Pos      : Cursor_Index;
      Next_Pos : Cursor_Index;
      Pay_Len  : Byte_Count;
   begin
      if Arg_Values'Length > 32_767 then
         Last   := 0;
         Status := Make_Error (Invalid_Format_Count);
         return;
      end if;

      if Arg_Formats'Length /= 0
        and then Arg_Formats'Length /= 1
        and then Arg_Formats'Length /= Arg_Values'Length
      then
         Last   := 0;
         Status := Make_Error (Invalid_Format_Count);
         return;
      end if;

      if Output'Length < 15 then
         Last   := 0;
         Status := Make_Error (Buffer_Too_Small);
         return;
      end if;

      Pos := Output'First + 5;
      Write_UInt32_Checked (Function_OID, Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Write_Int16_Checked
        (Int16 (Arg_Formats'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Arg_Formats'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 11 and then Pos <= Output'Last + 1);
         Write_Int16_Checked
           (To_Wire (Arg_Formats (I)), Output, Pos, Next_Pos, Status);
         if not Is_OK (Status) then
            Last := 0;
            return;
         end if;
         Pos := Next_Pos;
      end loop;

      Write_Int16_Checked
        (Int16 (Arg_Values'Length), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      for I in Arg_Values'Range loop
         pragma Loop_Invariant
           (Pos >= Output'First + 13 and then Pos <= Output'Last + 1);
         declare
            A : constant Nullable_Span := Arg_Values (I);
         begin
            if A.Is_Null then
               Write_Int32_Checked (-1, Output, Pos, Next_Pos, Status);
               if not Is_OK (Status) then
                  Last := 0;
                  return;
               end if;
               Pos := Next_Pos;
            else
               Write_Int32_Checked
                 (Int32 (A.Span.Length), Output, Pos, Next_Pos, Status);
               if not Is_OK (Status) then
                  Last := 0;
                  return;
               end if;
               Pos := Next_Pos;

               if A.Span.Length > 0 then
                  Copy_Bytes
                    (Arg_Buf, A.Span.First, A.Span.Length,
                     Output, Pos, Next_Pos, Status);
                  if not Is_OK (Status) then
                     Last := 0;
                     return;
                  end if;
                  Pos := Next_Pos;
               end if;
            end if;
         end;
      end loop;

      Write_Int16_Checked
        (To_Wire (Result_Format), Output, Pos, Next_Pos, Status);
      if not Is_OK (Status) then
         Last := 0;
         return;
      end if;
      Pos := Next_Pos;

      Pay_Len := Pos - (Output'First + 5);
      Write_Typed_Header
        (Output, Output'First, Frontend_Tag_Function_Call, Pay_Len);
      Last   := 5 + Pay_Len;
      Status := Status_OK;
   end Encode_Function_Call;

   procedure Classify_Startup_Packet
     (Data    : Octet_Array;
      Kind    : out Startup_Packet_Kind;
      Version : out Protocol_Version;
      Status  : out Wire_Status)
   is
      Info : Startup_Frame_Info;
      Code : UInt32;
   begin
      Kind    := Packet_Unknown;
      Version := Protocol_Version_3_2;

      Inspect_Startup_Frame (Data, Info, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Code := Decode_UInt32 (Data, Data'First + 4);

      if Code = SSL_Request_Code then
         if Info.Total_Size /= 8 then
            Status := Make_Error (Invalid_Frame_Length);
            return;
         end if;
         Kind   := Packet_SSL_Request;
         Status := Status_OK;
      elsif Code = GSSENC_Request_Code then
         if Info.Total_Size /= 8 then
            Status := Make_Error (Invalid_Frame_Length);
            return;
         end if;
         Kind   := Packet_GSSENC_Request;
         Status := Status_OK;
      elsif Code = Cancel_Request_Code then
         if Info.Total_Size < 16
           or else Info.Total_Size > 12 + Max_Cancel_Key_Length
         then
            Status := Make_Error (Invalid_Cancel_Key_Length);
            return;
         end if;
         Kind   := Packet_Cancel_Request;
         Status := Status_OK;
      else
         if Info.Total_Size < 9
           or else Data (Data'First + Info.Total_Size - 1) /= 0
         then
            Status := Make_Error (Missing_Null_Terminator);
            return;
         end if;
         Version := Decode_Version (Code);
         Kind    := Packet_Startup;
         Status  := Status_OK;
      end if;
   end Classify_Startup_Packet;

   procedure Decode_Cancel_Request
     (Data   : Octet_Array;
      Key    : out Cancel_Key;
      Status : out Wire_Status)
   is
      Info    : Startup_Frame_Info;
      Code    : UInt32;
      Key_Len : Byte_Count;
   begin
      Key := (Backend_PID => 0,
              Key_Length  => Min_Cancel_Key_Length,
              Key_Bytes   => [others => 0]);

      Inspect_Startup_Frame (Data, Info, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Info.Total_Size /= Data'Length then
         Status := Make_Error (Trailing_Bytes, Info.Total_Size);
         return;
      end if;

      Code := Decode_UInt32 (Data, Data'First + 4);
      if Code /= Cancel_Request_Code then
         Status := Make_Error (Malformed_Payload, 4);
         return;
      end if;

      if Info.Total_Size < 16
        or else Info.Total_Size > 12 + Max_Cancel_Key_Length
      then
         Status := Make_Error (Invalid_Cancel_Key_Length);
         return;
      end if;

      Key_Len         := Info.Total_Size - 12;
      Key.Backend_PID := Decode_Int32 (Data, Data'First + 8);
      Key.Key_Length  := Key_Len;

      for I in 1 .. Key_Len loop
         Key.Key_Bytes (I) := Data (Data'First + 11 + I);
      end loop;

      Status := Status_OK;
   end Decode_Cancel_Request;

end PG_Wire.Frontend;
