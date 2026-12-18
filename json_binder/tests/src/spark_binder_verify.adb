--  Implementation of Spark_Binder_Verify nested DTO codecs and endpoint.

package body Spark_Binder_Verify
  with SPARK_Mode => On
is

   procedure Decode_Int64_Plain
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Interfaces.Integer_64;
      Status : out Bind_Status)
   is
   begin
      Decode_Int64 (Input, State, Value, Status);
   end Decode_Int64_Plain;

   procedure Encode_Int64_Plain
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Interfaces.Integer_64;
      Status : out Bind_Status)
   is
   begin
      Write_Int64 (State, Output, Value, Status);
   end Encode_Int64_Plain;

   procedure Decode_Address
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Address_DTO;
      Status : out Bind_Status)
   is
      Trk   : Object_Tracker;
      Req   : constant Field_Flags := [1 => True, 2 => True, others => False];
      Has_F : Boolean;
      K     : Byte_Span;
   begin
      Value := Default_Address;
      Init_Tracker (Trk, 2, Req);
      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (Trk.Field_Count = 2);
         pragma Loop_Invariant (Trk.Required = Req);

         Next_Object_Field (Input, State, Has_F, K, Status);
         if not Is_OK (Status) then
            Value := Default_Address;
            return;
         end if;
         exit when not Has_F;

         if Key_Equals (Input, K, "city") then
            Mark_Field_Seen (Trk, 1, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Address;
               return;
            end if;
            Name_Strings.Decode (Input, State, Value.City, Status);
         elsif Key_Equals (Input, K, "zip") then
            Mark_Field_Seen (Trk, 2, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Address;
               return;
            end if;
            Decode_Port (Input, State, Value.Zip, Status);
         else
            Handle_Unknown_Field (Input, State, K, Status);
         end if;

         if not Is_OK (Status) then
            Value := Default_Address;
            return;
         end if;
      end loop;

      Validate_Required_Fields (Trk, Input, State, Status);
      if not Is_OK (Status) then
         Value := Default_Address;
      end if;
   end Decode_Address;

   procedure Encode_Address
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Address_DTO;
      Status : out Bind_Status)
   is
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Name_Strings.Encode_Field (State, Output, "city", Value.City, Status);
      if not Is_OK (Status) then
         return;
      end if;
      Write_UInt64_Field
        (State, Output, "zip", Interfaces.Unsigned_64 (Value.Zip), Status);
      if not Is_OK (Status) then
         return;
      end if;
      End_Object (State, Output, Status);
   end Encode_Address;

   procedure Decode_Order
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Order_DTO;
      Status : out Bind_Status)
   is
      Trk   : Object_Tracker;
      Req   : constant Field_Flags :=
        [1 => True, 2 => True, 3 => True, 4 => True, 5 => True,
         others => False];
      Has_F : Boolean;
      K     : Byte_Span;
      Cnt   : Natural;
   begin
      Value := Default_Order;
      Init_Tracker (Trk, 8, Req);
      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (Trk.Field_Count = 8);
         pragma Loop_Invariant (Trk.Required = Req);

         Next_Object_Field (Input, State, Has_F, K, Status);
         if not Is_OK (Status) then
            Value := Default_Order;
            return;
         end if;
         exit when not Has_F;

         if Key_Equals (Input, K, "id") then
            Mark_Field_Seen (Trk, 1, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Int64 (Input, State, Value.Id, Status);
         elsif Key_Equals (Input, K, "customer") then
            Mark_Field_Seen (Trk, 2, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Name_Strings.Decode (Input, State, Value.Customer, Status);
         elsif Key_Equals (Input, K, "port") then
            Mark_Field_Seen (Trk, 3, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Port (Input, State, Value.Port, Status);
         elsif Key_Equals (Input, K, "priority") then
            Mark_Field_Seen (Trk, 4, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Priority (Input, State, Value.Priority, Status);
         elsif Key_Equals (Input, K, "amount") then
            Mark_Field_Seen (Trk, 5, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Float64 (Input, State, Value.Amount, Status);
         elsif Key_Equals (Input, K, "expedited") then
            Mark_Field_Seen (Trk, 6, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Bool (Input, State, Value.Expedited, Status);
         elsif Key_Equals (Input, K, "shipping") then
            Mark_Field_Seen (Trk, 7, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Nullable_Address
              (Input, State, Value.Has_Shipping, Value.Shipping, Status);
         elsif Key_Equals (Input, K, "tags") then
            Mark_Field_Seen (Trk, 8, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order;
               return;
            end if;
            Decode_Int_Array (Input, State, Value.Tags, Cnt, Status);
            if Is_OK (Status) then
               Value.Tag_Count := Cnt;
            end if;
         else
            Handle_Unknown_Field (Input, State, K, Status);
         end if;

         if not Is_OK (Status) then
            Value := Default_Order;
            return;
         end if;
      end loop;

      Validate_Required_Fields (Trk, Input, State, Status);
      if not Is_OK (Status) then
         Value := Default_Order;
      end if;
   end Decode_Order;

   procedure Encode_Order
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Order_DTO;
      Status : out Bind_Status)
   is
   begin
      Begin_Object (State, Output, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Int64_Field (State, Output, "id", Value.Id, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Name_Strings.Encode_Field
        (State, Output, "customer", Value.Customer, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_UInt64_Field
        (State, Output, "port", Interfaces.Unsigned_64 (Value.Port), Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_UInt64_Field
        (State, Output, "priority",
         Interfaces.Unsigned_64 (Value.Priority), Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Float64_Field (State, Output, "amount", Value.Amount, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Bool_Field
        (State, Output, "expedited", Value.Expedited, Status);
      if not Is_OK (Status) then
         return;
      end if;

      if Value.Has_Shipping then
         Write_Key (State, Output, "shipping", Status);
         if not Is_OK (Status) then
            return;
         end if;
         Encode_Address (State, Output, Value.Shipping, Status);
      else
         Write_Null_Field (State, Output, "shipping", Status);
      end if;
      if not Is_OK (Status) then
         return;
      end if;

      Write_Key (State, Output, "tags", Status);
      if not Is_OK (Status) then
         return;
      end if;
      Encode_Int_Array (State, Output, Value.Tags, Value.Tag_Count, Status);
      if not Is_OK (Status) then
         return;
      end if;

      End_Object (State, Output, Status);
   end Encode_Order;

   procedure Decode_Order_Response
     (Input  : Octet_Array;
      State  : in out Decoder_State;
      Value  : out Order_Response_DTO;
      Status : out Bind_Status)
   is
      Trk   : Object_Tracker;
      Req   : constant Field_Flags :=
        [1 => True, 2 => True, 3 => True, 4 => True, others => False];
      Has_F : Boolean;
      K     : Byte_Span;
   begin
      Value := Default_Order_Response;
      Init_Tracker (Trk, 4, Req);
      Begin_Object (Input, State, Status);
      if not Is_OK (Status) then
         return;
      end if;

      loop
         pragma Loop_Invariant (Decoder_Valid (State, Input));
         pragma Loop_Invariant (Trk.Field_Count = 4);
         pragma Loop_Invariant (Trk.Required = Req);

         Next_Object_Field (Input, State, Has_F, K, Status);
         if not Is_OK (Status) then
            Value := Default_Order_Response;
            return;
         end if;
         exit when not Has_F;

         if Key_Equals (Input, K, "accepted") then
            Mark_Field_Seen (Trk, 1, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order_Response;
               return;
            end if;
            Decode_Bool (Input, State, Value.Accepted, Status);
         elsif Key_Equals (Input, K, "order_id") then
            Mark_Field_Seen (Trk, 2, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order_Response;
               return;
            end if;
            Decode_Int64 (Input, State, Value.Order_Id, Status);
         elsif Key_Equals (Input, K, "total") then
            Mark_Field_Seen (Trk, 3, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order_Response;
               return;
            end if;
            Decode_Float64 (Input, State, Value.Total, Status);
         elsif Key_Equals (Input, K, "note") then
            Mark_Field_Seen (Trk, 4, Input, State, K, Status);
            if not Is_OK (Status) then
               Value := Default_Order_Response;
               return;
            end if;
            Name_Strings.Decode (Input, State, Value.Note, Status);
         else
            Handle_Unknown_Field (Input, State, K, Status);
         end if;

         if not Is_OK (Status) then
            Value := Default_Order_Response;
            return;
         end if;
      end loop;

      Validate_Required_Fields (Trk, Input, State, Status);
      if not Is_OK (Status) then
         Value := Default_Order_Response;
      end if;
   end Decode_Order_Response;

   procedure Encode_Order_Response
     (State  : in out Writer_State;
      Output : in out Octet_Array;
      Value  : Order_Response_DTO;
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

      Write_Int64_Field (State, Output, "order_id", Value.Order_Id, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Write_Float64_Field (State, Output, "total", Value.Total, Status);
      if not Is_OK (Status) then
         return;
      end if;

      Name_Strings.Encode_Field (State, Output, "note", Value.Note, Status);
      if not Is_OK (Status) then
         return;
      end if;

      End_Object (State, Output, Status);
   end Encode_Order_Response;

   procedure Handle_Order
     (Request     : Order_DTO;
      Response    : out Order_Response_DTO;
      HTTP_Status : out HTTP_Status_Code;
      OK          : out Boolean)
   is
      Note_Status : Bind_Status;
   begin
      if Request.Amount < 0.0 then
         HTTP_Status := HTTP_422_Unprocessable_Entity;
         OK          := False;
         Response.Accepted := False;
         Response.Order_Id := Request.Id;
         Response.Total    := 0.0;
         Name_Strings.From_String
           ("negative_amount", Response.Note, Note_Status);
         if not Is_OK (Note_Status) then
            Response.Note := Name_Strings.Empty_String;
         end if;
         return;
      end if;

      HTTP_Status       := HTTP_201_Created;
      OK                := True;
      Response.Accepted := True;
      Response.Order_Id := Request.Id;
      Response.Total    := Request.Amount;
      Name_Strings.From_String ("created", Response.Note, Note_Status);
      if not Is_OK (Note_Status) then
         Response.Note := Name_Strings.Empty_String;
      end if;
   end Handle_Order;

end Spark_Binder_Verify;
