--  Implementation of TLS_Client.Types validators.

package body TLS_Client.Types
  with SPARK_Mode => On
is

   function Is_Valid_Server_Name (Name : String) return Boolean is
   begin
      if Name'Length = 0 or else Name'Length > Max_Server_Name_Length then
         return False;
      end if;

      for I in Name'Range loop
         pragma Loop_Invariant
           (for all J in Name'First .. I - 1 =>
              Name (J) > ' ' and then Name (J) < ASCII.DEL);
         if Name (I) <= ' ' or else Name (I) >= ASCII.DEL then
            return False;
         end if;
      end loop;

      return True;
   end Is_Valid_Server_Name;

   function Is_Valid_CA_Path (Path : String) return Boolean is
   begin
      if Path'Length > Max_CA_Path_Length then
         return False;
      end if;

      for I in Path'Range loop
         pragma Loop_Invariant
           (for all J in Path'First .. I - 1 =>
              Path (J) >= ' ' and then Path (J) < ASCII.DEL);
         if Path (I) < ' ' or else Path (I) >= ASCII.DEL then
            return False;
         end if;
      end loop;

      return True;
   end Is_Valid_CA_Path;

end TLS_Client.Types;
