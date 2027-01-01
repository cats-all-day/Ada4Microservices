--  Implementation of HTTP2_Router.Dispatch.

package body HTTP2_Router.Dispatch
  with SPARK_Mode => On
is
   Not_Found_Body : constant String := "{""error"":""not_found""}";
   Method_NA_Body : constant String := "{""error"":""method_not_allowed""}";
   URI_Long_Body  : constant String := "{""error"":""uri_too_long""}";

   procedure Add_Route
     (Table      : in out Route_Table;
      Entry_Item : Route_Entry;
      OK         : out Boolean)
   is
   begin
      if Table.Count = Max_Routes then
         OK := False;
         return;
      end if;
      Table.Count := Table.Count + 1;
      Table.Entries (Table.Count) := Entry_Item;
      OK := True;
   end Add_Route;

   procedure Match_Route
     (Table         : Route_Table;
      Method        : HTTP_Method;
      Path          : Bounded_Path;
      Path_Too_Long : Boolean;
      Result        : out Match_Result)
   is
      Path_Hit : Boolean    := False;
      Allowed  : Method_Set := No_Methods;
   begin
      Result :=
        (Outcome             => Match_Not_Found,
         HTTP_Status         => Status_404_Not_Found,
         Matched_Index       => 0,
         Target              => Target_None,
         Handler             => No_Handler,
         Max_Body_Bytes      => Max_Request_Body_Size,
         Stream_Inbound_Body => False,
         Allowed_Methods     => No_Methods,
         Auth_Policy         => Default_Deny_Policy,
         Pipeline            => Default_Route_Pipeline,
         Params              => Empty_Path_Params);

      if Path_Too_Long then
         Result.Outcome     := Match_URI_Too_Long;
         Result.HTTP_Status := Status_414_URI_Too_Long;
         return;
      end if;

      for I in 1 .. Table.Count loop
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 =>
              not Route_Matches_Request (Table.Entries (J), Method, Path));
         pragma Loop_Invariant
           (Path_Hit =
              (for some J in 1 .. I - 1 =>
                 Path_Matches_Route
                   (Table.Entries (J).Pattern,
                    Table.Entries (J).Match_Kind,
                    Path)));
         pragma Loop_Invariant
           (for all M in Standard_Method =>
              Allowed (M) =
                (for some J in 1 .. I - 1 =>
                   Path_Matches_Route
                     (Table.Entries (J).Pattern,
                      Table.Entries (J).Match_Kind,
                      Path)
                   and then Table.Entries (J).Methods (M)));

         declare
            Item : Route_Entry renames Table.Entries (I);
         begin
            if Path_Matches_Route (Item.Pattern, Item.Match_Kind, Path) then
               Path_Hit := True;
               Allowed  := Union_Methods (Allowed, Item.Methods);
               if Allows_Method (Item.Methods, Method) then
                  declare
                     Extracted : Path_Params := Empty_Path_Params;
                     Ignored   : Boolean;
                  begin
                     if Item.Match_Kind = Match_Template then
                        Extract_Path_Params
                          (Item.Pattern, Path, Extracted, Ignored);
                     end if;
                     Result :=
                       (Outcome             => Match_OK,
                        HTTP_Status         => Status_200_OK,
                        Matched_Index       => I,
                        Target              => Item.Target,
                        Handler             => Item.Handler,
                        Max_Body_Bytes      => Item.Max_Body_Bytes,
                        Stream_Inbound_Body => Item.Stream_Inbound_Body,
                        Allowed_Methods     => Item.Methods,
                        Auth_Policy         => Item.Auth_Policy,
                        Pipeline            => Item.Pipeline,
                        Params              => Extracted);
                  end;
                  return;
               end if;
            end if;
         end;
      end loop;

      if Path_Hit then
         Result :=
           (Outcome             => Match_Method_Not_Allowed,
            HTTP_Status         => Status_405_Method_Not_Allowed,
            Matched_Index       => 0,
            Target              => Target_None,
            Handler             => No_Handler,
            Max_Body_Bytes      => Max_Request_Body_Size,
            Stream_Inbound_Body => False,
            Allowed_Methods     => Allowed,
            Auth_Policy         => Default_Deny_Policy,
            Pipeline            => Default_Route_Pipeline,
            Params              => Empty_Path_Params);
      end if;
   end Match_Route;

   procedure Match_Request_Head
     (Table  : Route_Table;
      Head   : Request_Head;
      Result : out Match_Result)
   is
   begin
      Match_Route (Table, Head.Method, Head.Path, Head.Path_Too_Long, Result);
   end Match_Request_Head;

   procedure Authorize_Match
     (Match     : Match_Result;
      Principal : Authenticated_Principal;
      Decision  : out Auth_Decision)
   is
   begin
      Evaluate_Route_Auth (Match.Auth_Policy, Principal, Decision);
   end Authorize_Match;

   procedure Build_Dispatch_Error_Response
     (Result   : Match_Result;
      Method   : HTTP_Method;
      Headers  : out HTTP2.HPACK.Field_List;
      Body_Buf : out HTTP2.Types.Octet_Array;
      Body_Len : out Natural)
   is
   begin
      Body_Buf := [others => 0];
      case Result.Outcome is
         when Match_Method_Not_Allowed =>
            Build_Method_Not_Allowed_Headers
              (Result.Allowed_Methods,
               Content_Type_JSON,
               Interfaces.Unsigned_64 (Method_NA_Body'Length),
               Headers);
            if Method = Method_HEAD then
               Body_Len := 0;
            else
               Copy_String_To_HTTP2 (Method_NA_Body, Body_Buf);
               Body_Len := Method_NA_Body'Length;
            end if;

         when Match_URI_Too_Long =>
            Build_Basic_Response_Headers
              (Status_414_URI_Too_Long,
               Content_Type_JSON,
               Interfaces.Unsigned_64 (URI_Long_Body'Length),
               Headers);
            if Method = Method_HEAD then
               Body_Len := 0;
            else
               Copy_String_To_HTTP2 (URI_Long_Body, Body_Buf);
               Body_Len := URI_Long_Body'Length;
            end if;

         when Match_Not_Found | Match_OK =>
            Build_Basic_Response_Headers
              (Status_404_Not_Found,
               Content_Type_JSON,
               Interfaces.Unsigned_64 (Not_Found_Body'Length),
               Headers);
            if Method = Method_HEAD then
               Body_Len := 0;
            else
               Copy_String_To_HTTP2 (Not_Found_Body, Body_Buf);
               Body_Len := Not_Found_Body'Length;
            end if;
      end case;
   end Build_Dispatch_Error_Response;

end HTTP2_Router.Dispatch;
