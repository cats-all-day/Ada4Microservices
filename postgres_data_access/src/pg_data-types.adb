--  Implementation of PG_Data.Types bounded identifiers, error classification,
--  and backend ErrorResponse projection.

package body PG_Data.Types
  with SPARK_Mode => On
is

   function Make_Ident (S : String) return Bounded_Ident is
      Result : Bounded_Ident := Empty_Ident;
   begin
      Result.Length := S'Length;
      if S'Length > 0 then
         for I in 0 .. S'Length - 1 loop
            pragma Loop_Invariant
              (for all K in 0 .. I - 1 =>
                 Result.Data (1 + K) =
                   Octet (Character'Pos (S (S'First + K))));
            Result.Data (1 + I) :=
              Octet (Character'Pos (S (S'First + I)));
         end loop;
      end if;
      return Result;
   end Make_Ident;

   function Classify_SQLSTATE
     (Code : SQLSTATE_Code) return Constraint_Violation_Kind
   is
   begin
      if Code (1) /= '2' or else Code (2) /= '3' then
         return Constraint_None;
      end if;

      if Code = "23505" then
         return Constraint_Unique;
      elsif Code = "23503" then
         return Constraint_Foreign_Key;
      elsif Code = "23502" then
         return Constraint_Not_Null;
      elsif Code = "23514" then
         return Constraint_Check;
      elsif Code = "23P01" then
         return Constraint_Exclusion;
      else
         return Constraint_Other;
      end if;
   end Classify_SQLSTATE;

   procedure To_Ident
     (S      : String;
      Id     : out Bounded_Ident;
      Status : out Data_Status)
   is
      Candidate : Bounded_Ident := Empty_Ident;
   begin
      if S'Length = 0 or else S'Length > Max_Ident_Length then
         Id     := Empty_Ident;
         Status := Data_Invalid_Identifier;
         return;
      end if;

      Candidate.Length := S'Length;
      for I in 0 .. S'Length - 1 loop
         pragma Loop_Invariant
           (for all K in 0 .. I - 1 =>
              Candidate.Data (1 + K) =
                Octet (Character'Pos (S (S'First + K))));
         Candidate.Data (1 + I) :=
           Octet (Character'Pos (S (S'First + I)));
      end loop;

      if not Is_Valid_Ident (Candidate) then
         Id     := Empty_Ident;
         Status := Data_Invalid_Identifier;
         return;
      end if;

      Id     := Candidate;
      Status := Data_OK;
   end To_Ident;

   procedure Copy_Span_To_Ident
     (Buf       : Octet_Array;
      Span      : Byte_Span;
      Id        : out Bounded_Ident;
      Truncated : out Boolean)
   is
      Copy_Len : Ident_Length;
   begin
      Id := Empty_Ident;
      if Span.Length > Max_Ident_Length then
         Copy_Len  := Max_Ident_Length;
         Truncated := True;
      else
         Copy_Len  := Span.Length;
         Truncated := False;
      end if;

      Id.Length := Copy_Len;
      for I in 1 .. Copy_Len loop
         Id.Data (I) := Buf (Span.First + I - 1);
      end loop;
   end Copy_Span_To_Ident;

   procedure Copy_Span_To_Error_Text
     (Buf       : Octet_Array;
      Span      : Byte_Span;
      Text      : out Bounded_Error_Text;
      Truncated : out Boolean)
   is
      Copy_Len : Error_Text_Length;
   begin
      Text := Empty_Error_Text;
      if Span.Length > Max_Error_Text then
         Copy_Len  := Max_Error_Text;
         Truncated := True;
      else
         Copy_Len  := Span.Length;
         Truncated := False;
      end if;

      Text.Length := Copy_Len;
      for I in 1 .. Copy_Len loop
         Text.Data (I) := Buf (Span.First + I - 1);
      end loop;
   end Copy_Span_To_Error_Text;

   procedure Populate_Backend_Error
     (Payload : Octet_Array;
      Fields  : Error_Notice_Fields;
      Info    : out Backend_Error_Info)
   is
      T : Boolean;
   begin
      Info           := Empty_Backend_Error;
      Info.Has_Error := True;

      if Fields.Has_Code and then Fields.Code.Length = 5 then
         for I in 1 .. 5 loop
            Info.SQLSTATE (I) :=
              Character'Val (Payload (Fields.Code.First + I - 1));
         end loop;
         Info.Constraint_Kind := Classify_SQLSTATE (Info.SQLSTATE);
      end if;

      if Fields.Has_Severity_Unloc then
         Copy_Span_To_Error_Text (Payload, Fields.Severity_Unloc,
                                  Info.Severity, T);
         Info.Truncated := Info.Truncated or else T;
      elsif Fields.Has_Severity then
         Copy_Span_To_Error_Text (Payload, Fields.Severity, Info.Severity, T);
         Info.Truncated := Info.Truncated or else T;
      end if;

      if Fields.Has_Message then
         Copy_Span_To_Error_Text (Payload, Fields.Message, Info.Message, T);
         Info.Truncated := Info.Truncated or else T;
      end if;

      if Fields.Has_Detail then
         Copy_Span_To_Error_Text (Payload, Fields.Detail, Info.Detail, T);
         Info.Truncated := Info.Truncated or else T;
      end if;

      if Fields.Has_Constraint_Name then
         Copy_Span_To_Ident (Payload, Fields.Constraint_Name,
                             Info.Constraint_Name, T);
         Info.Truncated := Info.Truncated or else T;
      end if;

      if Fields.Has_Table_Name then
         Copy_Span_To_Ident (Payload, Fields.Table_Name,
                             Info.Table_Name, T);
         Info.Truncated := Info.Truncated or else T;
      end if;

      if Fields.Has_Column_Name then
         Copy_Span_To_Ident (Payload, Fields.Column_Name,
                             Info.Column_Name, T);
         Info.Truncated := Info.Truncated or else T;
      end if;
   end Populate_Backend_Error;

end PG_Data.Types;
