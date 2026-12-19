--  Test suite for App_Session_Management (SPARK Gold Sans-I/O session crate).

with Ada.Text_IO;                     use Ada.Text_IO;
with Interfaces;
with PG_Wire.Types;
with PG_Wire.Crypto;
with PG_Wire.Codec;
with PG_Data.Types;
with PG_Data.Schema;
with PG_Data.CRUD_SQL;
with HTTP2.Types;
with HTTP2.HPACK;
with App_Session_Management.Types;     use App_Session_Management.Types;
with App_Session_Management.Tokens;    use App_Session_Management.Tokens;
with App_Session_Management.Lifecycle; use App_Session_Management.Lifecycle;
with App_Session_Management.Cookies;   use App_Session_Management.Cookies;
with App_Session_Management.Store;     use App_Session_Management.Store;
with App_Session_Management.Flow;      use App_Session_Management.Flow;

procedure Test_App_Session_Management is
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_64;
   use type PG_Wire.Types.Octet_Array;
   use type PG_Data.Types.Data_Status;
   use type PG_Data.Types.Operation_Outcome;
   use type PG_Data.Schema.Schema_Validation_Kind;
   use type HTTP2.Types.Octet_Array;

   procedure Check (Cond : Boolean; Msg : String);
   function Set_Cookie_Equals
     (Header   : Bounded_Set_Cookie;
      Expected : String) return Boolean;
   procedure Append_Frame
     (Buf     : in out PG_Wire.Types.Octet_Array;
      Pos     : in out PG_Wire.Types.Byte_Count;
      Tag     : PG_Wire.Types.Octet;
      Payload : PG_Wire.Types.Octet_Array);
   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status);
   procedure Append_Cmd_Complete
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tag : String);
   procedure Append_Session_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count);
   procedure Append_Session_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Hash     : PG_Wire.Types.Octet_Array;
      Subject  : String;
      Created  : Interfaces.Integer_64;
      Seen     : Interfaces.Integer_64;
      Expires  : Interfaces.Integer_64;
      Abs_Exp  : Interfaces.Integer_64;
      Revoked  : Boolean;
      Rev_Null : Boolean;
      Rev_At   : Interfaces.Integer_64;
      Meta_Has : Boolean;
      Meta_Str : String);
   procedure Test_Types;
   procedure Test_Tokens;
   procedure Test_Lifecycle;
   procedure Test_Cookies;
   procedure Test_Store;
   procedure Test_Flow;

   procedure Check (Cond : Boolean; Msg : String) is
   begin
      if not Cond then
         Put_Line ("FAIL: " & Msg);
         raise Program_Error with Msg;
      end if;
   end Check;

   function Set_Cookie_Equals
     (Header   : Bounded_Set_Cookie;
      Expected : String) return Boolean
   is
   begin
      if Header.Length /= Expected'Length then
         return False;
      end if;
      for I in 1 .. Expected'Length loop
         if Header.Data (I) /=
           PG_Wire.Types.Octet
             (Character'Pos (Expected (Expected'First + (I - 1))))
         then
            return False;
         end if;
      end loop;
      return True;
   end Set_Cookie_Equals;

   procedure Append_Frame
     (Buf     : in out PG_Wire.Types.Octet_Array;
      Pos     : in out PG_Wire.Types.Byte_Count;
      Tag     : PG_Wire.Types.Octet;
      Payload : PG_Wire.Types.Octet_Array)
   is
      Off : constant PG_Wire.Types.Byte_Index := Buf'First + Pos;
   begin
      PG_Wire.Codec.Write_Typed_Header (Buf, Off, Tag, Payload'Length);
      if Payload'Length > 0 then
         Buf (Off + 5 .. Off + 4 + Payload'Length) := Payload;
      end if;
      Pos := Pos + 5 + Payload'Length;
   end Append_Frame;

   procedure Append_Ready
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tx  : PG_Wire.Types.Transaction_Status)
   is
      Pay : constant PG_Wire.Types.Octet_Array (1 .. 1) :=
        [1 => PG_Wire.Types.To_Wire (Tx)];
   begin
      Append_Frame (Buf, Pos, PG_Wire.Types.Backend_Tag_Ready_For_Query, Pay);
   end Append_Ready;

   procedure Append_Cmd_Complete
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count;
      Tag : String)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 128) := [others => 0];
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_CString
        (PG_Wire.Types.From_String (Tag), Pay, 1, Nxt, W);
      Check (PG_Wire.Types.Is_OK (W), "cmd complete tag");
      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Command_Complete,
         Pay (1 .. Nxt - 1));
   end Append_Cmd_Complete;

   procedure Append_Session_Row_Desc
     (Buf : in out PG_Wire.Types.Octet_Array;
      Pos : in out PG_Wire.Types.Byte_Count)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Nxt : PG_Wire.Types.Cursor_Index;
      W   : PG_Wire.Types.Wire_Status;
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 9);
      for I in 1 .. 9 loop
         declare
            Col : PG_Data.CRUD_SQL.Entity_Metadata renames
              Session_Table_Metadata;
            Nm  : PG_Data.Types.Bounded_Ident renames Col.Columns (I).Name;
         begin
            PG_Wire.Codec.Encode_CString
              (Nm.Data (1 .. Nm.Length), Pay, P, Nxt, W);
            Check (PG_Wire.Types.Is_OK (W), "row desc name");
            P := Nxt;
            PG_Wire.Codec.Encode_UInt32 (Pay, P, 0);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 4, Interfaces.Integer_16 (I));
            PG_Wire.Codec.Encode_UInt32
              (Pay, P + 6, Col.Columns (I).Expected_OID);
            PG_Wire.Codec.Encode_Int16 (Pay, P + 10, 4);
            PG_Wire.Codec.Encode_Int32 (Pay, P + 12, -1);
            PG_Wire.Codec.Encode_Int16
              (Pay, P + 16,
               PG_Wire.Types.To_Wire (PG_Wire.Types.Format_Binary));
            P := P + 18;
         end;
      end loop;
      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Row_Description,
         Pay (1 .. P - 1));
   end Append_Session_Row_Desc;

   procedure Append_Session_Data_Row
     (Buf      : in out PG_Wire.Types.Octet_Array;
      Pos      : in out PG_Wire.Types.Byte_Count;
      Hash     : PG_Wire.Types.Octet_Array;
      Subject  : String;
      Created  : Interfaces.Integer_64;
      Seen     : Interfaces.Integer_64;
      Expires  : Interfaces.Integer_64;
      Abs_Exp  : Interfaces.Integer_64;
      Revoked  : Boolean;
      Rev_Null : Boolean;
      Rev_At   : Interfaces.Integer_64;
      Meta_Has : Boolean;
      Meta_Str : String)
   is
      Pay : PG_Wire.Types.Octet_Array (1 .. 1024) := [others => 0];
      P   : PG_Wire.Types.Cursor_Index := 3;
      Sub : constant PG_Wire.Types.Octet_Array :=
        PG_Wire.Types.From_String (Subject);
   begin
      PG_Wire.Codec.Encode_Int16 (Pay, 1, 9);

      --  1: token_hash
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Hash'Length));
      P := P + 4;
      if Hash'Length > 0 then
         Pay (P .. P + Hash'Length - 1) := Hash;
         P := P + Hash'Length;
      end if;

      --  2: subject
      PG_Wire.Codec.Encode_Int32 (Pay, P, Interfaces.Integer_32 (Sub'Length));
      P := P + 4;
      if Sub'Length > 0 then
         Pay (P .. P + Sub'Length - 1) := Sub;
         P := P + Sub'Length;
      end if;

      --  3..6: timestamps
      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Created);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Seen);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Expires);
      P := P + 12;

      PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
      PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Abs_Exp);
      P := P + 12;

      --  7: revoked
      PG_Wire.Codec.Encode_Int32 (Pay, P, 1);
      Pay (P + 4) := (if Revoked then 1 else 0);
      P := P + 5;

      --  8: revoked_at
      if Rev_Null then
         PG_Wire.Codec.Encode_Int32 (Pay, P, -1);
         P := P + 4;
      else
         PG_Wire.Codec.Encode_Int32 (Pay, P, 8);
         PG_Wire.Codec.Encode_Int64 (Pay, P + 4, Rev_At);
         P := P + 12;
      end if;

      --  9: metadata
      if not Meta_Has then
         PG_Wire.Codec.Encode_Int32 (Pay, P, -1);
         P := P + 4;
      else
         declare
            M : constant PG_Wire.Types.Octet_Array :=
              PG_Wire.Types.From_String (Meta_Str);
         begin
            PG_Wire.Codec.Encode_Int32
              (Pay, P, Interfaces.Integer_32 (M'Length));
            P := P + 4;
            if M'Length > 0 then
               Pay (P .. P + M'Length - 1) := M;
               P := P + M'Length;
            end if;
         end;
      end if;

      Append_Frame
        (Buf, Pos, PG_Wire.Types.Backend_Tag_Data_Row, Pay (1 .. P - 1));
   end Append_Session_Data_Row;

   procedure Test_Types is
      R      : Timestamp_Seconds;
      S      : Session_Status;
      Subj   : Bounded_Subject;
      Meta   : Bounded_Metadata;
      PG_Buf : constant PG_Wire.Types.Octet_Array (1 .. 4) := [1, 2, 3, 4];
      H2_Buf : HTTP2.Types.Octet_Array (1 .. 4);
      Back   : PG_Wire.Types.Octet_Array (1 .. 4);
   begin
      Checked_Add_Seconds (1000, 3600, R, S);
      Check (S = Status_OK and then R = 4600, "Checked_Add_Seconds normal");

      Checked_Add_Seconds (Timestamp_Seconds'Last, 0, R, S);
      Check (S = Status_OK and then R = Timestamp_Seconds'Last,
             "Checked_Add_Seconds max + 0");

      Checked_Add_Seconds (Timestamp_Seconds'Last, 1, R, S);
      Check (S = Status_Timestamp_Overflow and then R = 0,
             "Checked_Add_Seconds overflow by 1");

      Checked_Add_Seconds (100, Timestamp_Seconds'Last - 99, R, S);
      Check (S = Status_Timestamp_Overflow and then R = 0,
             "Checked_Add_Seconds overflow general");

      Checked_Add_Seconds (100, Timestamp_Seconds'Last - 100, R, S);
      Check (S = Status_OK and then R = Timestamp_Seconds'Last,
             "Checked_Add_Seconds exact boundary");

      Subj := Make_Subject ("user-12345");
      Check (Is_Valid_Subject (Subj), "valid subject");
      Subj := Make_Subject ("bad user");
      Check (not Is_Valid_Subject (Subj), "subject rejects space");
      Subj := Make_Subject ("");
      Check (not Is_Valid_Subject (Subj), "subject rejects empty");
      Subj := Make_Subject ("bad" & Character'Val (10));
      Check (not Is_Valid_Subject (Subj), "subject rejects LF");

      Meta := Empty_Metadata;
      Check (Is_Valid_Metadata (False, Meta), "absent empty metadata valid");
      Check (not Is_Valid_Metadata (True, Meta),
             "present empty metadata invalid");
      Meta := Make_Metadata ("role=admin; ip=127.0.0.1");
      Check (Is_Valid_Metadata (True, Meta), "valid metadata");
      Check (not Is_Valid_Metadata (False, Meta),
             "absent non-empty metadata invalid");
      Meta := Make_Metadata ("bad" & Character'Val (0));
      Check (not Is_Valid_Metadata (True, Meta), "metadata rejects NUL");

      Copy_PG_To_HTTP2 (PG_Buf, H2_Buf, 4);
      Check (H2_Buf (1) = 1 and then H2_Buf (4) = 4, "PG->HTTP2 copy");
      Copy_HTTP2_To_PG (H2_Buf, Back, 4);
      Check (Back = PG_Buf, "HTTP2->PG copy");

      Put_Line ("PASS: Test_Types");
   end Test_Types;

   procedure Test_Tokens is
      Zero_Ent : constant Entropy_Bytes := [others => 0];
      Ent1     : Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I - 1)];
      Ent2     : Entropy_Bytes := Ent1;
      Ent_FF   : constant Entropy_Bytes := [others => 16#FF#];
      Tok1     : Bounded_Token;
      Tok2     : Bounded_Token;
      Tok_FF   : Bounded_Token;
      H1       : Token_Hash;
      H2       : Token_Hash;
      H_FF     : Token_Hash;
      H_Check  : Token_Hash;
      Hex      : Token_Hash_Hex;
      S        : Session_Status;
      Bad_Tok  : Bounded_Token;
      Exp_Seq  : constant String :=
        "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
      Exp_FF   : constant String :=
        "__________________________________________8";
   begin
      Derive_Token (Zero_Ent, Tok1, H1, S);
      Check (S = Status_Invalid_Argument and then Tok1.Length = 0
             and then H1 = Zero_Hash,
             "reject all-zero entropy");

      Derive_Token (Ent1, Tok1, H1, S);
      Check (S = Status_OK and then Tok1.Length = 43
             and then Is_Valid_Token (Tok1),
             "derive token 1");
      Check (Tok1 = Make_Token (Exp_Seq),
             "RFC 4648 Base64URL vector 00..1F");
      Check (H1 = PG_Wire.Crypto.SHA256 (Tok1.Data (1 .. Tok1.Length)),
             "hash matches raw SHA256");

      Derive_Token (Ent_FF, Tok_FF, H_FF, S);
      Check (S = Status_OK and then Tok_FF = Make_Token (Exp_FF),
             "RFC 4648 Base64URL vector all-FF");

      Ent2 (32) := Ent2 (32) xor 1;
      Derive_Token (Ent2, Tok2, H2, S);
      Check (S = Status_OK and then Tok1 /= Tok2
             and then not Hashes_Equal (H1, H2),
             "1-bit entropy flip changes token and hash");

      Hash_Token (Tok1, H_Check, S);
      Check (S = Status_OK and then Hashes_Equal (H_Check, H1),
             "Hash_Token matches Derive_Token");

      Check (Verify_Token_Hash (Tok1, H1), "Verify_Token_Hash positive");
      Check (not Verify_Token_Hash (Tok2, H1),
             "Verify_Token_Hash wrong token");

      H_Check := H1;
      H_Check (16) := H_Check (16) xor 16#01#;
      Check (not Hashes_Equal (H1, H_Check), "Hashes_Equal 1-bit flip");
      Check (not Verify_Token_Hash (Tok1, H_Check),
             "Verify_Token_Hash 1-bit hash flip");

      Bad_Tok := Make_Token (Exp_Seq (1 .. 42) & "=");
      Check (not Is_Valid_Token (Bad_Tok), "reject '=' padding");
      Check (not Verify_Token_Hash (Bad_Tok, H1), "verify rejects bad syntax");
      Hash_Token (Bad_Tok, H_Check, S);
      Check (S = Status_Invalid_Token and then H_Check = Zero_Hash,
             "Hash_Token rejects bad syntax");

      Bad_Tok := Make_Token (Exp_Seq (1 .. 42) & "+");
      Check (not Is_Valid_Token (Bad_Tok), "reject non-URL '+'");
      Bad_Tok := Make_Token (Exp_Seq (1 .. 42) & "/");
      Check (not Is_Valid_Token (Bad_Tok), "reject non-URL '/'");
      Bad_Tok := Make_Token (Exp_Seq (1 .. 42));
      Check (not Is_Valid_Token (Bad_Tok), "reject short token");

      Hash_To_Hex (H1, Hex);
      for I in Hex'Range loop
         Check ((Hex (I) >= Character'Pos ('0')
                 and then Hex (I) <= Character'Pos ('9'))
                or else (Hex (I) >= Character'Pos ('a')
                         and then Hex (I) <= Character'Pos ('f')),
                "hex lowercase digit");
      end loop;

      Zeroize_Token (Tok1);
      Check (Tok1.Length = 0
             and then (for all I in Tok1.Data'Range => Tok1.Data (I) = 0),
             "Zeroize_Token");
      Zeroize_Entropy (Ent1);
      Check (Is_All_Zero_Entropy (Ent1), "Zeroize_Entropy");

      Put_Line ("PASS: Test_Tokens");
   end Test_Tokens;

   procedure Test_Lifecycle is
      Ent1     : constant Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I)];
      Ent2     : constant Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I + 50)];
      Subj     : constant Bounded_Subject := Make_Subject ("acct-42");
      Meta     : constant Bounded_Metadata := Make_Metadata ("tier=pro");
      Policy   : constant Session_Policy := Default_Sliding_Policy;
      Fixed    : constant Session_Policy := Default_Fixed_Policy;
      Bad_Pol  : constant Session_Policy :=
        (Absolute_TTL_Seconds      => 60,
         Idle_TTL_Seconds          => 120,
         Sliding_Enabled           => True,
         Renewal_Threshold_Seconds => 10);
      T0       : constant Timestamp_Seconds := 1_700_000_000;
      Sess     : Session_Record;
      Upd      : Session_Record;
      Rev      : Session_Record;
      New_Sess : Session_Record;
      Tok1     : Bounded_Token;
      Tok2     : Bounded_Token;
      Wrong_T  : Bounded_Token;
      Persist  : Boolean;
      S        : Session_Status;
   begin
      --  Invalid policy rejected.
      Create_Session
        (Ent1, Subj, True, Meta, T0, Bad_Pol, Sess, Tok1, S);
      Check (S = Status_Invalid_Policy, "reject Idle > Absolute policy");

      --  Timestamp overflow at Int64'Last rejected.
      Create_Session
        (Ent1, Subj, False, Empty_Metadata, Timestamp_Seconds'Last - 10,
         Fixed, Sess, Tok1, S);
      Check (S = Status_Timestamp_Overflow, "create overflow rejected");

      --  Create sliding session (abs=86400, idle=1800, threshold=300).
      Create_Session
        (Ent1, Subj, True, Meta, T0, Policy, Sess, Tok1, S);
      Check (S = Status_OK and then Session_Invariant (Sess),
             "create sliding session");
      Check (Sess.Expires_At = T0 + 1800
             and then Sess.Absolute_Expires_At = T0 + 86400,
             "initial sliding TTLs");
      Check (Remaining_TTL (Sess, T0) = 1800, "initial remaining TTL");

      --  Before renewal threshold: valid, no persist.
      Validate_Session (Sess, Tok1, T0 + 299, Policy, Upd, Persist, S);
      Check (S = Status_OK and then not Persist
             and then Upd.Last_Seen_At = T0
             and then Upd.Expires_At = T0 + 1800,
             "below renewal threshold no persist");

      --  At renewal threshold: valid, persists and extends.
      Validate_Session (Sess, Tok1, T0 + 300, Policy, Upd, Persist, S);
      Check (S = Status_OK and then Persist
             and then Upd.Last_Seen_At = T0 + 300
             and then Upd.Expires_At = T0 + 2100,
             "at renewal threshold slides expiry");

      --  Clock between Created_At and Last_Seen_At: does not regress.
      Validate_Session (Upd, Tok1, T0 + 100, Policy, Sess, Persist, S);
      Check (S = Status_OK and then not Persist
             and then Sess.Last_Seen_At = T0 + 300,
             "no Last_Seen_At regression");

      --  Clock before Created_At: Status_Clock_Skew.
      Validate_Session (Upd, Tok1, T0 - 1, Policy, Sess, Persist, S);
      Check (S = Status_Clock_Skew and then not Persist,
             "clock skew before Created_At");

      --  Sliding capped by Absolute_Expires_At.
      Upd.Last_Seen_At := T0 + 85_000;
      Upd.Expires_At   := T0 + 86_000;
      Validate_Session (Upd, Tok1, T0 + 85_500, Policy, Sess, Persist, S);
      Check (S = Status_OK and then Persist
             and then Sess.Expires_At = T0 + 86_400,
             "sliding capped at absolute expiry");

      --  Exact expiry boundary rejected.
      Validate_Session (Sess, Tok1, T0 + 86_400, Policy, Upd, Persist, S);
      Check (S = Status_Session_Expired
             and then Remaining_TTL (Sess, T0 + 86_400) = 0,
             "exact expiry rejected");

      --  Wrong token rejected with Status_Token_Mismatch.
      Create_Session (Ent2, Subj, False, Empty_Metadata, T0, Policy,
                      New_Sess, Wrong_T, S);
      Check (S = Status_OK, "create second token");
      Validate_Session (Sess, Wrong_T, T0 + 100, Policy, Upd, Persist, S);
      Check (S = Status_Token_Mismatch, "wrong token rejected");

      --  Revoke & idempotency.
      Create_Session (Ent1, Subj, True, Meta, T0, Policy, Sess, Tok1, S);
      Check (S = Status_OK, "recreate session for revoke");
      Revoke_Session (Sess, T0 - 5, Rev, S);
      Check (S = Status_Clock_Skew, "revoke rejects clock skew");

      Revoke_Session (Sess, T0 + 50, Rev, S);
      Check (S = Status_OK and then Rev.Revoked
             and then Rev.Revoked_At = T0 + 50,
             "revoke succeeds");
      Check (Remaining_TTL (Rev, T0 + 50) = 0, "revoked remaining TTL = 0");

      Revoke_Session (Rev, T0 + 99, Upd, S);
      Check (S = Status_OK and then Upd.Revoked
             and then Upd.Revoked_At = T0 + 50,
             "revoke is idempotent");

      Validate_Session (Rev, Tok1, T0 + 60, Policy, Upd, Persist, S);
      Check (S = Status_Session_Revoked, "revoked session rejected");

      --  Rotate session atomically.
      Rotate_Session (Sess, Tok1, Ent2, T0 + 120, Policy, Rev, New_Sess,
                      Tok2, S);
      Check (S = Status_OK and then Rev.Revoked
             and then not New_Sess.Revoked
             and then New_Sess.Subject = Subj
             and then New_Sess.Has_Metadata
             and then New_Sess.Metadata = Meta
             and then Verify_Token_Hash (Tok2, New_Sess.Token_Hash)
             and then not Verify_Token_Hash (Tok1, New_Sess.Token_Hash),
             "rotate session");

      Put_Line ("PASS: Test_Lifecycle");
   end Test_Lifecycle;

   procedure Test_Cookies is
      Cfg      : constant Cookie_Config := Default_Cookie_Config;
      Host_Cfg : constant Cookie_Config := Strict_Host_Cookie_Config;
      Bad_Cfg  : Cookie_Config;
      Tok      : Bounded_Token;
      Header   : Bounded_Set_Cookie;
      S        : Session_Status;
      Fields   : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Raw_Tok  : constant String :=
        "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
      Exp_Set  : constant String :=
        "session=" & Raw_Tok & "; Max-Age=1800; Path=/; Secure; HttpOnly; " &
        "SameSite=Lax";
      Exp_Clr  : constant String :=
        "session=; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; " &
        "Path=/; Secure; HttpOnly; SameSite=Lax";
   begin
      Check (Is_Valid_Cookie_Config (Cfg), "default config valid");
      Check (Is_Valid_Cookie_Config (Host_Cfg), "__Host- config valid");

      --  __Host- with Domain invalid.
      Bad_Cfg := Host_Cfg;
      Bad_Cfg.Has_Domain := True;
      Bad_Cfg.Domain := Make_Cookie_Domain ("example.com");
      Check (not Is_Valid_Cookie_Config (Bad_Cfg), "__Host- rejects Domain");

      --  __Host- with non-root Path invalid.
      Bad_Cfg := Host_Cfg;
      Bad_Cfg.Path := Make_Cookie_Path ("/api");
      Check (not Is_Valid_Cookie_Config (Bad_Cfg), "__Host- rejects /api");

      --  SameSite=None without Secure invalid.
      Bad_Cfg := Cfg;
      Bad_Cfg.Same_Site := SameSite_None;
      Bad_Cfg.Secure := False;
      Check (not Is_Valid_Cookie_Config (Bad_Cfg),
             "SameSite=None requires Secure");

      --  __Secure- without Secure invalid.
      Bad_Cfg := Cfg;
      Bad_Cfg.Name := Make_Cookie_Name ("__Secure-sid");
      Bad_Cfg.Secure := False;
      Check (not Is_Valid_Cookie_Config (Bad_Cfg),
             "__Secure- requires Secure");

      --  Parse valid single and multi-cookie headers.
      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("theme=dark; session=" & Raw_Tok &
                                    "; lang=en"),
         Cfg.Name, Tok, S);
      Check (S = Status_OK and then Tok = Make_Token (Raw_Tok),
             "parse multi-cookie header");

      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("other=1; foo=bar"),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Not_Found and then Tok.Length = 0,
             "target cookie absent");

      --  Reject empty header.
      declare
         Empty_Hdr : constant PG_Wire.Types.Octet_Array (1 .. 0) := [];
      begin
         Parse_Cookie_Header (Empty_Hdr, Cfg.Name, Tok, S);
         Check (S = Status_Cookie_Not_Found, "empty header not found");
      end;

      --  Reject duplicates in same header.
      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session=abc; session=def"),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Duplicate, "duplicate cookie rejected");

      --  Reject trailing malformation even after valid match.
      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session=" & Raw_Tok & "; broken"),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "trailing malformation rejected");

      --  Reject leading/empty/trailing semicolons and empty target value.
      Parse_Cookie_Header
        (PG_Wire.Types.From_String (";session=" & Raw_Tok), Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "leading ';' rejected");

      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session=" & Raw_Tok & ";;a=b"),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "empty segment ';;' rejected");

      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session="), Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "empty target value rejected");

      --  Reject CTL / CRLF / NUL injection.
      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session=" & Raw_Tok &
                                    Character'Val (13) & Character'Val (10)),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "CRLF injection rejected");

      Parse_Cookie_Header
        (PG_Wire.Types.From_String ("session=" & Raw_Tok & Character'Val (0)),
         Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Malformed, "NUL injection rejected");

      --  Reject oversized header and oversized value.
      declare
         Big_Hdr : constant PG_Wire.Types.Octet_Array
           (1 .. Max_Cookie_Header_Length + 1) :=
             [others => Character'Pos ('a')];
         Big_Val : constant String (1 .. Max_Token_Length + 1) :=
           [others => 'A'];
      begin
         Parse_Cookie_Header (Big_Hdr, Cfg.Name, Tok, S);
         Check (S = Status_Cookie_Too_Long, "oversized header rejected");

         Parse_Cookie_Header
           (PG_Wire.Types.From_String ("session=" & Big_Val),
            Cfg.Name, Tok, S);
         Check (S = Status_Cookie_Too_Long, "oversized value rejected");
      end;

      --  Format Set-Cookie and expired Set-Cookie.
      Format_Set_Cookie (Cfg, Make_Token (Raw_Tok), 1800, Header, S);
      Check (S = Status_OK and then Set_Cookie_Equals (Header, Exp_Set),
             "Format_Set_Cookie exact output");

      Format_Expired_Set_Cookie (Cfg, Header, S);
      Check (S = Status_OK and then Set_Cookie_Equals (Header, Exp_Clr),
             "Format_Expired_Set_Cookie exact output");

      --  Reject unsafe token in Format_Set_Cookie.
      Format_Set_Cookie
        (Cfg, Make_Token ("abc;evil=1"), 1800, Header, S);
      Check (S = Status_Invalid_Token and then Header.Length = 0,
             "Format_Set_Cookie rejects ';' in token");

      --  Round-trip through HTTP/2 Field_List and cross-header duplicate.
      Format_Set_Cookie (Cfg, Make_Token (Raw_Tok), 1800, Header, S);
      Check (S = Status_OK, "reformat valid Set-Cookie");
      Append_Set_Cookie_Header (Fields, Header);
      Check (Fields.Count = 1, "Append_Set_Cookie_Header count");

      Fields := HTTP2.HPACK.Empty_Field_List;
      Fields.Items (1) :=
        HTTP2.HPACK.Make_Field_From_String ("cookie", "a=1");
      Fields.Items (2) :=
        HTTP2.HPACK.Make_Field_From_String ("cookie", "session=" & Raw_Tok);
      Fields.Count := 2;
      Extract_Session_Cookie_From_Headers (Fields, Cfg.Name, Tok, S);
      Check (S = Status_OK and then Tok = Make_Token (Raw_Tok),
             "Extract_Session_Cookie_From_Headers multi-header");

      Fields.Items (3) :=
        HTTP2.HPACK.Make_Field_From_String ("cookie", "session=" & Raw_Tok);
      Fields.Count := 3;
      Extract_Session_Cookie_From_Headers (Fields, Cfg.Name, Tok, S);
      Check (S = Status_Cookie_Duplicate,
             "cross-header duplicate cookie rejected");

      Put_Line ("PASS: Test_Cookies");
   end Test_Cookies;

   procedure Test_Store is
      Us       : Interfaces.Integer_64;
      Sec      : Timestamp_Seconds;
      S        : Session_Status;
      Ent      : constant Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I + 7)];
      Subj     : constant Bounded_Subject := Make_Subject ("user-99");
      Meta     : constant Bounded_Metadata := Make_Metadata ("org=acme");
      T0       : constant Timestamp_Seconds := 1_700_000_000;
      Sess     : Session_Record;
      Tok      : Bounded_Token;
      Out_Buf  : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      Last     : PG_Wire.Types.Byte_Count;
      DS       : PG_Data.Types.Data_Status;
      Resp     : PG_Wire.Types.Octet_Array (1 .. 2048) := [others => 0];
      R_Pos    : PG_Wire.Types.Byte_Count := 0;
      Consumed : PG_Wire.Types.Byte_Count;
      E_Res    : PG_Session_Repository.Entity_Result;
      D_Res    : PG_Session_Repository.Delete_Result;
      Sch_Res  : PG_Data.Schema.Schema_Validation_Result;
      C_Us     : Interfaces.Integer_64;
      E_Us     : Interfaces.Integer_64;
      A_Us     : Interfaces.Integer_64;
   begin
      --  Timestamp conversion boundaries and round-trip.
      Unix_Seconds_To_PG_Micros (0, Us, S);
      Check (S = Status_OK and then Us = Min_PG_Micros, "epoch 0 -> PG");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = 0, "epoch 0 round-trip");

      Unix_Seconds_To_PG_Micros (PG_Epoch_Offset_Seconds, Us, S);
      Check (S = Status_OK and then Us = 0, "PG epoch -> 0");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = PG_Epoch_Offset_Seconds,
             "PG epoch round-trip");

      Unix_Seconds_To_PG_Micros (Max_PG_Unix_Seconds, Us, S);
      Check (S = Status_OK and then Us = Max_PG_Micros, "max PG -> micros");
      PG_Micros_To_Unix_Seconds (Us, Sec, S);
      Check (S = Status_OK and then Sec = Max_PG_Unix_Seconds,
             "max PG round-trip");

      Unix_Seconds_To_PG_Micros (Max_PG_Unix_Seconds + 1, Us, S);
      Check (S = Status_Timestamp_Overflow, "post-9999 rejected");

      PG_Micros_To_Unix_Seconds (Min_PG_Micros - 1, Sec, S);
      Check (S = Status_Timestamp_Overflow, "pre-1970 rejected");

      PG_Micros_To_Unix_Seconds (123, Sec, S);
      Check (S = Status_Invalid_Argument, "sub-second micros rejected");

      Check (PG_Data.CRUD_SQL.Is_Valid_Entity_Metadata
               (Session_Table_Metadata),
             "Session_Table_Metadata valid");

      Create_Session
        (Ent, Subj, True, Meta, T0, Default_Sliding_Policy, Sess, Tok, S);
      Check (S = Status_OK, "create session for store");

      --  Encode all repository queries cleanly.
      PG_Session_Repository.Encode_Validate_Schema (Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Validate_Schema");
      PG_Session_Repository.Encode_Insert (Sess, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Insert");
      PG_Session_Repository.Encode_Find_By_Id
        (Sess.Token_Hash, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Find_By_Id");
      PG_Session_Repository.Encode_Update
        (Sess.Token_Hash, Sess, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 41,
             "Encode_Update");
      PG_Session_Repository.Encode_Delete (Sess.Token_Hash, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete");
      Encode_Delete_Expired_Query (T0, Out_Buf, Last, DS);
      Check (DS = PG_Data.Types.Data_OK and then Last >= 34,
             "Encode_Delete_Expired_Query");

      --  Decode valid session row (non-null metadata, null revoked_at).
      Unix_Seconds_To_PG_Micros (T0, C_Us, S);
      Check (S = Status_OK, "C_Us");
      Unix_Seconds_To_PG_Micros (T0 + 1800, E_Us, S);
      Check (S = Status_OK, "E_Us");
      Unix_Seconds_To_PG_Micros (T0 + 86_400, A_Us, S);
      Check (S = Status_OK, "A_Us");

      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash, "user-99", C_Us, C_Us, E_Us, A_Us,
         False, True, 0, True, "org=acme");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_OK
             and then Session_Invariant (E_Res.Entity)
             and then E_Res.Entity = Sess,
             "Decode_Find_By_Id_Response round-trip");

      --  Decode corrupted row: bad hash length (31 bytes).
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash (1 .. 31), "user-99", C_Us, C_Us,
         E_Us, A_Us, False, True, 0, False, "");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject 31-byte token_hash from DB");

      --  Decode corrupted row: revoked=False with non-null revoked_at.
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Session_Data_Row
        (Resp, R_Pos, Sess.Token_Hash, "user-99", C_Us, C_Us,
         E_Us, A_Us, False, False, C_Us, False, "");
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);

      PG_Session_Repository.Decode_Find_By_Id_Response
        (Resp (1 .. R_Pos), E_Res, Consumed);
      Check (E_Res.Outcome = PG_Data.Types.Outcome_Decode_Error,
             "reject unrevoked row with revoked_at");

      --  Decode Delete response.
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Cmd_Complete (Resp, R_Pos, "DELETE 1");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);
      PG_Session_Repository.Decode_Delete_Response
        (Resp (1 .. R_Pos), D_Res, Consumed);
      Check (D_Res.Outcome = PG_Data.Types.Outcome_OK
             and then D_Res.Deleted_Count = 1,
             "Decode_Delete_Response");

      --  Outcome mapper sanity check (also keep Sch_Res exercised).
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_OK) = Status_OK,
             "Map_PG_Outcome OK");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Not_Found) =
               Status_Cookie_Not_Found,
             "Map_PG_Outcome Not_Found");
      Check (Map_PG_Outcome (PG_Data.Types.Outcome_Protocol_Error) =
               Status_Store_Error,
             "Map_PG_Outcome Error");
      --  Decode schema validation response (0 rows -> Schema_Missing_Table).
      R_Pos := 0;
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Parse_Complete, []);
      Append_Frame (Resp, R_Pos, PG_Wire.Types.Backend_Tag_Bind_Complete, []);
      Append_Session_Row_Desc (Resp, R_Pos);
      Append_Cmd_Complete (Resp, R_Pos, "SELECT 0");
      Append_Ready (Resp, R_Pos, PG_Wire.Types.Tx_Idle);
      PG_Session_Repository.Decode_Validate_Schema_Response
        (Resp (1 .. R_Pos), Sch_Res, Consumed);
      Check (Sch_Res.Has_Ready
             and then Sch_Res.Kind = PG_Data.Schema.Schema_Missing_Table,
             "Decode_Validate_Schema_Response missing table");

      Put_Line ("PASS: Test_Store");
   end Test_Store;

   procedure Test_Flow is
      Ent       : constant Entropy_Bytes := [for I in 1 .. 32 =>
        PG_Wire.Types.Octet (I * 3)];
      Subj      : constant Bounded_Subject := Make_Subject ("alice");
      Policy    : constant Session_Policy := Default_Sliding_Policy;
      Cfg       : constant Cookie_Config := Strict_Host_Cookie_Config;
      T0        : constant Timestamp_Seconds := 1_750_000_000;
      Sess      : Session_Record;
      Upd       : Session_Record;
      Rev       : Session_Record;
      Tok       : Bounded_Token;
      Parsed_T  : Bounded_Token;
      Hash      : Token_Hash;
      Set_Hdr   : Bounded_Set_Cookie;
      Clr_Hdr   : Bounded_Set_Cookie;
      Resp_Hdrs : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Req_Hdrs  : HTTP2.HPACK.Field_List := HTTP2.HPACK.Empty_Field_List;
      Persist   : Boolean;
      Emit_Set  : Boolean;
      S         : Session_Status;
      Cookie_V  : String (1 .. 14 + 1 + Token_Text_Length);
   begin
      --  1. Issue session and attach Set-Cookie header.
      Issue_Session
        (Ent, Subj, False, Empty_Metadata, T0, Policy, Cfg,
         Sess, Tok, Set_Hdr, S);
      Check (S = Status_OK and then Set_Hdr.Length > 0, "Issue_Session");
      Append_Set_Cookie_Header (Resp_Hdrs, Set_Hdr);
      Check (Resp_Hdrs.Count = 1, "response Set-Cookie appended");

      --  2. Client echoes cookie in HTTP/2 request header.
      Cookie_V (1 .. 15) := "__Host-session=";
      for I in 1 .. Token_Text_Length loop
         Cookie_V (15 + I) := Character'Val (Tok.Data (I));
      end loop;
      Req_Hdrs.Items (1) :=
        HTTP2.HPACK.Make_Field_From_String ("cookie", Cookie_V);
      Req_Hdrs.Count := 1;

      Prepare_Lookup_From_Headers (Req_Hdrs, Cfg, Parsed_T, Hash, S);
      Check (S = Status_OK and then Parsed_T = Tok
             and then Hashes_Equal (Hash, Sess.Token_Hash),
             "Prepare_Lookup_From_Headers");

      --  3. Validate after sliding renewal threshold -> persists & re-emits.
      Complete_Validation
        (Sess, Parsed_T, T0 + 400, Policy, Cfg,
         Upd, Persist, Emit_Set, Set_Hdr, S);
      Check (S = Status_OK and then Persist and then Emit_Set
             and then Upd.Expires_At = T0 + 2200,
             "Complete_Validation sliding renewal");

      --  4. Logout revokes session and emits expired Set-Cookie.
      Logout_Session (Upd, T0 + 500, Cfg, Rev, Clr_Hdr, S);
      Check (S = Status_OK and then Rev.Revoked and then Clr_Hdr.Length > 0,
             "Logout_Session");

      --  5. Subsequent validation of revoked session is rejected.
      Complete_Validation
        (Rev, Parsed_T, T0 + 510, Policy, Cfg,
         Upd, Persist, Emit_Set, Set_Hdr, S);
      Check (S = Status_Session_Revoked
             and then not Persist and then not Emit_Set,
             "revoked session rejected in Flow");

      Put_Line ("PASS: Test_Flow");
   end Test_Flow;

begin
   Test_Types;
   Test_Tokens;
   Test_Lifecycle;
   Test_Cookies;
   Test_Store;
   Test_Flow;
   Put_Line ("ALL TESTS PASSED");
end Test_App_Session_Management;
