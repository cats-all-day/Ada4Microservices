--  High-level pure Sans-I/O session workflow composition combining Cookies,
--  Tokens, and Lifecycle for thin outer runtimes (e.g., http2_webserver).

with PG_Wire.Types;
with HTTP2.HPACK;
with App_Session_Management.Types;     use App_Session_Management.Types;
with App_Session_Management.Tokens;    use App_Session_Management.Tokens;
with App_Session_Management.Lifecycle; use App_Session_Management.Lifecycle;
with App_Session_Management.Cookies;   use App_Session_Management.Cookies;

package App_Session_Management.Flow
  with Pure, SPARK_Mode => On
is
   use type PG_Wire.Types.Octet_Array;

   --  Creates a new session record, derives its opaque token + SHA-256 hash,
   --  and formats the Set-Cookie header value with the policy's initial TTL.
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
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Session)
          and then not Session.Revoked
          and then Is_Valid_Token (Raw_Token)
          and then Verify_Token_Hash (Raw_Token, Session.Token_Hash)
          and then Set_Cookie.Length in 1 .. Max_Set_Cookie_Length
          and then Is_Header_Safe_Bytes (Set_Cookie)
        else
          Session = Empty_Session
          and then Raw_Token.Length = 0
          and then Set_Cookie.Length = 0);

   --  Extracts the session cookie from HTTP/2 headers, validates token syntax,
   --  and computes its SHA-256 digest for repository lookup.
   procedure Prepare_Lookup_From_Headers
     (Fields      : HTTP2.HPACK.Field_List;
      Cookie_Cfg  : Cookie_Config;
      Raw_Token   : out Bounded_Token;
      Lookup_Hash : out Token_Hash;
      Status      : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Is_Valid_Token (Raw_Token)
          and then Verify_Token_Hash (Raw_Token, Lookup_Hash)
        else
          Raw_Token.Length = 0
          and then Lookup_Hash = Zero_Hash);

   --  Same as Prepare_Lookup_From_Headers for a single raw Cookie header.
   procedure Prepare_Lookup_From_Cookie
     (Cookie_Header : PG_Wire.Types.Octet_Array;
      Cookie_Cfg    : Cookie_Config;
      Raw_Token     : out Bounded_Token;
      Lookup_Hash   : out Token_Hash;
      Status        : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Is_Valid_Token (Raw_Token)
          and then Verify_Token_Hash (Raw_Token, Lookup_Hash)
        else
          Raw_Token.Length = 0
          and then Lookup_Hash = Zero_Hash);

   --  Validates a fetched session against the presented token and current
   --  time. If sliding renewal extends Expires_At, sets Needs_Persist and
   --  formats a refreshed Set-Cookie header with the updated Remaining_TTL.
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
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Updated_Session)
          and then not Updated_Session.Revoked
          and then not Is_Expired (Updated_Session, Now)
          and then
            (if Emit_Set_Cookie then
               Set_Cookie.Length in 1 .. Max_Set_Cookie_Length
               and then Is_Header_Safe_Bytes (Set_Cookie)
             else
               Set_Cookie.Length = 0)
        else
          Updated_Session = Stored_Session
          and then not Needs_Persist
          and then not Emit_Set_Cookie
          and then Set_Cookie.Length = 0);

   --  Revokes a session and emits an expired Set-Cookie header for logout.
   procedure Logout_Session
     (Session         : Session_Record;
      Now             : Timestamp_Seconds;
      Cookie_Cfg      : Cookie_Config;
      Revoked_Session : out Session_Record;
      Clear_Cookie    : out Bounded_Set_Cookie;
      Status          : out Session_Status)
     with Post =>
       (if Status = Status_OK then
          Session_Invariant (Revoked_Session)
          and then Revoked_Session.Revoked
          and then Clear_Cookie.Length in 1 .. Max_Set_Cookie_Length
          and then Is_Header_Safe_Bytes (Clear_Cookie)
        else
          Revoked_Session = Session
          and then Clear_Cookie.Length = 0);

end App_Session_Management.Flow;
