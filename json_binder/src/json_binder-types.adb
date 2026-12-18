--  Implementation of JSON_Binder.Types helpers.

package body JSON_Binder.Types
  with SPARK_Mode => On
is

   function Error_Code_Name (Err : Bind_Error_Kind) return String is
   begin
      case Err is
         when Bind_OK                      => return "ok";
         when Error_Malformed_JSON         => return "malformed_json";
         when Error_Unexpected_EOF         => return "unexpected_eof";
         when Error_Trailing_Data          => return "trailing_data";
         when Error_Max_Depth_Exceeded     => return "max_depth_exceeded";
         when Error_Type_Mismatch          => return "type_mismatch";
         when Error_Missing_Required_Field => return "missing_required_field";
         when Error_Unknown_Field          => return "unknown_field";
         when Error_Duplicate_Field        => return "duplicate_field";
         when Error_String_Overflow        => return "string_overflow";
         when Error_Number_Overflow        => return "number_overflow";
         when Error_Array_Overflow         => return "array_overflow";
         when Error_Buffer_Exhausted       => return "buffer_exhausted";
         when Error_Invalid_UTF8           => return "invalid_utf8";
         when Error_Invalid_Value          => return "invalid_value";
         when Error_Invalid_State          => return "invalid_state";
      end case;
   end Error_Code_Name;

   procedure Init_Tracker
     (Tracker     : out Object_Tracker;
      Field_Count : Field_Count_Type;
      Required    : Field_Flags := [others => False])
   is
   begin
      Tracker :=
        (Field_Count => Field_Count,
         Required    => Required,
         Seen        => [others => False]);
   end Init_Tracker;

end JSON_Binder.Types;
