--  Pure Sans-I/O session lifecycle rules: fixed absolute TTL, optional sliding
--  idle renewal capped by the absolute ceiling, exact expiry boundary checks,
--  idempotent revocation, and atomic session rotation.

with Interfaces;
with PG_Wire.Types;
with App_Session_Management.Types;  use App_Session_Management.Types;
with App_Session_Management.Tokens; use App_Session_Management.Tokens;

package App_Session_Management.Lifecycle
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type PG_Wire.Types.Octet_Array;

   type Session_Policy is record
      Absolute_TTL_Seconds      : Positive_Duration_Seconds := 86_400;
      Idle_TTL_Seconds          : Positive_Duration_Seconds := 1_800;
      Sliding_Enabled           : Boolean                   := True;
      Renewal_Threshold_Seconds : Duration_Seconds          := 300;
   end record;

   Default_Fixed_Policy : constant Session_Policy :=
     (Absolute_TTL_Seconds      => 86_400,
      Idle_TTL_Seconds          => 86_400,
      Sliding_Enabled           => False,
      Renewal_Threshold_Seconds => 0);

   Default_Sliding_Policy : constant Session_Policy :=
     (Absolute_TTL_Seconds      => 86_400,
      Idle_TTL_Seconds          => 1_800,
      Sliding_Enabled           => True,
      Renewal_Threshold_Seconds => 300);

   function Is_Valid_Policy (P : Session_Policy) return Boolean is
     (P.Idle_TTL_Seconds <= P.Absolute_TTL_Seconds
      and then
        (if P.Sliding_Enabled then
           P.Renewal_Threshold_Seconds < P.Idle_TTL_Seconds
         else
           P.Renewal_Threshold_Seconds = 0));

   --  Bounded server-side session record. Raw tokens are never stored.
   type Session_Record is record
      Token_Hash          : App_Session_Management.Types.Token_Hash :=
        [others => 0];
      Subject             : Bounded_Subject   := (Data => [others => 0],
                                                  Length => 0);
      Created_At          : Timestamp_Seconds := 0;
      Last_Seen_At        : Timestamp_Seconds := 0;
      Expires_At          : Timestamp_Seconds := 0;
      Absolute_Expires_At : Timestamp_Seconds := 0;
      Revoked             : Boolean           := False;
      Revoked_At          : Timestamp_Seconds := 0;
      Has_Metadata        : Boolean           := False;
      Metadata            : Bounded_Metadata  := (Data => [others => 0],
                                                  Length => 0);
   end record;

   Empty_Session : constant Session_Record :=
     (Token_Hash          => [others => 0],
      Subject             => (Data => [others => 0], Length => 0),
      Created_At          => 0,
      Last_Seen_At        => 0,
      Expires_At          => 0,
      Absolute_Expires_At => 0,
      Revoked             => False,
      Revoked_At          => 0,
      Has_Metadata        => False,
      Metadata            => (Data => [others => 0], Length => 0));

   function Session_Invariant (S : Session_Record) return Boolean is
     (Is_Valid_Subject (S.Subject)
      and then Is_Valid_Metadata (S.Has_Metadata, S.Metadata)
      and then S.Last_Seen_At >= S.Created_At
      and then S.Expires_At > S.Created_At
      and then S.Expires_At <= S.Absolute_Expires_At
      and then
        (if S.Revoked then
           S.Revoked_At >= S.Created_At
         else
           S.Revoked_At = 0));

   function Is_Expired
     (Session : Session_Record;
      Now     : Timestamp_Seconds) return Boolean
   is (Now >= Session.Expires_At
       or else Now >= Session.Absolute_Expires_At);

   function Remaining_TTL
     (Session : Session_Record;
      Now     : Timestamp_Seconds) return Duration_Seconds
     with Pre  => Session_Invariant (Session),
          Post =>
            (if Session.Revoked or else Is_Expired (Session, Now) then
               Remaining_TTL'Result = 0
             else
               Remaining_TTL'Result > 0);

   --  Creates a new session record from caller-supplied CSPRNG entropy and
   --  timestamp. Returns the raw opaque token separately for cookie emission;
   --  only its SHA-256 digest is stored in Session.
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
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Session)
          and then not Session.Revoked
          and then Session.Created_At = Now
          and then Session.Last_Seen_At = Now
          and then Session.Subject = Subject
          and then Session.Has_Metadata = Has_Metadata
          and then Session.Metadata = Metadata
          and then Is_Valid_Token (Raw_Token)
          and then Verify_Token_Hash (Raw_Token, Session.Token_Hash)
          and then Session.Absolute_Expires_At =
                     Now + Policy.Absolute_TTL_Seconds
        else
          Raw_Token.Length = 0
          and then Session = Empty_Session);

   --  Validates a presented token against a stored session using constant-time
   --  digest comparison. Rejects revoked, clock-skewed, or expired sessions.
   --  When sliding renewal is enabled and the renewal threshold has elapsed,
   --  advances Last_Seen_At and Expires_At (capped by Absolute_Expires_At)
   --  and sets Needs_Persist = True. Never regresses Last_Seen_At.
   procedure Validate_Session
     (Session         : Session_Record;
      Presented_Token : Bounded_Token;
      Now             : Timestamp_Seconds;
      Policy          : Session_Policy;
      Updated         : out Session_Record;
      Needs_Persist   : out Boolean;
      Status          : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Updated)
          and then not Updated.Revoked
          and then Updated.Token_Hash = Session.Token_Hash
          and then Updated.Subject = Session.Subject
          and then Updated.Created_At = Session.Created_At
          and then Updated.Absolute_Expires_At = Session.Absolute_Expires_At
          and then Updated.Last_Seen_At >= Session.Last_Seen_At
          and then Updated.Expires_At >= Session.Expires_At
          and then Updated.Expires_At <= Session.Absolute_Expires_At
          and then not Is_Expired (Updated, Now)
        else
          not Needs_Persist
          and then Updated = Session);

   --  Explicitly revokes a session. Idempotent if already revoked.
   procedure Revoke_Session
     (Session : Session_Record;
      Now     : Timestamp_Seconds;
      Updated : out Session_Record;
      Status  : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Updated)
          and then Updated.Revoked
          and then Updated.Token_Hash = Session.Token_Hash
          and then Updated.Subject = Session.Subject
          and then Updated.Created_At = Session.Created_At
          and then Updated.Absolute_Expires_At = Session.Absolute_Expires_At
        else
          Updated = Session);

   --  Atomically validates and revokes Old_Session and creates New_Session
   --  with fresh entropy for the same subject and metadata.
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
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Revoked_Old)
          and then Revoked_Old.Revoked
          and then Session_Invariant (New_Session)
          and then not New_Session.Revoked
          and then New_Session.Subject = Old_Session.Subject
          and then New_Session.Has_Metadata = Old_Session.Has_Metadata
          and then New_Session.Metadata = Old_Session.Metadata
          and then Is_Valid_Token (New_Raw_Token)
          and then Verify_Token_Hash (New_Raw_Token, New_Session.Token_Hash)
        else
          Revoked_Old = Old_Session
          and then New_Session = Empty_Session
          and then New_Raw_Token.Length = 0);

end App_Session_Management.Lifecycle;
