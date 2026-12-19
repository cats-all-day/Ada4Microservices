--  Implementation of One_Time_Code.Challenges.

package body One_Time_Code.Challenges
  with SPARK_Mode => On
is

   function Remaining_TTL
     (C   : Challenge_Record;
      Now : Timestamp_Seconds) return Duration_Seconds
   is
   begin
      if not Is_Usable (C, Now) then
         return 0;
      end if;
      return C.Expires_At - Now;
   end Remaining_TTL;

   procedure Create_Challenge
     (Id_Entropy     : Id_Entropy_Bytes;
      Secret_Entropy : Secret_Entropy_Bytes;
      Subject        : Bounded_Subject;
      Kind           : Challenge_Kind;
      Now            : Timestamp_Seconds;
      Policy         : Challenge_Policy;
      Challenge      : out Challenge_Record;
      Raw_Secret     : out Bounded_Secret;
      Status         : out OTP_Status)
   is
      Tmp_Id     : Challenge_Id;
      Tmp_Secret : Bounded_Secret;
      Tmp_Hash   : Code_Hash;
      Expires_At : Timestamp_Seconds;
      Op_Stat    : OTP_Status;
   begin
      Challenge  := Empty_Challenge;
      Raw_Secret := Empty_Secret;

      if not App_Session_Management.Types.Is_Valid_Subject (Subject) then
         Status := Status_Invalid_Subject;
         return;
      end if;

      Checked_Add_Seconds (Now, Policy.TTL_Seconds, Expires_At, Op_Stat);
      if Op_Stat /= Status_OK then
         Status := Op_Stat;
         return;
      end if;

      Derive_Challenge_Id (Id_Entropy, Tmp_Id, Op_Stat);
      if Op_Stat /= Status_OK then
         Status := Op_Stat;
         return;
      end if;

      Derive_Secret (Kind, Secret_Entropy, Tmp_Secret, Tmp_Hash, Op_Stat);
      if Op_Stat /= Status_OK then
         Status := Op_Stat;
         return;
      end if;

      Challenge :=
        (Id            => Tmp_Id,
         Subject       => Subject,
         Kind          => Kind,
         Code_Hash     => Tmp_Hash,
         Created_At    => Now,
         Expires_At    => Expires_At,
         Attempt_Count => 0,
         Max_Attempts  => Policy.Max_Attempts,
         Consumed      => False,
         Consumed_At   => 0);
      Raw_Secret := Tmp_Secret;
      Status     := Status_OK;
   end Create_Challenge;

   procedure Verify_Challenge
     (Challenge        : Challenge_Record;
      Presented_Secret : Bounded_Secret;
      Now              : Timestamp_Seconds;
      Updated          : out Challenge_Record;
      Needs_Persist    : out Boolean;
      Status           : out OTP_Status)
   is
      Tmp : Challenge_Record := Challenge;
   begin
      Updated       := Challenge;
      Needs_Persist := False;

      if not Challenge_Invariant (Challenge) then
         Status := Status_Invalid_Argument;
         return;
      end if;

      if Challenge.Consumed then
         Status := Status_Challenge_Consumed;
         return;
      end if;

      if Is_Locked (Challenge) then
         Status := Status_Challenge_Locked;
         return;
      end if;

      if Now < Challenge.Created_At then
         Status := Status_Clock_Skew;
         return;
      end if;

      if Is_Expired (Challenge, Now) then
         Status := Status_Challenge_Expired;
         return;
      end if;

      if not Is_Valid_Secret (Challenge.Kind, Presented_Secret) then
         Status := Status_Invalid_Code;
         return;
      end if;

      if Verify_Secret_Hash
           (Challenge.Kind, Presented_Secret, Challenge.Code_Hash)
      then
         Tmp.Consumed    := True;
         Tmp.Consumed_At := Now;
         Updated         := Tmp;
         Needs_Persist   := True;
         Status          := Status_OK;
      else
         Tmp.Attempt_Count := Challenge.Attempt_Count + 1;
         Updated           := Tmp;
         Needs_Persist     := True;
         if Tmp.Attempt_Count >= Tmp.Max_Attempts then
            Status := Status_Challenge_Locked;
         else
            Status := Status_Code_Mismatch;
         end if;
      end if;
   end Verify_Challenge;

   procedure Verify_Challenge_And_Zeroize
     (Challenge        : Challenge_Record;
      Presented_Secret : in out Bounded_Secret;
      Now              : Timestamp_Seconds;
      Updated          : out Challenge_Record;
      Needs_Persist    : out Boolean;
      Status           : out OTP_Status)
   is
   begin
      Verify_Challenge
        (Challenge        => Challenge,
         Presented_Secret => Presented_Secret,
         Now              => Now,
         Updated          => Updated,
         Needs_Persist    => Needs_Persist,
         Status           => Status);
      Zeroize_Secret (Presented_Secret);
   end Verify_Challenge_And_Zeroize;

end One_Time_Code.Challenges;
