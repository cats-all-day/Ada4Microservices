--  Implementation of App_Session_Management.Flow.

package body App_Session_Management.Flow
  with SPARK_Mode => On
is

   procedure Issue_Session
     (Entropy      : Entropy_Bytes;
      Subject      : Bounded_Subject;
      Has_Metadata : Boolean;
      Metadata     : Bounded_Metadata;
      Now          : Timestamp_Seconds;
      Policy       : Session_Policy;
      Cookie_Cfg   : Cookie_Config;
      Session      : out Session_Record;
      Raw_Token    : out Bounded_Token;
      Set_Cookie   : out Bounded_Set_Cookie;
      Status       : out Session_Status)
   is
      Tmp_Session : Session_Record;
      Tmp_Token   : Bounded_Token;
      Tmp_Cookie  : Bounded_Set_Cookie;
      Max_Age     : Duration_Seconds;
      C_Stat      : Session_Status;
      F_Stat      : Session_Status;
   begin
      Session    := Empty_Session;
      Raw_Token  := Empty_Token;
      Set_Cookie := Empty_Set_Cookie;

      if not Is_Valid_Cookie_Config (Cookie_Cfg) then
         Status := Status_Cookie_Invalid_Attr;
         return;
      end if;

      Create_Session
        (Entropy      => Entropy,
         Subject      => Subject,
         Has_Metadata => Has_Metadata,
         Metadata     => Metadata,
         Now          => Now,
         Policy       => Policy,
         Session      => Tmp_Session,
         Raw_Token    => Tmp_Token,
         Status       => C_Stat);
      if C_Stat /= Status_OK then
         Status := C_Stat;
         return;
      end if;

      Max_Age := Remaining_TTL (Tmp_Session, Now);
      Format_Set_Cookie (Cookie_Cfg, Tmp_Token, Max_Age, Tmp_Cookie, F_Stat);
      if F_Stat /= Status_OK then
         Status := F_Stat;
         return;
      end if;

      Session    := Tmp_Session;
      Raw_Token  := Tmp_Token;
      Set_Cookie := Tmp_Cookie;
      Status     := Status_OK;
   end Issue_Session;

   procedure Prepare_Lookup_From_Headers
     (Fields      : HTTP2.HPACK.Field_List;
      Cookie_Cfg  : Cookie_Config;
      Raw_Token   : out Bounded_Token;
      Lookup_Hash : out Token_Hash;
      Status      : out Session_Status)
   is
      Tmp_Tok  : Bounded_Token;
      Tmp_Hash : Token_Hash;
      P_Stat   : Session_Status;
      H_Stat   : Session_Status;
   begin
      Raw_Token   := Empty_Token;
      Lookup_Hash := Zero_Hash;

      Extract_Session_Cookie_From_Headers
        (Fields, Cookie_Cfg.Name, Tmp_Tok, P_Stat);
      if P_Stat /= Status_OK then
         Status := P_Stat;
         return;
      end if;

      Hash_Token (Tmp_Tok, Tmp_Hash, H_Stat);
      if H_Stat /= Status_OK then
         Status := H_Stat;
         return;
      end if;

      Raw_Token   := Tmp_Tok;
      Lookup_Hash := Tmp_Hash;
      Status      := Status_OK;
   end Prepare_Lookup_From_Headers;

   procedure Prepare_Lookup_From_Cookie
     (Cookie_Header : PG_Wire.Types.Octet_Array;
      Cookie_Cfg    : Cookie_Config;
      Raw_Token     : out Bounded_Token;
      Lookup_Hash   : out Token_Hash;
      Status        : out Session_Status)
   is
      Tmp_Tok  : Bounded_Token;
      Tmp_Hash : Token_Hash;
      P_Stat   : Session_Status;
      H_Stat   : Session_Status;
   begin
      Raw_Token   := Empty_Token;
      Lookup_Hash := Zero_Hash;

      Parse_Cookie_Header (Cookie_Header, Cookie_Cfg.Name, Tmp_Tok, P_Stat);
      if P_Stat /= Status_OK then
         Status := P_Stat;
         return;
      end if;

      Hash_Token (Tmp_Tok, Tmp_Hash, H_Stat);
      if H_Stat /= Status_OK then
         Status := H_Stat;
         return;
      end if;

      Raw_Token   := Tmp_Tok;
      Lookup_Hash := Tmp_Hash;
      Status      := Status_OK;
   end Prepare_Lookup_From_Cookie;

   procedure Complete_Validation
     (Stored_Session  : Session_Record;
      Raw_Token       : Bounded_Token;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Cookie_Cfg      : Cookie_Config;
      Updated_Session : out Session_Record;
      Needs_Persist   : out Boolean;
      Emit_Set_Cookie : out Boolean;
      Set_Cookie      : out Bounded_Set_Cookie;
      Status          : out Session_Status)
   is
      Tmp_Updated : Session_Record;
      Tmp_Persist : Boolean;
      Tmp_Cookie  : Bounded_Set_Cookie;
      V_Stat      : Session_Status;
      F_Stat      : Session_Status;
   begin
      Updated_Session := Stored_Session;
      Needs_Persist   := False;
      Emit_Set_Cookie := False;
      Set_Cookie      := Empty_Set_Cookie;

      Validate_Session
        (Session         => Stored_Session,
         Presented_Token => Raw_Token,
         Now             => Now,
         Policy          => Policy,
         Updated         => Tmp_Updated,
         Needs_Persist   => Tmp_Persist,
         Status          => V_Stat);
      if V_Stat /= Status_OK then
         Status := V_Stat;
         return;
      end if;

      if Tmp_Persist then
         Format_Set_Cookie
           (Config  => Cookie_Cfg,
            Token   => Raw_Token,
            Max_Age => Remaining_TTL (Tmp_Updated, Now),
            Header  => Tmp_Cookie,
            Status  => F_Stat);
         if F_Stat /= Status_OK then
            Status := F_Stat;
            return;
         end if;
         Emit_Set_Cookie := True;
         Set_Cookie      := Tmp_Cookie;
      end if;

      Updated_Session := Tmp_Updated;
      Needs_Persist   := Tmp_Persist;
      Status          := Status_OK;
   end Complete_Validation;

   procedure Logout_Session
     (Session         : Session_Record;
      Now             : Timestamp_Seconds;
      Cookie_Cfg      : Cookie_Config;
      Revoked_Session : out Session_Record;
      Clear_Cookie    : out Bounded_Set_Cookie;
      Status          : out Session_Status)
   is
      Tmp_Revoked : Session_Record;
      Tmp_Cookie  : Bounded_Set_Cookie;
      R_Stat      : Session_Status;
      F_Stat      : Session_Status;
   begin
      Revoked_Session := Session;
      Clear_Cookie    := Empty_Set_Cookie;

      Revoke_Session (Session, Now, Tmp_Revoked, R_Stat);
      if R_Stat /= Status_OK then
         Status := R_Stat;
         return;
      end if;

      Format_Expired_Set_Cookie (Cookie_Cfg, Tmp_Cookie, F_Stat);
      if F_Stat /= Status_OK then
         Status := F_Stat;
         return;
      end if;

      Revoked_Session := Tmp_Revoked;
      Clear_Cookie    := Tmp_Cookie;
      Status          := Status_OK;
   end Logout_Session;

end App_Session_Management.Flow;
