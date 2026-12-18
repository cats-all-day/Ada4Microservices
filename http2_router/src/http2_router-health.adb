--  Implementation of HTTP2_Router.Health probe handlers.

with Interfaces;

package body HTTP2_Router.Health
  with SPARK_Mode => On
is
   use HTTP2.Types;

   Alive_Body     : constant String := "{""status"":""alive""}";
   Method_NA_Body : constant String := "{""error"":""method_not_allowed""}";

   subtype Health_Buf_Len is Natural range 0 .. Max_Health_Body_Size;

   procedure Append_Lit
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Lit : String)
     with Pre  => Buf'Length >= Max_Health_Body_Size
                  and then Lit'Length <= Max_Health_Body_Size - Len,
          Post => Len = Len'Old + Lit'Length;

   procedure Append_Bool
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Val : Boolean)
     with Pre  => Buf'Length >= Max_Health_Body_Size
                  and then Len <= Max_Health_Body_Size - 5,
          Post => Len in Len'Old + 4 .. Len'Old + 5;

   procedure Append_Nat
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Val : Natural)
     with Pre  => Buf'Length >= Max_Health_Body_Size
                  and then Len <= Max_Health_Body_Size - 20,
          Post => Len in Len'Old + 1 .. Len'Old + 20;

   procedure Append_Lit
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Lit : String)
   is
   begin
      if Lit'Length > 0 then
         for I in 0 .. Lit'Length - 1 loop
            Buf (Buf'First + Len + I) :=
              Octet (Character'Pos (Lit (Lit'First + I)));
         end loop;
         Len := Len + Lit'Length;
      end if;
   end Append_Lit;

   procedure Append_Bool
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Val : Boolean)
   is
   begin
      if Val then
         Append_Lit (Buf, Len, "true");
      else
         Append_Lit (Buf, Len, "false");
      end if;
   end Append_Bool;

   procedure Append_Nat
     (Buf : in out Octet_Array;
      Len : in out Health_Buf_Len;
      Val : Natural)
   is
      Num_Buf : Octet_Array (1 .. 20);
      Num_Len : Natural;
   begin
      Format_UInt64_Decimal (Interfaces.Unsigned_64 (Val), Num_Buf, Num_Len);
      for I in 0 .. Num_Len - 1 loop
         Buf (Buf'First + Len + I) := Num_Buf (1 + I);
      end loop;
      Len := Len + Num_Len;
   end Append_Nat;

   procedure Handle_Liveness
     (Method      : HTTP_Method;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
   begin
      Body_Buf := [others => 0];
      if Method = Method_GET or else Method = Method_HEAD then
         HTTP_Status := Status_200_OK;
         Build_Basic_Response_Headers
           (Status_200_OK,
            Content_Type_JSON,
            Interfaces.Unsigned_64 (Alive_Body'Length),
            Headers);
         Append_Header (Headers, "cache-control", "no-store");
         if Method = Method_HEAD then
            Body_Len := 0;
         else
            Copy_String_To_HTTP2 (Alive_Body, Body_Buf);
            Body_Len := Alive_Body'Length;
         end if;
      else
         HTTP_Status := Status_405_Method_Not_Allowed;
         Build_Method_Not_Allowed_Headers
           (GET_And_HEAD,
            Content_Type_JSON,
            Interfaces.Unsigned_64 (Method_NA_Body'Length),
            Headers);
         Append_Header (Headers, "cache-control", "no-store");
         Copy_String_To_HTTP2 (Method_NA_Body, Body_Buf);
         Body_Len := Method_NA_Body'Length;
      end if;
   end Handle_Liveness;

   procedure Handle_Readiness
     (Method      : HTTP_Method;
      State       : Readiness_State;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
   is
      Len : Health_Buf_Len := 0;
   begin
      Body_Buf := [others => 0];
      if Method = Method_GET or else Method = Method_HEAD then
         if Is_Ready (State) then
            HTTP_Status := Status_200_OK;
         else
            HTTP_Status := Status_503_Service_Unavailable;
         end if;

         Append_Lit (Body_Buf, Len, "{""status"":""");
         if Is_Ready (State) then
            Append_Lit (Body_Buf, Len, "ready");
         else
            Append_Lit (Body_Buf, Len, "not_ready");
         end if;
         Append_Lit (Body_Buf, Len, """,""pool_ready"":");
         Append_Bool (Body_Buf, Len, State.Pool_Ready);
         Append_Lit (Body_Buf, Len, ",""backend_ready"":");
         Append_Bool (Body_Buf, Len, State.Backend_Ready);
         Append_Lit (Body_Buf, Len, ",""shutting_down"":");
         Append_Bool (Body_Buf, Len, State.Shutting_Down);
         Append_Lit (Body_Buf, Len, ",""active_connections"":");
         Append_Nat (Body_Buf, Len, State.Active_Connections);
         Append_Lit (Body_Buf, Len, ",""max_connections"":");
         Append_Nat (Body_Buf, Len, State.Max_Connections);
         Append_Lit (Body_Buf, Len, ",""available_pool_slots"":");
         Append_Nat (Body_Buf, Len, State.Available_Pool_Slots);
         Append_Lit (Body_Buf, Len, "}");

         Build_Basic_Response_Headers
           (HTTP_Status,
            Content_Type_JSON,
            Interfaces.Unsigned_64 (Len),
            Headers);
         Append_Header (Headers, "cache-control", "no-store");

         if Method = Method_HEAD then
            Body_Buf := [others => 0];
            Body_Len := 0;
         else
            Body_Len := Len;
         end if;
      else
         HTTP_Status := Status_405_Method_Not_Allowed;
         Build_Method_Not_Allowed_Headers
           (GET_And_HEAD,
            Content_Type_JSON,
            Interfaces.Unsigned_64 (Method_NA_Body'Length),
            Headers);
         Append_Header (Headers, "cache-control", "no-store");
         Copy_String_To_HTTP2 (Method_NA_Body, Body_Buf);
         Body_Len := Method_NA_Body'Length;
      end if;
   end Handle_Readiness;

end HTTP2_Router.Health;
