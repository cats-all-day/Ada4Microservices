--  Clean handoff from verified OTP challenges directly into
--  App_Session_Management.Flow.Issue_Session (pure Sans-I/O).

with Interfaces;
with PG_Wire.Types;
with App_Session_Management.Types;
with App_Session_Management.Tokens;
with App_Session_Management.Lifecycle;
with App_Session_Management.Cookies;
with One_Time_Code.Types;      use One_Time_Code.Types;
with One_Time_Code.Challenges; use One_Time_Code.Challenges;

package One_Time_Code.Handoff
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type PG_Wire.Types.Octet_Array;
   use type App_Session_Management.Types.Session_Status;
   use type App_Session_Management.Types.Bounded_Subject;
   use type App_Session_Management.Lifecycle.Session_Record;

   --  Verified OTP identity payload ready to flow into Issue_Session.
   type Session_Handoff is record
      Ready       : Boolean           := False;
      Subject     : Bounded_Subject   := (Data => [others => 0], Length => 0);
      Verified_At : Timestamp_Seconds := 0;
      Id          : Challenge_Id      := [others => 0];
      Kind        : Challenge_Kind    := Kind_Numeric_OTP;
   end record;

   Empty_Handoff : constant Session_Handoff :=
     (Ready       => False,
      Subject     => (Data => [others => 0], Length => 0),
      Verified_At => 0,
      Id          => [others => 0],
      Kind        => Kind_Numeric_OTP);

   function Is_Valid_Handoff (H : Session_Handoff) return Boolean is
     (H.Ready
      and then Is_Non_Zero_Id (H.Id)
      and then App_Session_Management.Types.Is_Valid_Subject (H.Subject));

   --  Verifies Presented_Secret against Challenge, zeroizes the caller's
   --  secret buffer, and populates Handoff iff verification succeeds.
   procedure Verify_For_Handoff
     (Challenge         : Challenge_Record;
      Presented_Secret  : in out Bounded_Secret;
      Now               : Timestamp_Seconds;
      Updated_Challenge : out Challenge_Record;
      Needs_Persist     : out Boolean;
      Handoff           : out Session_Handoff;
      Status            : out OTP_Status)
     with Post =>
       Presented_Secret = Empty_Secret
       and then
         (if Status = Status_OK then
            Needs_Persist
            and then Is_Valid_Handoff (Handoff)
            and then Handoff.Subject = Challenge.Subject
            and then Handoff.Verified_At = Now
            and then Handoff.Id = Challenge.Id
            and then Handoff.Kind = Challenge.Kind
            and then Challenge_Invariant (Updated_Challenge)
            and then Updated_Challenge.Consumed
            and then Updated_Challenge.Consumed_At = Now
          else
            Status /= Status_Session_Error and then Handoff = Empty_Handoff);

   --  Consumes a verified Session_Handoff and creates a session plus
   --  Set-Cookie header using App_Session_Management.Lifecycle.Create_Session
   --  and Cookies.Format_Set_Cookie (matching Flow.Issue_Session while
   --  preserving Subject and Created_At postconditions).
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
     with Post =>
       (if Status = Status_OK then
          Is_Valid_Handoff (Handoff)
          and then Session_Status = App_Session_Management.Types.Status_OK
          and then App_Session_Management.Lifecycle.Session_Invariant (Session)
          and then not Session.Revoked
          and then Session.Subject = Handoff.Subject
          and then Session.Created_At = Handoff.Verified_At
          and then App_Session_Management.Tokens.Is_Valid_Token
                     (Raw_Session_Token)
          and then App_Session_Management.Tokens.Verify_Token_Hash
                     (Raw_Session_Token, Session.Token_Hash)
          and then Set_Cookie.Length in
                     1 .. App_Session_Management.Types.Max_Set_Cookie_Length
          and then App_Session_Management.Cookies.Is_Header_Safe_Bytes
                     (Set_Cookie)
        else
          Session = App_Session_Management.Lifecycle.Empty_Session
          and then Raw_Session_Token.Length = 0
          and then Set_Cookie.Length = 0);

   --  Atomic composition: verifies the OTP challenge, zeroizes
   --  Presented_Secret unconditionally, and issues a session via
   --  Issue_Session_From_Handoff (Lifecycle.Create_Session +
   --  Cookies.Format_Set_Cookie, matching Flow.Issue_Session). If session
   --  issuance fails, rolls back Updated_Challenge := Challenge and
   --  Needs_Persist := False so the challenge is not consumed without a
   --  session.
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
     with Post =>
       Presented_Secret = Empty_Secret
       and then
         (if Status = Status_OK then
            Needs_Persist
            and then Session_Status = App_Session_Management.Types.Status_OK
            and then Challenge_Invariant (Updated_Challenge)
            and then Updated_Challenge.Consumed
            and then Updated_Challenge.Consumed_At = Now
            and then App_Session_Management.Lifecycle.Session_Invariant
                       (Session)
            and then not Session.Revoked
            and then Session.Subject = Challenge.Subject
            and then Session.Created_At = Now
            and then App_Session_Management.Tokens.Is_Valid_Token
                       (Raw_Session_Token)
            and then App_Session_Management.Tokens.Verify_Token_Hash
                       (Raw_Session_Token, Session.Token_Hash)
            and then Set_Cookie.Length in
                       1 .. App_Session_Management.Types.Max_Set_Cookie_Length
            and then App_Session_Management.Cookies.Is_Header_Safe_Bytes
                       (Set_Cookie)
          else
            Session = App_Session_Management.Lifecycle.Empty_Session
            and then Raw_Session_Token.Length = 0
            and then Set_Cookie.Length = 0
            and then
              (if Status = Status_Session_Error then
                 Updated_Challenge = Challenge and then not Needs_Persist));

end One_Time_Code.Handoff;
