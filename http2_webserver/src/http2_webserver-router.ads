--  HTTP/2 request routing and static/echo response generation.

with HTTP2.Types; use HTTP2.Types;
with HTTP2.HPACK; use HTTP2.HPACK;

package HTTP2_Webserver.Router
  with Pure, SPARK_Mode => On
is
   type Route_Kind is
     (Route_Index,
      Route_Health,
      Route_Echo,
      Route_Options,
      Route_Not_Found);

   type Request_Summary is record
      Route      : Route_Kind := Route_Not_Found;
      Is_Head    : Boolean    := False;
      Is_Connect : Boolean    := False;
   end record;

   Max_Static_Body_Size : constant := 64;
   Index_Body_Len       : constant := 31;
   Health_Body_Len      : constant := 3;
   Not_Found_Body_Len   : constant := 10;

   function Static_Body_Length (Kind : Route_Kind) return Natural is
     (case Kind is
        when Route_Index     => Index_Body_Len,
        when Route_Health    => Health_Body_Len,
        when Route_Not_Found => Not_Found_Body_Len,
        when Route_Echo | Route_Options => 0)
     with Post => Static_Body_Length'Result <= Max_Static_Body_Size;

   procedure Classify_Request
     (Fields  : Field_List;
      Summary : out Request_Summary);

   procedure Format_Decimal
     (Value   : Natural;
      Output  : out Octet_Array;
      Out_Len : out Natural)
     with Pre  => Output'Length >= 12,
          Post => Out_Len in 1 .. 11 and then Out_Len <= Output'Length;

   procedure Build_Response_Headers
     (Kind     : Route_Kind;
      Body_Len : Natural;
      Fields   : out Field_List)
     with Post => Fields.Count = 4;

   procedure Copy_Static_Body_Chunk
     (Kind   : Route_Kind;
      Offset : Natural;
      Length : Natural;
      Output : out Octet_Array)
     with Pre => Offset <= Static_Body_Length (Kind)
                 and then Length <= Static_Body_Length (Kind) - Offset
                 and then Output'Length >= Length;

end HTTP2_Webserver.Router;
