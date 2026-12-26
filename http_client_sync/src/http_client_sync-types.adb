--  Implementation of HTTP_Client_Sync.Types.

package body HTTP_Client_Sync.Types
  with SPARK_Mode => On
is
   procedure Set_CA_File
     (Cfg  : in out Client_Config;
      Path : String;
      OK   : out Boolean)
   is
   begin
      Cfg.CA_File     := [others => ' '];
      Cfg.CA_File_Len := 0;
      if not TLS_Client.Types.Is_Valid_CA_Path (Path) then
         OK := False;
         return;
      end if;

      for I in 0 .. Path'Length - 1 loop
         pragma Loop_Invariant (Cfg.CA_File_Len = 0);
         Cfg.CA_File (1 + I) := Path (Path'First + I);
      end loop;
      Cfg.CA_File_Len := Path'Length;
      OK := True;
   end Set_CA_File;

end HTTP_Client_Sync.Types;
