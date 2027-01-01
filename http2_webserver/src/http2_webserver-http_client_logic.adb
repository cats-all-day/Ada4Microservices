--  Pure SPARK Gold implementation of HTTP2_Webserver.HTTP_Client_Logic.

with HTTP2.Fields;
with HTTP2_Webserver.Config;

package body HTTP2_Webserver.HTTP_Client_Logic
  with SPARK_Mode => On
is
   use type HTTP2.Types.Octet;

   function Same_Host_Port_TLS
     (H1      : HTTP_Client.Types.Bounded_Host;
      P1      : HTTP_Client.Types.Port_Number;
      TLS1    : Boolean;
      CA1     : String;
      CA1_Len : Natural;
      H2      : HTTP_Client.Types.Bounded_Host;
      P2      : HTTP_Client.Types.Port_Number;
      TLS2    : Boolean;
      CA2     : String;
      CA2_Len : Natural) return Boolean
   is
   begin
      if P1 /= P2 or else TLS1 /= TLS2 or else H1.Length /= H2.Length then
         return False;
      end if;
      for I in 1 .. H1.Length loop
         if H1.Data (I) /= H2.Data (I) then
            return False;
         end if;
      end loop;
      if TLS1 then
         if CA1_Len /= CA2_Len then
            return False;
         end if;
         for I in 0 .. CA1_Len - 1 loop
            if CA1 (CA1'First + I) /= CA2 (CA2'First + I) then
               return False;
            end if;
         end loop;
      end if;
      return True;
   end Same_Host_Port_TLS;

   function Is_DNS_Failover_Error
     (Failed : Boolean;
      Reason : DNS_Resolver.Client.Failure_Reason;
      RCode  : DNS_Resolver.Types.RCode_Value) return Boolean
   is
   begin
      if not Failed then
         return False;
      end if;
      case Reason is
         when DNS_Resolver.Client.Fail_Timeout
            | DNS_Resolver.Client.Fail_TCP_Error
            | DNS_Resolver.Client.Fail_Malformed_Response =>
            return True;
         when DNS_Resolver.Client.Fail_RCode_Error =>
            return RCode = 2 or else RCode = 4 or else RCode = 5;
         when others =>
            return False;
      end case;
   end Is_DNS_Failover_Error;

   function To_Lower_Byte (B : HTTP2.Types.Octet) return HTTP2.Types.Octet is
     (if B in 65 .. 90 then B + 32 else B);

   procedure Format_Authority
     (Req : HTTP_Client.Types.Request_Spec;
      Buf : out String;
      Len : out Natural)
     with Pre  => HTTP_Client.Types.Is_Valid_Request (Req)
                  and then Buf'First = 1
                  and then Buf'Length >=
                    HTTP_Client.Types.Max_Host_Length + 6,
          Post => Len <= Buf'Length;

   procedure Format_Authority
     (Req : HTTP_Client.Types.Request_Spec;
      Buf : out String;
      Len : out Natural)
   is
      H_Len : constant Natural := Req.Host.Length;
      P     : Natural := Natural (Req.Port);
      Digs  : String (1 .. 5) := [others => '0'];
      D_Cnt : Natural := 0;
   begin
      Buf := [others => ' '];
      for I in 1 .. H_Len loop
         Buf (I) := Req.Host.Data (I);
      end loop;
      Len := H_Len;

      if Req.Port /= HTTP_Client.Types.Default_Port (Req.Scheme) then
         Len := Len + 1;
         Buf (Len) := ':';
         while P > 0 and then D_Cnt < 5 loop
            pragma Loop_Invariant (D_Cnt in 0 .. 4);
            pragma Loop_Variant (Decreases => P);
            D_Cnt := D_Cnt + 1;
            Digs (D_Cnt) := Character'Val (Character'Pos ('0') + (P mod 10));
            P := P / 10;
         end loop;
         for I in reverse 1 .. D_Cnt loop
            pragma Loop_Invariant (Len = H_Len + 1 + (D_Cnt - I));
            Len := Len + 1;
            Buf (Len) := Digs (I);
         end loop;
      end if;
   end Format_Authority;

   procedure Prepare_Outbound_Trace
     (Req               : in out HTTP_Client.Types.Request_Spec;
      Parent_Trace      : HTTP2_Webserver.Traceparent.Trace_Context;
      Parent_Tracestate : HTTP2_Webserver.Traceparent.Bounded_Tracestate;
      Span_Entropy      : HTTP2_Webserver.Traceparent.Span_ID_Bytes;
      Has_Entropy       : Boolean;
      Traceparent_OK    : out Boolean;
      Tracestate_OK     : out Boolean)
   is
      Child_Trace : Traceparent.Trace_Context;
   begin
      Traceparent_OK := False;
      Tracestate_OK  := False;

      if not Traceparent.Is_Valid_Context (Parent_Trace) then
         return;
      end if;

      if Has_Entropy
        and then not HTTP_Client.Types.Has_Header (Req.Headers, "traceparent")
      then
         Traceparent.Make_Child (Parent_Trace, Span_Entropy, Child_Trace);
         Traceparent.Inject_Header (Req, Child_Trace, Traceparent_OK);
      end if;

      if Traceparent.Is_Valid_Tracestate (Parent_Tracestate)
        and then not HTTP_Client.Types.Has_Header (Req.Headers, "tracestate")
      then
         Traceparent.Inject_Tracestate_Header
           (Req, Parent_Tracestate, Tracestate_OK);
      end if;
   end Prepare_Outbound_Trace;

   procedure Build_H2_Request_Headers
     (Req    : HTTP_Client.Types.Request_Spec;
      Fields : out HTTP2.HPACK.Field_List;
      OK     : out Boolean)
   is
      Auth_Buf : String (1 .. HTTP_Client.Types.Max_Host_Length + 6);
      Auth_Len : Natural;
      Add_OK   : Boolean;
   begin
      Fields := HTTP2.HPACK.Empty_Field_List;
      OK     := False;
      Format_Authority (Req, Auth_Buf, Auth_Len);

      HTTP2.HPACK.Try_Append_Field_String
        (Fields, ":method", HTTP_Client.Types.Method_String (Req.Method),
         Add_OK);
      if not Add_OK then
         return;
      end if;

      HTTP2.HPACK.Try_Append_Field_String
        (Fields, ":scheme", HTTP_Client.Types.Scheme_String (Req.Scheme),
         Add_OK);
      if not Add_OK then
         return;
      end if;

      HTTP2.HPACK.Try_Append_Field_String
        (Fields, ":authority", Auth_Buf (1 .. Auth_Len), Add_OK);
      if not Add_OK then
         return;
      end if;

      HTTP2.HPACK.Try_Append_Field_String
        (Fields, ":path", Req.Target.Data (1 .. Req.Target.Length), Add_OK);
      if not Add_OK then
         return;
      end if;

      for I in 1 .. Req.Headers.Count loop
         declare
            Src : constant HTTP2.HPACK.Field_Line :=
              HTTP2.HPACK.Get_Field_Line (Req.Headers, I);
            Dst : HTTP2.HPACK.Field_Line := HTTP2.HPACK.Empty_Field;
         begin
            if Src.Name_Len > 0 then
               for K in 1 .. Src.Name_Len loop
                  Dst.Name (K) := To_Lower_Byte (Src.Name (K));
               end loop;
               Dst.Name_Len := Src.Name_Len;
               for K in 1 .. Src.Value_Len loop
                  Dst.Value (K) := Src.Value (K);
               end loop;
               Dst.Value_Len := Src.Value_Len;

               if not HTTP_Client.Types.Equal_Ignore_Case
                        (Dst.Name (1 .. Dst.Name_Len), "host")
                 and then not HTTP2.Fields.Is_Forbidden_Connection_Header
                                (Dst.Name (1 .. Dst.Name_Len),
                                 Dst.Value (1 .. Dst.Value_Len))
               then
                  HTTP2.HPACK.Try_Append_Field_Line (Fields, Dst, Add_OK);
                  if not Add_OK then
                     return;
                  end if;
               end if;
            end if;
         end;
      end loop;

      OK := True;
   end Build_H2_Request_Headers;

   procedure Extract_H2_Response_Head
     (Fields        : HTTP2.HPACK.Field_List;
      End_Stream    : Boolean;
      Stream_ID     : HTTP2.Types.Non_Zero_Stream_ID;
      Interim_Count : in out Natural;
      Head          : out HTTP_Client.Types.Response_Head;
      Outcome       : out H2_Headers_Outcome)
   is
      Info : HTTP2.Fields.Validated_Response_Info;
      V_St : HTTP2.Types.Protocol_Status;
   begin
      Head := HTTP_Client.Types.Empty_Response_Head;

      HTTP2.Fields.Validate_Response_Headers
        (Fields, End_Stream, Stream_ID, Info, V_St);
      if not HTTP2.Types.Is_OK (V_St) then
         Outcome := H2_Hdr_Invalid;
         return;
      end if;

      if Info.Is_Informational then
         if Interim_Count >= Max_H2_Interim_Responses then
            Outcome := H2_Hdr_Too_Many_Interim;
         else
            Interim_Count := Interim_Count + 1;
            Outcome       := H2_Hdr_Interim;
         end if;
         return;
      end if;

      Head.Status_Code        := Info.Status_Code;
      Head.Has_Content_Length := Info.Has_Content_Length;
      Head.Content_Length     := Info.Content_Length;

      for I in 1 .. Fields.Count loop
         declare
            Nm     : constant HTTP2.Types.Octet_Array :=
              HTTP2.HPACK.Field_Name (Fields, I);
            Vl     : constant HTTP2.Types.Octet_Array :=
              HTTP2.HPACK.Field_Value (Fields, I);
            Add_OK : Boolean;
         begin
            if Nm'Length > 0
              and then Nm (Nm'First) /= Character'Pos (':')
            then
               HTTP2.HPACK.Try_Append_Field (Head.Headers, Nm, Vl, Add_OK);
               pragma Unreferenced (Add_OK);
            end if;
         end;
      end loop;

      Outcome := H2_Hdr_Final;
   end Extract_H2_Response_Head;

   procedure Alloc_Pool_Slot
     (In_Use : in out Boolean_Slot_Map;
      Idx    : out Natural)
   is
   begin
      Idx := 0;
      for I in In_Use'Range loop
         pragma Loop_Invariant
           (for all K in In_Use'First .. I - 1 => In_Use (K));
         pragma Loop_Invariant (In_Use = In_Use'Loop_Entry);
         if not In_Use (I) then
            In_Use (I) := True;
            Idx        := I;
            return;
         end if;
      end loop;
   end Alloc_Pool_Slot;

   procedure Free_Pool_Slot
     (In_Use : in out Boolean_Slot_Map;
      Idx    : in out Natural)
   is
   begin
      if Idx in In_Use'Range then
         In_Use (Idx) := False;
      end if;
      Idx := 0;
   end Free_Pool_Slot;

   function Compute_Min_Timeout_Ms
     (Current_Best : Natural;
      Has_DL       : Boolean;
      Now_Ms       : Interfaces.Unsigned_64;
      DL_Ms        : Interfaces.Unsigned_64) return Natural
   is
      Diff : Interfaces.Unsigned_64;
   begin
      if not Has_DL then
         return Current_Best;
      end if;
      if Now_Ms >= DL_Ms then
         return 0;
      end if;
      Diff := DL_Ms - Now_Ms;
      if Diff >= Interfaces.Unsigned_64 (Current_Best) then
         return Current_Best;
      elsif Diff > Interfaces.Unsigned_64 (Config.Max_Timeout_Ms) then
         return Current_Best;
      else
         return Natural (Diff);
      end if;
   end Compute_Min_Timeout_Ms;

   procedure Decide_DNS_Evaluation
     (Any_In_Flight   : Boolean;
      V6_Done         : Boolean;
      V6_Resp         : DNS_Resolver.Types.Decoded_Response;
      V4_Done         : Boolean;
      V4_Resp         : DNS_Resolver.Types.Decoded_Response;
      A_Failover      : Boolean;
      AAAA_Failover   : Boolean;
      NS_Idx          : Positive;
      NS_Count        : Natural;
      Cand_Idx        : Positive;
      Cand_Count      : Natural;
      Default_TTL_S   : Positive;
      Outcome         : out DNS_Eval_Outcome;
      Merged          : out HTTP2_Webserver.DNS_Local.Merged_Endpoint_List;
      Effective_TTL_S : out Interfaces.Integer_64)
   is
      TTL_S : Interfaces.Integer_64;
   begin
      Merged          := DNS_Local.Empty_Merged_List;
      Effective_TTL_S := 0;

      if Any_In_Flight then
         Outcome := DNS_Wait;
         return;
      end if;

      DNS_Local.Merge_Happy_Eyeballs
        (V6_Resp => V6_Resp,
         Has_V6  => V6_Done,
         V4_Resp => V4_Resp,
         Has_V4  => V4_Done,
         Merged  => Merged);

      if Merged.Count > 0 then
         TTL_S := Interfaces.Integer_64 (Default_TTL_S);
         if Merged.Has_Min_TTL
           and then Interfaces.Integer_64 (Merged.Min_TTL) < TTL_S
         then
            TTL_S := Interfaces.Integer_64'Max
              (1, Interfaces.Integer_64 (Merged.Min_TTL));
         end if;
         Effective_TTL_S := TTL_S;
         Outcome         := DNS_Resolved;
         return;
      end if;

      if NS_Idx < NS_Count and then (A_Failover or else AAAA_Failover) then
         Outcome := DNS_Next_NS;
      elsif Cand_Idx < Cand_Count then
         Outcome := DNS_Next_Candidate;
      else
         Outcome := DNS_Exhausted;
      end if;
   end Decide_DNS_Evaluation;

end HTTP2_Webserver.HTTP_Client_Logic;
