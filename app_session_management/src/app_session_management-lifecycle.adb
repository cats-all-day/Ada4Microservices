--  Implementation of App_Session_Management.Lifecycle.

package body App_Session_Management.Lifecycle
  with SPARK_Mode => On
is

   function Remaining_TTL
     (Session : Session_Record;
      Now     : Timestamp_Seconds) return Duration_Seconds
   is
      Effective_Expiry : Timestamp_Seconds;
   begin
      if Session.Revoked or else Is_Expired (Session, Now) then
         return 0;
      end if;

      if Session.Expires_At <= Session.Absolute_Expires_At then
         Effective_Expiry := Session.Expires_At;
      else
         Effective_Expiry := Session.Absolute_Expires_At;
      end if;

      return Effective_Expiry - Now;
   end Remaining_TTL;

   procedure Create_Session
     (Entropy      : Entropy_Bytes;
      Subject      : Bounded_Subject;
      Has_Metadata : Boolean;
      Metadata     : Bounded_Metadata;
      Now          : Timestamp_Seconds;
      Policy       : Session_Policy;
      Session      : out Session_Record;
      Raw_Token    : out Bounded_Token;
      Status       : out Session_Status)
   is
      Hash     : Token_Hash;
      Abs_Exp  : Timestamp_Seconds;
      Init_Exp : Timestamp_Seconds;
      Tok_Stat : Session_Status;
      Add_Stat : Session_Status;
   begin
      Session   := Empty_Session;
      Raw_Token := Empty_Token;

      if not Is_Valid_Policy (Policy) then
         Status := Status_Invalid_Policy;
         return;
      end if;

      if not Is_Valid_Subject (Subject) then
         Status := Status_Invalid_Subject;
         return;
      end if;

      if not Is_Valid_Metadata (Has_Metadata, Metadata) then
         Status := Status_Invalid_Metadata;
         return;
      end if;

      Checked_Add_Seconds (Now, Policy.Absolute_TTL_Seconds, Abs_Exp,
                           Add_Stat);
      if Add_Stat /= Status_OK then
         Status := Status_Timestamp_Overflow;
         return;
      end if;

      if Policy.Sliding_Enabled then
         --  Is_Valid_Policy guarantees Idle_TTL <= Absolute_TTL, so
         --  Now + Idle_TTL cannot overflow and is <= Abs_Exp.
         Init_Exp := Now + Policy.Idle_TTL_Seconds;
      else
         Init_Exp := Abs_Exp;
      end if;

      Derive_Token (Entropy, Raw_Token, Hash, Tok_Stat);
      if Tok_Stat /= Status_OK then
         Raw_Token := Empty_Token;
         Status    := Tok_Stat;
         return;
      end if;

      Session :=
        (Token_Hash          => Hash,
         Subject             => Subject,
         Created_At          => Now,
         Last_Seen_At        => Now,
         Expires_At          => Init_Exp,
         Absolute_Expires_At => Abs_Exp,
         Revoked             => False,
         Revoked_At          => 0,
         Has_Metadata        => Has_Metadata,
         Metadata            => Metadata);
      Status := Status_OK;
   end Create_Session;

   procedure Check_Session_Valid
     (Session         : Session_Record;
      Presented_Token : Bounded_Token;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Status          : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Is_Valid_Policy (Policy)
          and then Session_Invariant (Session)
          and then Is_Valid_Token (Presented_Token)
          and then Verify_Token_Hash (Presented_Token, Session.Token_Hash)
          and then not Session.Revoked
          and then Now >= Session.Created_At
          and then not Is_Expired (Session, Now));

   procedure Check_Session_Valid
     (Session         : Session_Record;
      Presented_Token : Bounded_Token;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Status          : out Session_Status)
   is
   begin
      if not Is_Valid_Policy (Policy) then
         Status := Status_Invalid_Policy;
         return;
      end if;

      if not Session_Invariant (Session) then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if not Is_Valid_Token (Presented_Token) then
         Status := Status_Invalid_Token;
         return;
      end if;

      if not Verify_Token_Hash (Presented_Token, Session.Token_Hash) then
         Status := Status_Token_Mismatch;
         return;
      end if;

      if Session.Revoked then
         Status := Status_Session_Revoked;
         return;
      end if;

      if Now < Session.Created_At then
         Status := Status_Clock_Skew;
         return;
      end if;

      if Is_Expired (Session, Now) then
         Status := Status_Session_Expired;
         return;
      end if;

      Status := Status_OK;
   end Check_Session_Valid;

   procedure Validate_Session
     (Session         : Session_Record;
      Presented_Token : Bounded_Token;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Updated         : out Session_Record;
      Needs_Persist   : out Boolean;
      Status          : out Session_Status)
   is
      New_Exp : Timestamp_Seconds;
      C_Stat  : Session_Status;
   begin
      Updated       := Session;
      Needs_Persist := False;

      Check_Session_Valid (Session, Presented_Token, Now, Policy, C_Stat);
      if C_Stat /= Status_OK then
         Status := C_Stat;
         return;
      end if;

      if Policy.Sliding_Enabled
        and then Now >= Session.Last_Seen_At
        and then Now - Session.Last_Seen_At >=
                   Policy.Renewal_Threshold_Seconds
      then
         --  Overflow-safe clamping to Session.Absolute_Expires_At.
         if Policy.Idle_TTL_Seconds > Session.Absolute_Expires_At - Now then
            New_Exp := Session.Absolute_Expires_At;
         else
            New_Exp := Now + Policy.Idle_TTL_Seconds;
         end if;

         if New_Exp > Session.Expires_At then
            Updated.Expires_At := New_Exp;
         end if;

         if Now > Session.Last_Seen_At then
            Updated.Last_Seen_At := Now;
         end if;

         if Updated.Last_Seen_At /= Session.Last_Seen_At
           or else Updated.Expires_At /= Session.Expires_At
         then
            Needs_Persist := True;
         end if;
      end if;

      Status := Status_OK;
   end Validate_Session;

   procedure Revoke_Session
     (Session : Session_Record;
      Now     : Timestamp_Seconds;
      Updated : out Session_Record;
      Status  : out Session_Status)
   is
   begin
      Updated := Session;

      if not Session_Invariant (Session) then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Session.Revoked then
         Status := Status_OK;
         return;
      end if;

      if Now < Session.Created_At then
         Status := Status_Clock_Skew;
         return;
      end if;

      Updated.Revoked    := True;
      Updated.Revoked_At := Now;
      Status             := Status_OK;
   end Revoke_Session;

   procedure Rotate_Session
     (Old_Session     : Session_Record;
      Presented_Token : Bounded_Token;
      New_Entropy     : Entropy_Bytes;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Revoked_Old     : out Session_Record;
      New_Session     : out Session_Record;
      New_Raw_Token   : out Bounded_Token;
      Status          : out Session_Status)
   is
      V_Stat        : Session_Status;
      R_Stat        : Session_Status;
      C_Stat        : Session_Status;
      Tmp_Revoked   : Session_Record;
      Tmp_New       : Session_Record;
      Tmp_Token     : Bounded_Token;
   begin
      Revoked_Old   := Old_Session;
      New_Session   := Empty_Session;
      New_Raw_Token := Empty_Token;

      Check_Session_Valid
        (Session         => Old_Session,
         Presented_Token => Presented_Token,
         Now             => Now,
         Policy          => Policy,
         Status          => V_Stat);
      if V_Stat /= Status_OK then
         Status := V_Stat;
         return;
      end if;

      Revoke_Session (Old_Session, Now, Tmp_Revoked, R_Stat);
      if R_Stat /= Status_OK then
         Status := R_Stat;
         return;
      end if;

      Create_Session
        (Entropy      => New_Entropy,
         Subject      => Old_Session.Subject,
         Has_Metadata => Old_Session.Has_Metadata,
         Metadata     => Old_Session.Metadata,
         Now          => Now,
         Policy       => Policy,
         Session      => Tmp_New,
         Raw_Token    => Tmp_Token,
         Status       => C_Stat);
      if C_Stat /= Status_OK then
         Status := C_Stat;
         return;
      end if;

      Revoked_Old   := Tmp_Revoked;
      New_Session   := Tmp_New;
      New_Raw_Token := Tmp_Token;
      Status        := Status_OK;
   end Rotate_Session;

end App_Session_Management.Lifecycle;
