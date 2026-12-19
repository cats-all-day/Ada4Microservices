--  Implementation of One_Time_Code.Handoff.

package body One_Time_Code.Handoff
  with SPARK_Mode => On
is

   procedure Verify_For_Handoff
     (Challenge         : Challenge_Record;
      Presented_Secret  : in out Bounded_Secret;
      Now               : Timestamp_Seconds;
      Updated_Challenge : out Challenge_Record;
      Needs_Persist     : out Boolean;
      Handoff           : out Session_Handoff;
      Status            : out OTP_Status)
   is
   begin
      Handoff := Empty_Handoff;
      Verify_Challenge_And_Zeroize
        (Challenge        => Challenge,
         Presented_Secret => Presented_Secret,
         Now              => Now,
         Updated          => Updated_Challenge,
         Needs_Persist    => Needs_Persist,
         Status           => Status);

      if Status = Status_OK then
         Handoff :=
           (Ready       => True,
            Subject     => Challenge.Subject,
            Verified_At => Now,
            Id          => Challenge.Id,
            Kind        => Challenge.Kind);
      end if;
   end Verify_For_Handoff;

   procedure Issue_Session_From_Handoff
     (Handoff           : Session_Handoff;
      Session_Entropy   : App_Session_Management.Tokens.Entropy_Bytes;
      Has_Metadata      : Boolean;
      Metadata          : Bounded_Metadata;
      Policy            : App_Session_Management.Lifecycle.Session_Policy;
      Cookie_Cfg        : App_Session_Management.Cookies.Cookie_Config;
      Session           : out App_Session_Management.Lifecycle.Session_Record;
      Raw_Session_Token : out App_Session_Management.Types.Bounded_Token;
      Set_Cookie        : out App_Session_Management.Types.Bounded_Set_Cookie;
      Session_Status    : out App_Session_Management.Types.Session_Status;
      Status            : out OTP_Status)
   is
      Tmp_Session : App_Session_Management.Lifecycle.Session_Record;
      Tmp_Token   : App_Session_Management.Types.Bounded_Token;
      Tmp_Cookie  : App_Session_Management.Types.Bounded_Set_Cookie;
      Max_Age     : Duration_Seconds;
      C_Stat      : App_Session_Management.Types.Session_Status;
      F_Stat      : App_Session_Management.Types.Session_Status;
   begin
      Session           := App_Session_Management.Lifecycle.Empty_Session;
      Raw_Session_Token := App_Session_Management.Types.Empty_Token;
      Set_Cookie        := App_Session_Management.Types.Empty_Set_Cookie;

      if not Is_Valid_Handoff (Handoff) then
         Session_Status :=
           App_Session_Management.Types.Status_Invalid_Argument;
         Status         := Status_Invalid_Argument;
         return;
      end if;

      if not App_Session_Management.Cookies.Is_Valid_Cookie_Config
               (Cookie_Cfg)
      then
         Session_Status :=
           App_Session_Management.Types.Status_Cookie_Invalid_Attr;
         Status         := Status_Session_Error;
         return;
      end if;

      App_Session_Management.Lifecycle.Create_Session
        (Entropy      => Session_Entropy,
         Subject      => Handoff.Subject,
         Has_Metadata => Has_Metadata,
         Metadata     => Metadata,
         Now          => Handoff.Verified_At,
         Policy       => Policy,
         Session      => Tmp_Session,
         Raw_Token    => Tmp_Token,
         Status       => C_Stat);
      if C_Stat /= App_Session_Management.Types.Status_OK then
         Session_Status := C_Stat;
         Status         := Status_Session_Error;
         return;
      end if;

      Max_Age :=
        App_Session_Management.Lifecycle.Remaining_TTL
          (Tmp_Session, Handoff.Verified_At);
      App_Session_Management.Cookies.Format_Set_Cookie
        (Config  => Cookie_Cfg,
         Token   => Tmp_Token,
         Max_Age => Max_Age,
         Header  => Tmp_Cookie,
         Status  => F_Stat);
      if F_Stat /= App_Session_Management.Types.Status_OK then
         Session_Status := F_Stat;
         Status         := Status_Session_Error;
         return;
      end if;

      Session           := Tmp_Session;
      Raw_Session_Token := Tmp_Token;
      Set_Cookie        := Tmp_Cookie;
      Session_Status    := App_Session_Management.Types.Status_OK;
      Status            := Status_OK;
   end Issue_Session_From_Handoff;

   procedure Complete_Login_With_OTP
     (Challenge         : Challenge_Record;
      Presented_Secret  : in out Bounded_Secret;
      Session_Entropy   : App_Session_Management.Tokens.Entropy_Bytes;
      Has_Metadata      : Boolean;
      Metadata          : Bounded_Metadata;
      Now               : Timestamp_Seconds;
      Policy            : App_Session_Management.Lifecycle.Session_Policy;
      Cookie_Cfg        : App_Session_Management.Cookies.Cookie_Config;
      Updated_Challenge : out Challenge_Record;
      Needs_Persist     : out Boolean;
      Session           : out App_Session_Management.Lifecycle.Session_Record;
      Raw_Session_Token : out App_Session_Management.Types.Bounded_Token;
      Set_Cookie        : out App_Session_Management.Types.Bounded_Set_Cookie;
      Session_Status    : out App_Session_Management.Types.Session_Status;
      Status            : out OTP_Status)
   is
      Handoff  : Session_Handoff;
      V_Stat   : OTP_Status;
      I_Stat   : OTP_Status;
      Tmp_Ch   : Challenge_Record;
      Tmp_Pers : Boolean;
   begin
      Session           := App_Session_Management.Lifecycle.Empty_Session;
      Raw_Session_Token := App_Session_Management.Types.Empty_Token;
      Set_Cookie        := App_Session_Management.Types.Empty_Set_Cookie;
      Session_Status    :=
        App_Session_Management.Types.Status_Invalid_Argument;

      Verify_For_Handoff
        (Challenge         => Challenge,
         Presented_Secret  => Presented_Secret,
         Now               => Now,
         Updated_Challenge => Tmp_Ch,
         Needs_Persist     => Tmp_Pers,
         Handoff           => Handoff,
         Status            => V_Stat);

      if V_Stat /= Status_OK then
         Updated_Challenge := Tmp_Ch;
         Needs_Persist     := Tmp_Pers;
         Status            := V_Stat;
         return;
      end if;

      Issue_Session_From_Handoff
        (Handoff           => Handoff,
         Session_Entropy   => Session_Entropy,
         Has_Metadata      => Has_Metadata,
         Metadata          => Metadata,
         Policy            => Policy,
         Cookie_Cfg        => Cookie_Cfg,
         Session           => Session,
         Raw_Session_Token => Raw_Session_Token,
         Set_Cookie        => Set_Cookie,
         Session_Status    => Session_Status,
         Status            => I_Stat);

      if I_Stat /= Status_OK then
         --  Rollback challenge consumption when session issuance fails.
         Updated_Challenge := Challenge;
         Needs_Persist     := False;
         Status            := Status_Session_Error;
         return;
      end if;

      Updated_Challenge := Tmp_Ch;
      Needs_Persist     := Tmp_Pers;
      Status            := Status_OK;
   end Complete_Login_With_OTP;

end One_Time_Code.Handoff;
