--  Statically bounded compile-time HTTP/2 route table and formally verified
--  (Method, Path) dispatch distinguishing 404 Not Found from 405 Method Not
--  Allowed (with exact RFC 9110 Allow method union) and 414 URI Too Long.

with Interfaces;
with HTTP2.Types;
with HTTP2.HPACK;
with App_Auth.Principal; use App_Auth.Principal;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Params;   use HTTP2_Router.Params;
with HTTP2_Router.Auth;     use HTTP2_Router.Auth;
with HTTP2_Router.Pipeline; use HTTP2_Router.Pipeline;

package HTTP2_Router.Dispatch
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;
   subtype Route_Count_Type is Natural range 0 .. Max_Routes;
   subtype Route_Index_Type is Positive range 1 .. Max_Routes;

   subtype Handler_ID is Natural range 0 .. Max_Routes;
   No_Handler : constant Handler_ID := 0;

   type Route_Target_Kind is
     (Target_None,
      Target_Handler,
      Target_Health_Live,
      Target_Health_Ready);

   type Route_Match_Kind is
     (Match_Exact,
      Match_Prefix,
      Match_Template);

   type Route_Entry is record
      Pattern        : Bounded_Path            := Empty_Path;
      Match_Kind     : Route_Match_Kind        := Match_Exact;
      Methods        : Method_Set              := No_Methods;
      Target         : Route_Target_Kind       := Target_None;
      Handler        : Handler_ID              := No_Handler;
      Max_Body_Bytes      : Request_Body_Len_Type := Max_Request_Body_Size;
      Stream_Inbound_Body : Boolean               := False;
      Auth_Policy         : Route_Auth_Policy     := Default_Deny_Policy;
      Pipeline            : Route_Pipeline        := Default_Route_Pipeline;
   end record;

   Empty_Route : constant Route_Entry :=
     (Pattern             => (Data => [others => 0], Length => 0),
      Match_Kind          => Match_Exact,
      Methods             => [others => False],
      Target              => Target_None,
      Handler             => No_Handler,
      Max_Body_Bytes      => Max_Request_Body_Size,
      Stream_Inbound_Body => False,
      Auth_Policy    =>
        (Mode            => Auth_Deny_By_Default,
         Required_Grants =>
           (Items => [others => (Data => [others => 0], Length => 0)],
            Count => 0)),
      Pipeline       =>
        (Before_Auth => (Steps => [others => 1], Count => 0),
         During_Auth =>
           (Mode            => Auth_Deny_By_Default,
            Required_Grants =>
              (Items => [others => (Data => [others => 0], Length => 0)],
               Count => 0)),
         After_Auth  => (Steps => [others => 1], Count => 0)));

   type Route_Array is array (Route_Index_Type) of Route_Entry;

   type Route_Table is record
      Entries : Route_Array      := [others => Empty_Route];
      Count   : Route_Count_Type := 0;
   end record;

   Empty_Route_Table : constant Route_Table :=
     (Entries =>
        [others =>
           (Pattern        => (Data => [others => 0], Length => 0),
            Match_Kind     => Match_Exact,
            Methods        => [others => False],
            Target         => Target_None,
            Handler             => No_Handler,
            Max_Body_Bytes      => Max_Request_Body_Size,
            Stream_Inbound_Body => False,
            Auth_Policy         =>
              (Mode            => Auth_Deny_By_Default,
               Required_Grants =>
                 (Items => [others => (Data => [others => 0], Length => 0)],
                  Count => 0)),
            Pipeline       =>
              (Before_Auth => (Steps => [others => 1], Count => 0),
               During_Auth =>
                 (Mode            => Auth_Deny_By_Default,
                  Required_Grants =>
                    (Items =>
                       [others => (Data => [others => 0], Length => 0)],
                     Count => 0)),
               After_Auth  => (Steps => [others => 1], Count => 0)))],
      Count   => 0);

   function Make_Route
     (Pattern             : String;
      Methods             : Method_Set;
      Target              : Route_Target_Kind := Target_Handler;
      Handler             : Handler_ID := No_Handler;
      Match_Kind          : Route_Match_Kind := Match_Exact;
      Max_Body_Bytes      : Request_Body_Len_Type := Max_Request_Body_Size;
      Auth_Policy         : Route_Auth_Policy := Default_Deny_Policy;
      Before_Auth         : Before_Auth_Chain := Empty_Before_Auth_Chain;
      After_Auth          : After_Auth_Chain := Empty_After_Auth_Chain;
      Stream_Inbound_Body : Boolean := False)
      return Route_Entry
   is ((Pattern             => Make_Path (Pattern),
        Match_Kind          => Match_Kind,
        Methods             => Methods,
        Target              => Target,
        Handler             => Handler,
        Max_Body_Bytes      => Max_Body_Bytes,
        Stream_Inbound_Body => Stream_Inbound_Body,
        Auth_Policy         => Auth_Policy,
        Pipeline            =>
          Make_Pipeline
            (During_Auth => Auth_Policy,
             Before_Auth => Before_Auth,
             After_Auth  => After_Auth)))
     with Pre => Pattern'Length <= Max_Path_Length;

   procedure Add_Route
     (Table : in out Route_Table;
      Entry_Item : Route_Entry;
      OK    : out Boolean)
     with Post =>
       (if Table.Count'Old < Max_Routes then
          OK
          and then Table.Count = Table.Count'Old + 1
          and then Table.Entries (Table.Count) = Entry_Item
        else
          not OK and then Table = Table'Old);

   --  Exact match, or segment-boundary-safe prefix match (e.g. prefix
   --  "/api/v1" matches "/api/v1" and "/api/v1/items", never "/api/v1_evil").
   function Path_Matches_Route
     (Pattern    : Bounded_Path;
      Match_Kind : Route_Match_Kind;
      Path       : Bounded_Path) return Boolean
   is (case Match_Kind is
         when Match_Exact =>
            Paths_Equal (Pattern, Path),
         when Match_Prefix =>
            Pattern.Length > 0
            and then Path.Length >= Pattern.Length
            and then
              (for all I in 1 .. Pattern.Length =>
                 Path.Data (I) = Pattern.Data (I))
            and then
              (Path.Length = Pattern.Length
               or else Pattern.Data (Pattern.Length) = Character'Pos ('/')
               or else Path.Data (Pattern.Length + 1) = Character'Pos ('/')),
         when Match_Template =>
            Path_Matches_Template (Pattern, Path));

   function Route_Matches_Request
     (Item   : Route_Entry;
      Method : HTTP_Method;
      Path   : Bounded_Path) return Boolean
   is (Path_Matches_Route (Item.Pattern, Item.Match_Kind, Path)
       and then Allows_Method (Item.Methods, Method));

   function Any_Path_Matches
     (Table : Route_Table;
      Path  : Bounded_Path) return Boolean
   is (for some I in 1 .. Table.Count =>
         Path_Matches_Route
           (Table.Entries (I).Pattern, Table.Entries (I).Match_Kind, Path));

   function Any_Route_Matches
     (Table  : Route_Table;
      Method : HTTP_Method;
      Path   : Bounded_Path) return Boolean
   is (for some I in 1 .. Table.Count =>
         Route_Matches_Request (Table.Entries (I), Method, Path));

   function Method_Allowed_For_Path
     (Table  : Route_Table;
      Path   : Bounded_Path;
      Method : Standard_Method) return Boolean
   is (for some I in 1 .. Table.Count =>
         Path_Matches_Route
           (Table.Entries (I).Pattern, Table.Entries (I).Match_Kind, Path)
         and then Table.Entries (I).Methods (Method));

   type Match_Outcome is
     (Match_OK,
      Match_Not_Found,
      Match_Method_Not_Allowed,
      Match_URI_Too_Long);

   type Match_Result is record
      Outcome         : Match_Outcome          := Match_Not_Found;
      HTTP_Status     : HTTP_Status_Code       := Status_404_Not_Found;
      Matched_Index   : Route_Count_Type       := 0;
      Target          : Route_Target_Kind      := Target_None;
      Handler         : Handler_ID             := No_Handler;
      Max_Body_Bytes      : Request_Body_Len_Type  := Max_Request_Body_Size;
      Stream_Inbound_Body : Boolean                := False;
      Allowed_Methods     : Method_Set             := No_Methods;
      Auth_Policy     : Route_Auth_Policy      := Default_Deny_Policy;
      Pipeline        : Route_Pipeline         := Default_Route_Pipeline;
      Params          : Path_Params            := Empty_Path_Params;
   end record;

   procedure Match_Route
     (Table         : Route_Table;
      Method        : HTTP_Method;
      Path          : Bounded_Path;
      Path_Too_Long : Boolean;
      Result        : out Match_Result)
     with Contract_Cases =>
       (Path_Too_Long =>
          Result.Outcome = Match_URI_Too_Long
          and then Result.HTTP_Status = Status_414_URI_Too_Long
          and then Result.Matched_Index = 0
          and then Result.Allowed_Methods = No_Methods
          and then Result.Auth_Policy = Default_Deny_Policy
          and then Result.Pipeline = Default_Route_Pipeline,

        not Path_Too_Long and then Any_Route_Matches (Table, Method, Path) =>
          Result.Outcome = Match_OK
          and then Result.HTTP_Status = Status_200_OK
          and then Result.Matched_Index in 1 .. Table.Count
          and then Route_Matches_Request
                     (Table.Entries (Result.Matched_Index), Method, Path)
          and then Result.Target = Table.Entries (Result.Matched_Index).Target
          and then Result.Handler =
                     Table.Entries (Result.Matched_Index).Handler
          and then Result.Max_Body_Bytes =
                     Table.Entries (Result.Matched_Index).Max_Body_Bytes
          and then Result.Stream_Inbound_Body =
                     Table.Entries (Result.Matched_Index).Stream_Inbound_Body
          and then Result.Auth_Policy =
                     Table.Entries (Result.Matched_Index).Auth_Policy
          and then Result.Pipeline =
                     Table.Entries (Result.Matched_Index).Pipeline,

        not Path_Too_Long
        and then not Any_Route_Matches (Table, Method, Path)
        and then Any_Path_Matches (Table, Path) =>
          Result.Outcome = Match_Method_Not_Allowed
          and then Result.HTTP_Status = Status_405_Method_Not_Allowed
          and then Result.Matched_Index = 0
          and then not Allows_Method (Result.Allowed_Methods, Method)
          and then (for all M in Standard_Method =>
                      Result.Allowed_Methods (M) =
                        Method_Allowed_For_Path (Table, Path, M))
          and then Result.Auth_Policy = Default_Deny_Policy
          and then Result.Pipeline = Default_Route_Pipeline,

        not Path_Too_Long
        and then not Any_Path_Matches (Table, Path) =>
          Result.Outcome = Match_Not_Found
          and then Result.HTTP_Status = Status_404_Not_Found
          and then Result.Matched_Index = 0
          and then Result.Allowed_Methods = No_Methods
          and then Result.Auth_Policy = Default_Deny_Policy
          and then Result.Pipeline = Default_Route_Pipeline);

   procedure Match_Request_Head
     (Table  : Route_Table;
      Head   : Request_Head;
      Result : out Match_Result);

   --  Evaluates the matched route's fail-closed Auth_Policy against Principal.
   procedure Authorize_Match
     (Match     : Match_Result;
      Principal : Authenticated_Principal;
      Decision  : out Auth_Decision)
     with Pre => Match.Outcome = Match_OK,
          Post =>
            (if Decision.Kind = Decision_Allow then
               Decision.HTTP_Status = Status_200_OK
               and then (Is_Explicitly_Public (Match.Auth_Policy)
                         or else Is_Authenticated (Principal))
             elsif Decision.Kind = Decision_Unauthorized then
               Decision.HTTP_Status = Status_401_Unauthorized
               and then not Is_Authenticated (Principal)
             else
               Decision.HTTP_Status = Status_403_Forbidden);

   Max_Dispatch_Error_Body_Size : constant := 64;

   --  Builds JSON error headers and body for 404, 405 (with Allow), or 414.
   --  Respects HEAD requests by emitting Body_Len = 0 with full
   --  content-length header.
   procedure Build_Dispatch_Error_Response
     (Result   : Match_Result;
      Method   : HTTP_Method;
      Headers  : out HTTP2.HPACK.Field_List;
      Body_Buf : out HTTP2.Types.Octet_Array;
      Body_Len : out Natural)
     with Pre  => Result.Outcome /= Match_OK
                  and then Body_Buf'Length >= Max_Dispatch_Error_Body_Size,
          Post => Body_Len <= Max_Dispatch_Error_Body_Size
                  and then Body_Len <= Body_Buf'Length
                  and then (if Method = Method_HEAD then Body_Len = 0)
                  and then (if Result.Outcome = Match_Method_Not_Allowed
                            then Headers.Count = 5
                            else Headers.Count = 4);

end HTTP2_Router.Dispatch;
