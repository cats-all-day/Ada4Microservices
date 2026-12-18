--  Implementation of PG_Wire.Types helpers and wire conversions.

package body PG_Wire.Types
  with SPARK_Mode => On
is

   function Span_Equals
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Target : Octet_Array) return Boolean
   is
   begin
      if Span.Length /= Target'Length then
         return False;
      end if;

      for I in 0 .. Span.Length - 1 loop
         pragma Loop_Invariant
           (for all K in 0 .. I - 1 =>
              Buf (Span.First + K) = Target (Target'First + K));
         if Buf (Span.First + I) /= Target (Target'First + I) then
            return False;
         end if;
      end loop;

      return True;
   end Span_Equals;

   function Span_Starts_With
     (Buf    : Octet_Array;
      Span   : Byte_Span;
      Prefix : Octet_Array) return Boolean
   is
   begin
      if Span.Length < Prefix'Length then
         return False;
      end if;

      if Prefix'Length = 0 then
         return True;
      end if;

      for I in 0 .. Prefix'Length - 1 loop
         pragma Loop_Invariant
           (for all K in 0 .. I - 1 =>
              Buf (Span.First + K) = Prefix (Prefix'First + K));
         if Buf (Span.First + I) /= Prefix (Prefix'First + I) then
            return False;
         end if;
      end loop;

      return True;
   end Span_Starts_With;

   function From_String (S : String) return Octet_Array is
      Result : Octet_Array (1 .. S'Length) := [others => 0];
   begin
      if S'Length = 0 then
         return Result;
      end if;

      for I in 0 .. S'Length - 1 loop
         Result (1 + I) := Octet (Character'Pos (S (S'First + I)));
      end loop;
      return Result;
   end From_String;

   procedure Negotiate_Version
     (Requested      : Protocol_Version;
      Accepted       : out Protocol_Version;
      Need_Negotiate : out Boolean;
      Supported      : out Boolean)
   is
   begin
      if Requested.Major /= 3 then
         Accepted       := Requested;
         Need_Negotiate := False;
         Supported      := False;
      elsif Requested.Minor = 0 or else Requested.Minor = 2 then
         Accepted       := Requested;
         Need_Negotiate := False;
         Supported      := True;
      elsif Requested.Minor = 1 then
         Accepted       := Protocol_Version_3_0;
         Need_Negotiate := True;
         Supported      := True;
      else
         --  Requested minor >= 3 (including protocol greasing 3.9999):
         --  downgrade uniformly to highest supported minor version (3.2).
         Accepted       := Protocol_Version_3_2;
         Need_Negotiate := True;
         Supported      := True;
      end if;
   end Negotiate_Version;

   function Is_Extension_Parameter
     (Buf  : Octet_Array;
      Name : Byte_Span) return Boolean
   is
   begin
      return Span_Starts_With (Buf, Name, Extension_Prefix);
   end Is_Extension_Parameter;

   procedure From_Wire
     (Raw   : Int16;
      Code  : out Format_Code;
      Valid : out Boolean)
   is
   begin
      case Raw is
         when 0 =>
            Code  := Format_Text;
            Valid := True;
         when 1 =>
            Code  := Format_Binary;
            Valid := True;
         when others =>
            Code  := Format_Text;
            Valid := False;
      end case;
   end From_Wire;

   procedure From_Wire
     (Raw    : Octet;
      Status : out Transaction_Status;
      Valid  : out Boolean)
   is
   begin
      if Raw = Character'Pos ('I') then
         Status := Tx_Idle;
         Valid  := True;
      elsif Raw = Character'Pos ('T') then
         Status := Tx_In_Transaction;
         Valid  := True;
      elsif Raw = Character'Pos ('E') then
         Status := Tx_Failed_Transaction;
         Valid  := True;
      else
         Status := Tx_Idle;
         Valid  := False;
      end if;
   end From_Wire;

   procedure From_Wire
     (Raw   : Int32;
      Kind  : out Auth_Kind;
      Valid : out Boolean)
   is
   begin
      case Raw is
         when 0 =>
            Kind  := Auth_Ok;
            Valid := True;
         when 2 =>
            Kind  := Auth_Kerberos_V5;
            Valid := True;
         when 3 =>
            Kind  := Auth_Cleartext_Password;
            Valid := True;
         when 5 =>
            Kind  := Auth_MD5_Password;
            Valid := True;
         when 7 =>
            Kind  := Auth_GSS;
            Valid := True;
         when 8 =>
            Kind  := Auth_GSS_Continue;
            Valid := True;
         when 9 =>
            Kind  := Auth_SSPI;
            Valid := True;
         when 10 =>
            Kind  := Auth_SASL;
            Valid := True;
         when 11 =>
            Kind  := Auth_SASL_Continue;
            Valid := True;
         when 12 =>
            Kind  := Auth_SASL_Final;
            Valid := True;
         when others =>
            Kind  := Auth_Ok;
            Valid := False;
      end case;
   end From_Wire;

end PG_Wire.Types;
