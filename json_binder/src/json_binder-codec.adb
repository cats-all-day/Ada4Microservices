--  Implementation of JSON_Binder.Codec uniform document codec.

with JSON_Parser.Reader; use JSON_Parser.Reader;

package body JSON_Binder.Codec
  with SPARK_Mode => On
is

   procedure Decode
     (Input   : Octet_Array;
      Value   : out Value_Type;
      Status  : out Bind_Status;
      Options : Bind_Options := Default_Bind_Options)
   is
      State : Decoder_State;
   begin
      Initialize (State, Input, Options);

      Decode_Value (Input, State, Value, Status);
      if not Is_OK (Status) then
         Value := Default_Value;
         return;
      end if;

      if not Decoder_Valid (State, Input) then
         Value  := Default_Value;
         Status := Make_Error (Error_Invalid_State);
         return;
      end if;

      if State.Failed then
         Value  := Default_Value;
         Status := State.Last_Status;
         return;
      end if;

      Finish_Document (Input, State, Status);
      if not Is_OK (Status) or else State.Reader.Phase /= State_Finished then
         Value := Default_Value;
      end if;
   end Decode;

   procedure Measure
     (Value     : Value_Type;
      Length    : out Byte_Count;
      Status    : out Bind_Status;
      Max_Depth : Depth_Limit := 32)
   is
      State : Writer_State;
      Empty : Octet_Array (1 .. 0) := [others => 0];
   begin
      Length := 0;
      Initialize_Dry_Run (State, Max_Depth);

      Encode_Value (State, Empty, Value, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if not Writer_Valid (State, Empty) then
         Status := Make_Error (Error_Invalid_State);
         return;
      end if;

      if State.Phase = Writer_Failed then
         Status := State.Last_Error;
         return;
      end if;

      Finalize (State, Empty, Length, Status);
      if not Is_OK (Status) or else State.Phase /= Writer_Finished then
         Length := 0;
      end if;
   end Measure;

   procedure Encode
     (Value     : Value_Type;
      Output    : in out Octet_Array;
      Written   : out Byte_Count;
      Status    : out Bind_Status;
      Max_Depth : Depth_Limit := 32)
   is
      Needed : Byte_Count;
      State  : Writer_State;
   begin
      Written := 0;

      --  Pass 1: Dry-run size measurement (never touches Output).
      Measure (Value, Needed, Status, Max_Depth);
      if not Is_OK (Status) then
         return;
      end if;

      if Needed > Output'Length then
         Status :=
           Make_Error (Error_Buffer_Exhausted, Offset => Output'Length);
         return;
      end if;

      --  Pass 2: Emit into caller-provided buffer.
      Initialize (State, Output, Max_Depth);
      Encode_Value (State, Output, Value, Status);
      if not Is_OK (Status) then
         Written := 0;
         return;
      end if;

      if not Writer_Valid (State, Output) or else State.Dry_Run then
         Written := 0;
         Status  := Make_Error (Error_Invalid_State);
         return;
      end if;

      if State.Phase = Writer_Failed then
         Written := 0;
         Status  := State.Last_Error;
         return;
      end if;

      Finalize (State, Output, Written, Status);
      if not Is_OK (Status) or else State.Phase /= Writer_Finished then
         Written := 0;
      end if;
   end Encode;

end JSON_Binder.Codec;
