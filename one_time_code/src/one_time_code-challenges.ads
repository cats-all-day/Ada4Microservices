--  Pure Sans-I/O OTP challenge record and state transition rules: creation,
--  expiry checking, constant-time hash verification, failed-attempt increment
--  with lockout enforcement, single-use consumption, and optional zeroization.

with Interfaces;
with PG_Wire.Types;
with App_Session_Management.Types;
with One_Time_Code.Types; use One_Time_Code.Types;
with One_Time_Code.Codes; use One_Time_Code.Codes;

package One_Time_Code.Challenges
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Integer_64;
   use type PG_Wire.Types.Octet_Array;
   use type App_Session_Management.Types.Bounded_Subject;

   type Challenge_Policy is record
      TTL_Seconds  : Positive_Duration_Seconds := 600;
      Max_Attempts : Max_Attempts_Type         := 5;
   end record;

   Default_Numeric_Policy : constant Challenge_Policy :=
     (TTL_Seconds => 600, Max_Attempts => 5);

   Default_Magic_Link_Policy : constant Challenge_Policy :=
     (TTL_Seconds => 900, Max_Attempts => 1);

   --  Bounded server-side OTP challenge record. Raw secrets are never stored.
   type Challenge_Record is record
      Id            : Challenge_Id       := [others => 0];
      Subject       : Bounded_Subject    :=
        (Data => [others => 0], Length => 0);
      Kind          : Challenge_Kind     := Kind_Numeric_OTP;
      Code_Hash     : One_Time_Code.Types.Code_Hash := [others => 0];
      Created_At    : Timestamp_Seconds  := 0;
      Expires_At    : Timestamp_Seconds  := 0;
      Attempt_Count : Attempt_Count_Type := 0;
      Max_Attempts  : Max_Attempts_Type  := 5;
      Consumed      : Boolean            := False;
      Consumed_At   : Timestamp_Seconds  := 0;
   end record;

   Empty_Challenge : constant Challenge_Record :=
     (Id            => [others => 0],
      Subject       => (Data => [others => 0], Length => 0),
      Kind          => Kind_Numeric_OTP,
      Code_Hash     => [others => 0],
      Created_At    => 0,
      Expires_At    => 0,
      Attempt_Count => 0,
      Max_Attempts  => 5,
      Consumed      => False,
      Consumed_At   => 0);

   function Challenge_Invariant (C : Challenge_Record) return Boolean is
     (Is_Non_Zero_Id (C.Id)
      and then App_Session_Management.Types.Is_Valid_Subject (C.Subject)
      and then C.Expires_At > C.Created_At
      and then C.Attempt_Count <= C.Max_Attempts
      and then
        (if C.Consumed then
           C.Consumed_At >= C.Created_At
         else
           C.Consumed_At = 0));

   function Is_Expired
     (C   : Challenge_Record;
      Now : Timestamp_Seconds) return Boolean
   is (Now >= C.Expires_At);

   function Is_Locked (C : Challenge_Record) return Boolean is
     (C.Attempt_Count >= C.Max_Attempts);

   function Is_Usable
     (C   : Challenge_Record;
      Now : Timestamp_Seconds) return Boolean
   is (not C.Consumed
       and then not Is_Locked (C)
       and then not Is_Expired (C, Now)
       and then Now >= C.Created_At);

   function Remaining_Attempts
     (C : Challenge_Record) return Attempt_Count_Type
   is (if C.Attempt_Count >= C.Max_Attempts then
         0
       else
         C.Max_Attempts - C.Attempt_Count);

   function Remaining_TTL
     (C   : Challenge_Record;
      Now : Timestamp_Seconds) return Duration_Seconds
     with Pre  => Challenge_Invariant (C),
          Post =>
            (if not Is_Usable (C, Now) then
               Remaining_TTL'Result = 0
             else
               Remaining_TTL'Result > 0
               and then Remaining_TTL'Result = C.Expires_At - Now);

   --  Creates a new OTP challenge from caller-supplied CSPRNG entropy and
   --  timestamp. Returns the raw code/token separately for delivery; only its
   --  SHA-256 digest is stored in Challenge.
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
     with Post =>
       (if Status = Status_OK then
          Challenge_Invariant (Challenge)
          and then not Challenge.Consumed
          and then not Is_Locked (Challenge)
          and then Challenge.Attempt_Count = 0
          and then Challenge.Max_Attempts = Policy.Max_Attempts
          and then Challenge.Subject = Subject
          and then Challenge.Kind = Kind
          and then Challenge.Created_At = Now
          and then Challenge.Expires_At = Now + Policy.TTL_Seconds
          and then Is_Valid_Secret (Kind, Raw_Secret)
          and then Verify_Secret_Hash (Kind, Raw_Secret, Challenge.Code_Hash)
        else
          Challenge = Empty_Challenge
          and then Raw_Secret = Empty_Secret);

   --  Verifies a presented raw secret against Challenge using constant-time
   --  SHA-256 comparison. Enforces single-use consumption, lockout, clock
   --  skew, and expiry bounds.
   procedure Verify_Challenge
     (Challenge        : Challenge_Record;
      Presented_Secret : Bounded_Secret;
      Now              : Timestamp_Seconds;
      Updated          : out Challenge_Record;
      Needs_Persist    : out Boolean;
      Status           : out OTP_Status)
     with Post =>
       (if not Challenge_Invariant (Challenge) then
          Status = Status_Invalid_Argument
          and then not Needs_Persist
          and then Updated = Challenge
        elsif Challenge.Consumed then
          Status = Status_Challenge_Consumed
          and then not Needs_Persist
          and then Updated = Challenge
        elsif Is_Locked (Challenge) then
          Status = Status_Challenge_Locked
          and then not Needs_Persist
          and then Updated = Challenge
        elsif Now < Challenge.Created_At then
          Status = Status_Clock_Skew
          and then not Needs_Persist
          and then Updated = Challenge
        elsif Is_Expired (Challenge, Now) then
          Status = Status_Challenge_Expired
          and then not Needs_Persist
          and then Updated = Challenge
        elsif not Is_Valid_Secret (Challenge.Kind, Presented_Secret) then
          Status = Status_Invalid_Code
          and then not Needs_Persist
          and then Updated = Challenge
        elsif Verify_Secret_Hash
                (Challenge.Kind, Presented_Secret, Challenge.Code_Hash)
        then
          Status = Status_OK
          and then Needs_Persist
          and then Challenge_Invariant (Updated)
          and then Updated.Consumed
          and then Updated.Consumed_At = Now
          and then Updated.Id = Challenge.Id
          and then Updated.Subject = Challenge.Subject
          and then Updated.Kind = Challenge.Kind
          and then Updated.Code_Hash = Challenge.Code_Hash
          and then Updated.Created_At = Challenge.Created_At
          and then Updated.Expires_At = Challenge.Expires_At
          and then Updated.Attempt_Count = Challenge.Attempt_Count
          and then Updated.Max_Attempts = Challenge.Max_Attempts
        else
          Needs_Persist
          and then Challenge_Invariant (Updated)
          and then not Updated.Consumed
          and then Updated.Attempt_Count = Challenge.Attempt_Count + 1
          and then Updated.Id = Challenge.Id
          and then Updated.Subject = Challenge.Subject
          and then Updated.Kind = Challenge.Kind
          and then Updated.Code_Hash = Challenge.Code_Hash
          and then Updated.Created_At = Challenge.Created_At
          and then Updated.Expires_At = Challenge.Expires_At
          and then Updated.Max_Attempts = Challenge.Max_Attempts
          and then
            Status =
              (if Updated.Attempt_Count >= Updated.Max_Attempts then
                 Status_Challenge_Locked
               else
                 Status_Code_Mismatch));

   --  Verifies Presented_Secret and unconditionally zeroizes the caller's
   --  buffer afterward.
   procedure Verify_Challenge_And_Zeroize
     (Challenge        : Challenge_Record;
      Presented_Secret : in out Bounded_Secret;
      Now              : Timestamp_Seconds;
      Updated          : out Challenge_Record;
      Needs_Persist    : out Boolean;
      Status           : out OTP_Status)
     with Post =>
       Presented_Secret = Empty_Secret
       and then Status /= Status_Session_Error
       and then
         (if Status = Status_OK then
            Needs_Persist
            and then Challenge_Invariant (Challenge)
            and then not Challenge.Consumed
            and then not Is_Locked (Challenge)
            and then not Is_Expired (Challenge, Now)
            and then Now >= Challenge.Created_At
            and then Challenge_Invariant (Updated)
            and then Updated.Consumed
            and then Updated.Consumed_At = Now
            and then Updated.Id = Challenge.Id
            and then Updated.Subject = Challenge.Subject
            and then Updated.Kind = Challenge.Kind
            and then Updated.Code_Hash = Challenge.Code_Hash
            and then Updated.Created_At = Challenge.Created_At
            and then Updated.Expires_At = Challenge.Expires_At
            and then Updated.Attempt_Count = Challenge.Attempt_Count
            and then Updated.Max_Attempts = Challenge.Max_Attempts
          else
            (if not Challenge_Invariant (Challenge)
               or else Challenge.Consumed
               or else Is_Locked (Challenge)
               or else Now < Challenge.Created_At
               or else Is_Expired (Challenge, Now)
             then
               not Needs_Persist and then Updated = Challenge
             elsif Needs_Persist then
               Challenge_Invariant (Updated)
               and then not Updated.Consumed
               and then Updated.Attempt_Count = Challenge.Attempt_Count + 1
               and then Updated.Id = Challenge.Id
               and then Updated.Subject = Challenge.Subject
               and then Updated.Kind = Challenge.Kind
               and then Updated.Code_Hash = Challenge.Code_Hash
               and then Updated.Created_At = Challenge.Created_At
               and then Updated.Expires_At = Challenge.Expires_At
               and then Updated.Max_Attempts = Challenge.Max_Attempts
             else
               Updated = Challenge));

end One_Time_Code.Challenges;
