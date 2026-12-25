--  Pure Ada/SPARK MD5 (RFC 1321, for legacy protocol compatibility).

with Interfaces;
with Crypto.Types; use Crypto.Types;

package Crypto.MD5
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   type MD5_State_Words is array (0 .. 3) of UInt32;

   type MD5_Context is record
      State       : MD5_State_Words     := [others => 0];
      Buffer      : Hash_Block          := [others => 0];
      Buffered    : Hash_Buffered_Count := 0;
      Total_Bytes : UInt64              := 0;
   end record;

   procedure MD5_Init (Ctx : out MD5_Context)
     with Always_Terminates,
          Post => Ctx.Buffered = 0 and then Ctx.Total_Bytes = 0;

   procedure MD5_Update
     (Ctx  : in out MD5_Context;
      Data : Octet_Array)
     with Always_Terminates,
          Pre  => Ctx.Total_Bytes <= Max_Hash_Bytes
                  and then UInt64 (Data'Length) <=
                           Max_Hash_Bytes - Ctx.Total_Bytes,
          Post => Ctx.Total_Bytes =
                    Ctx.Total_Bytes'Old + UInt64 (Data'Length);

   procedure MD5_Final
     (Ctx    : MD5_Context;
      Digest : out MD5_Digest)
     with Always_Terminates,
          Pre => Ctx.Total_Bytes <= Max_Hash_Bytes;

   function Digest (Data : Octet_Array) return MD5_Digest;

end Crypto.MD5;
