--  Implementation of Spark_Router_Verify typed DTO codecs and handler.

with Interfaces;

package body Spark_Router_Verify
  with SPARK_Mode => On
is
   procedure Decode_Quantity is new Decode_Bounded_Int
     (Target_Int => Item_Quantity);

   procedure Decode_Create_Item
     (Input  : JSON_Parser.Types.Octet_Array;
      State  : in out Decoder_State;
      Value  : out Create_Item_Request;
      Status : out Bind_Status)
   is
      Tracker  : Object_Tracker;
      Required : constant Field_Flags :=
        [1 => True, 2 => True, others => False];
      Has_More : Boolean;
      Key_Span : JSON_Parser.Types.Byte_Span;
      Qty      : Item_Quantity;
   begin
      Value := Default_Create_Item_Request;
      Init_Tracker (Tracker, Field_Count => 2, Required => Required);

      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (not State.Failed);
         pragma Loop_Invariant (Tracker.Field_Count = 2);
         pragma Loop_Invariant (Tracker.Required = Required);

         Next_Object_Field (Input, State, Has_More, Key_Span, Status);
         if not Is_OK (Status) then
            return;
         end if;
         exit when not Has_More;

         if Key_Equals (Input, Key_Span, "name") then
            Mark_Field_Seen (Tracker, 1, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Name_Strings.Decode (Input, State, Value.Name, Status);
            if not Is_OK (Status) then
               return;
            end if;
         elsif Key_Equals (Input, Key_Span, "quantity") then
            Mark_Field_Seen (Tracker, 2, Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Decode_Quantity (Input, State, Qty, Status);
            if not Is_OK (Status) then
               return;
            end if;
            Value.Quantity := Qty;
         else
            Handle_Unknown_Field (Input, State, Key_Span, Status);
            if not Is_OK (Status) then
               return;
            end if;
         end if;
      end loop;

      Validate_Required_Fields (Tracker, Input, State, Status);
   end Decode_Create_Item;

   procedure Encode_Create_Item_Response
     (State  : in out Writer_State;
      Output : in out JSON_Parser.Types.Octet_Array;
      Value  : Create_Item_Response;
      Status : out Bind_Status)
   is
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Bool_Field (State, Output, "accepted", Value.Accepted, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Int64_Field
        (State, Output, "item_id", Interfaces.Integer_64 (Value.Item_Id),
         Status);
      if not Is_OK (Status) then
         return;
      end if;

      Name_Strings.Encode_Field (State, Output, "name", Value.Name, Status);
      if not Is_OK (Status) then
         return;
      end if;

      End_Object (State, Output, Status);
   end Encode_Create_Item_Response;

   procedure Handle_Create_Item
     (Request     : Create_Item_Request;
      Response    : out Create_Item_Response;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean)
   is
   begin
      Response :=
        (Accepted => True,
         Item_Id  => Request.Quantity,
         Name     => Request.Name);
      HTTP_Status := Status_201_Created;
      OK          := True;
   end Handle_Create_Item;

end Spark_Router_Verify;
