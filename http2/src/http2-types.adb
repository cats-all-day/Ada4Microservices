package body HTTP2.Types
  with SPARK_Mode => On
is
   function Matches_Client_Preface (Data : Octet_Array) return Boolean is
   begin
      if Data'Length < Client_Preface_Length then
         return False;
      end if;

      for I in 0 .. Client_Preface_Length - 1 loop
         pragma Loop_Invariant
           (for all J in 0 .. I - 1 =>
              Data (Data'First + J) = Client_Connection_Preface (J));

         if Data (Data'First + I) /= Client_Connection_Preface (I) then
            return False;
         end if;
      end loop;

      return True;
   end Matches_Client_Preface;

   function Defined_Flags_Mask
     (Frame_Type : Frame_Type_Code) return Frame_Flags
   is
   begin
      case Frame_Type is
         when Frame_Data =>
            return Flag_End_Stream or Flag_Padded;
         when Frame_Headers =>
            return Flag_End_Stream or Flag_End_Headers or Flag_Padded
              or Flag_Priority;
         when Frame_Settings | Frame_Ping =>
            return Flag_Ack;
         when Frame_Push_Promise =>
            return Flag_End_Headers or Flag_Padded;
         when Frame_Continuation =>
            return Flag_End_Headers;
         when others =>
            return Flag_None;
      end case;
   end Defined_Flags_Mask;

end HTTP2.Types;
