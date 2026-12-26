--  Core statically bounded types, status codes, checked timestamp arithmetic,
--  bounded containers, and zero-allocation octet-buffer bridges for
--  App_Session_Management.

with Interfaces;
with Crypto.Types;
with HTTP2.Types;

package App_Session_Management.Types
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   use type Interfaces.Integer_64;

   --  Static bounds guaranteeing zero heap allocation and overflow-free proof.
   Token_Entropy_Bytes      : constant := 32;
   Token_Text_Length        : constant := 43;
   Max_Token_Length         : constant := 128;
   Hash_Digest_Bytes        : constant := 32;
   Hash_Hex_Length          : constant := 64;
   Max_Subject_Length       : constant := 128;
   Max_Metadata_Length      : constant := 256;
   Max_Cookie_Name_Length   : constant := 64;
   Max_Cookie_Path_Length   : constant := 128;
   Max_Cookie_Domain_Length : constant := 128;
   Max_Cookie_Header_Length : constant := 4_096;
   Max_Set_Cookie_Length    : constant := 640;

   --  Flat domain error/status taxonomy.
   type Session_Status is
     (Status_OK,
      Status_Invalid_Argument,
      Status_Invalid_Policy,
      Status_Invalid_Token,
      Status_Invalid_Subject,
      Status_Invalid_Metadata,
      Status_Timestamp_Overflow,
      Status_Clock_Skew,
      Status_Session_Revoked,
      Status_Session_Expired,
      Status_Token_Mismatch,
      Status_Cookie_Not_Found,
      Status_Cookie_Malformed,
      Status_Cookie_Duplicate,
      Status_Cookie_Too_Long,
      Status_Cookie_Invalid_Name,
      Status_Cookie_Invalid_Attr,
      Status_Buffer_Too_Small,
      Status_Store_Error);

   function Is_OK (S : Session_Status) return Boolean is (S = Status_OK);

   --  Unix epoch seconds (non-negative, overflow-checked).
   subtype Timestamp_Seconds is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;
   subtype Duration_Seconds is
     Interfaces.Integer_64 range 0 .. Interfaces.Integer_64'Last;
   subtype Positive_Duration_Seconds is
     Interfaces.Integer_64 range 1 .. Interfaces.Integer_64'Last;

   procedure Checked_Add_Seconds
     (Base      : Timestamp_Seconds;
      Delta_Sec : Duration_Seconds;
      Result    : out Timestamp_Seconds;
      Status    : out Session_Status)
     with Contract_Cases =>
       (Delta_Sec <= Timestamp_Seconds'Last - Base =>
          Status = Status_OK and then Result = Base + Delta_Sec,
        Delta_Sec > Timestamp_Seconds'Last - Base =>
          Status = Status_Timestamp_Overflow and then Result = 0);

   --  Printable ASCII check excluding CTLs and DEL.
   function Is_Printable_ASCII_No_CTL
     (B : Crypto.Types.Octet) return Boolean
   is (B >= 16#20# and then B <= 16#7E#);

   function Is_Visible_ASCII_No_Space
     (B : Crypto.Types.Octet) return Boolean
   is (B >= 16#21# and then B <= 16#7E#);

   --  Opaque token hash (raw SHA-256 digest; never stores raw token).
   subtype Token_Hash is Crypto.Types.SHA256_Digest;
   Zero_Hash : constant Token_Hash := [others => 0];
   subtype Token_Hash_Hex is
     Crypto.Types.Octet_Array (1 .. Hash_Hex_Length);

   --  Bounded opaque token buffer.
   subtype Token_Length_Type is Natural range 0 .. Max_Token_Length;
   subtype Token_Index_Type is Positive range 1 .. Max_Token_Length;
   subtype Token_Buffer is Crypto.Types.Octet_Array (Token_Index_Type);

   type Bounded_Token is record
      Data   : Token_Buffer      := [others => 0];
      Length : Token_Length_Type := 0;
   end record;

   Empty_Token : constant Bounded_Token :=
     (Data => [others => 0], Length => 0);

   function Make_Token (S : String) return Bounded_Token
     with Pre  => S'Length <= Max_Token_Length,
          Post => Make_Token'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Token'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded subject/user identifier.
   subtype Subject_Length_Type is Natural range 0 .. Max_Subject_Length;
   subtype Subject_Index_Type is Positive range 1 .. Max_Subject_Length;
   subtype Subject_Buffer is Crypto.Types.Octet_Array (Subject_Index_Type);

   type Bounded_Subject is record
      Data   : Subject_Buffer      := [others => 0];
      Length : Subject_Length_Type := 0;
   end record;

   Empty_Subject : constant Bounded_Subject :=
     (Data => [others => 0], Length => 0);

   function Is_Valid_Subject (Subj : Bounded_Subject) return Boolean is
     (Subj.Length >= 1
      and then
        (for all I in 1 .. Subj.Length =>
           Is_Visible_ASCII_No_Space (Subj.Data (I))));

   function Make_Subject (S : String) return Bounded_Subject
     with Pre  => S'Length <= Max_Subject_Length,
          Post => Make_Subject'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Subject'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded optional session metadata.
   subtype Metadata_Length_Type is Natural range 0 .. Max_Metadata_Length;
   subtype Metadata_Index_Type is Positive range 1 .. Max_Metadata_Length;
   subtype Metadata_Buffer is Crypto.Types.Octet_Array (Metadata_Index_Type);

   type Bounded_Metadata is record
      Data   : Metadata_Buffer      := [others => 0];
      Length : Metadata_Length_Type := 0;
   end record;

   Empty_Metadata : constant Bounded_Metadata :=
     (Data => [others => 0], Length => 0);

   function Is_Valid_Metadata
     (Has_Metadata : Boolean;
      Meta         : Bounded_Metadata) return Boolean
   is (if not Has_Metadata then
         Meta.Length = 0
       else
         Meta.Length >= 1
         and then
           (for all I in 1 .. Meta.Length =>
              Is_Printable_ASCII_No_CTL (Meta.Data (I))));

   function Make_Metadata (S : String) return Bounded_Metadata
     with Pre  => S'Length <= Max_Metadata_Length,
          Post => Make_Metadata'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Metadata'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded cookie name.
   subtype Cookie_Name_Length_Type is
     Natural range 0 .. Max_Cookie_Name_Length;
   subtype Cookie_Name_Index_Type is
     Positive range 1 .. Max_Cookie_Name_Length;
   subtype Cookie_Name_Buffer is
     Crypto.Types.Octet_Array (Cookie_Name_Index_Type);

   type Bounded_Cookie_Name is record
      Data   : Cookie_Name_Buffer      := [others => 0];
      Length : Cookie_Name_Length_Type := 0;
   end record;

   Empty_Cookie_Name : constant Bounded_Cookie_Name :=
     (Data => [others => 0], Length => 0);

   function Make_Cookie_Name (S : String) return Bounded_Cookie_Name
     with Pre  => S'Length <= Max_Cookie_Name_Length,
          Post => Make_Cookie_Name'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Cookie_Name'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded cookie Path attribute.
   subtype Cookie_Path_Length_Type is
     Natural range 0 .. Max_Cookie_Path_Length;
   subtype Cookie_Path_Index_Type is
     Positive range 1 .. Max_Cookie_Path_Length;
   subtype Cookie_Path_Buffer is
     Crypto.Types.Octet_Array (Cookie_Path_Index_Type);

   type Bounded_Cookie_Path is record
      Data   : Cookie_Path_Buffer      := [others => 0];
      Length : Cookie_Path_Length_Type := 0;
   end record;

   Empty_Cookie_Path : constant Bounded_Cookie_Path :=
     (Data => [others => 0], Length => 0);

   function Make_Cookie_Path (S : String) return Bounded_Cookie_Path
     with Pre  => S'Length <= Max_Cookie_Path_Length,
          Post => Make_Cookie_Path'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Cookie_Path'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded cookie Domain attribute.
   subtype Cookie_Domain_Length_Type is
     Natural range 0 .. Max_Cookie_Domain_Length;
   subtype Cookie_Domain_Index_Type is
     Positive range 1 .. Max_Cookie_Domain_Length;
   subtype Cookie_Domain_Buffer is
     Crypto.Types.Octet_Array (Cookie_Domain_Index_Type);

   type Bounded_Cookie_Domain is record
      Data   : Cookie_Domain_Buffer      := [others => 0];
      Length : Cookie_Domain_Length_Type := 0;
   end record;

   Empty_Cookie_Domain : constant Bounded_Cookie_Domain :=
     (Data => [others => 0], Length => 0);

   function Make_Cookie_Domain (S : String) return Bounded_Cookie_Domain
     with Pre  => S'Length <= Max_Cookie_Domain_Length,
          Post => Make_Cookie_Domain'Result.Length = S'Length
                  and then
                    (for all I in 1 .. S'Length =>
                       Make_Cookie_Domain'Result.Data (I) =
                         Crypto.Types.Octet
                           (Character'Pos (S (S'First + (I - 1)))));

   --  Bounded formatted Set-Cookie header value.
   subtype Set_Cookie_Length_Type is
     Natural range 0 .. Max_Set_Cookie_Length;
   subtype Set_Cookie_Index_Type is
     Positive range 1 .. Max_Set_Cookie_Length;
   subtype Set_Cookie_Buffer is
     Crypto.Types.Octet_Array (Set_Cookie_Index_Type);

   type Bounded_Set_Cookie is record
      Data   : Set_Cookie_Buffer      := [others => 0];
      Length : Set_Cookie_Length_Type := 0;
   end record;

   Empty_Set_Cookie : constant Bounded_Set_Cookie :=
     (Data => [others => 0], Length => 0);

   --  Zero-allocation octet-array bridges between crypto and http2.
   procedure Copy_Crypto_To_HTTP2
     (Src : Crypto.Types.Octet_Array;
      Dst : out HTTP2.Types.Octet_Array;
      Len : Natural)
     with Always_Terminates,
          Pre  => Len <= Src'Length and then Len <= Dst'Length,
          Post =>
            (for all I in 0 .. Len - 1 =>
               Dst (Dst'First + I) = Src (Src'First + I));

   procedure Copy_HTTP2_To_Crypto
     (Src : HTTP2.Types.Octet_Array;
      Dst : out Crypto.Types.Octet_Array;
      Len : Natural)
     with Always_Terminates,
          Pre  => Len <= Src'Length and then Len <= Dst'Length,
          Post =>
            (for all I in 0 .. Len - 1 =>
               Dst (Dst'First + I) = Src (Src'First + I));

end App_Session_Management.Types;
