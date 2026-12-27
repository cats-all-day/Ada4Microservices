--  Pure SPARK Gold path-parameter template matching/extraction (e.g.
--  "/api/items/:id") and key=value query-parameter parsing on top of
--  HTTP2_Router.Types.Request_Head.Query.

with Interfaces;
with HTTP2.Types;
with HTTP2_Router.Types; use HTTP2_Router.Types;

package HTTP2_Router.Params
  with Pure, SPARK_Mode => On
is
   use type Interfaces.Unsigned_8;

   Max_Path_Params        : constant := 8;
   Max_Query_Params       : constant := 16;
   Max_Param_Name_Length  : constant := 32;
   Max_Param_Value_Length : constant := 128;

   subtype Param_Name_Len_Type is Natural range 0 .. Max_Param_Name_Length;
   subtype Param_Name_Index is Positive range 1 .. Max_Param_Name_Length;
   subtype Param_Name_Buffer is HTTP2.Types.Octet_Array (Param_Name_Index);

   subtype Param_Value_Len_Type is Natural range 0 .. Max_Param_Value_Length;
   subtype Param_Value_Index is Positive range 1 .. Max_Param_Value_Length;
   subtype Param_Value_Buffer is HTTP2.Types.Octet_Array (Param_Value_Index);

   type Bounded_Param_Name is record
      Data   : Param_Name_Buffer   := [others => 0];
      Length : Param_Name_Len_Type := 0;
   end record;

   Empty_Param_Name : constant Bounded_Param_Name :=
     (Data => [others => 0], Length => 0);

   type Bounded_Param_Value is record
      Data   : Param_Value_Buffer   := [others => 0];
      Length : Param_Value_Len_Type := 0;
   end record;

   Empty_Param_Value : constant Bounded_Param_Value :=
     (Data => [others => 0], Length => 0);

   function Param_Value_To_String (V : Bounded_Param_Value) return String
     with Post => Param_Value_To_String'Result'First = 1
                  and then Param_Value_To_String'Result'Length = V.Length;

   function Param_Name_Equals
     (N : Bounded_Param_Name;
      S : String) return Boolean
   is (N.Length = S'Length
       and then
         (for all I in 1 .. N.Length =>
            N.Data (I) =
              HTTP2.Types.Octet (Character'Pos (S (S'First + (I - 1))))));

   function Param_Value_Equals
     (V : Bounded_Param_Value;
      S : String) return Boolean
   is (V.Length = S'Length
       and then
         (for all I in 1 .. V.Length =>
            V.Data (I) =
              HTTP2.Types.Octet (Character'Pos (S (S'First + (I - 1))))));

   subtype Path_Param_Index is Positive range 1 .. Max_Path_Params;
   subtype Path_Param_Count is Natural range 0 .. Max_Path_Params;

   type Path_Param is record
      Name  : Bounded_Param_Name  := Empty_Param_Name;
      Value : Bounded_Param_Value := Empty_Param_Value;
   end record;

   Empty_Path_Param : constant Path_Param :=
     (Name  => (Data => [others => 0], Length => 0),
      Value => (Data => [others => 0], Length => 0));

   type Path_Param_Array is array (Path_Param_Index) of Path_Param;

   type Path_Params is record
      Items : Path_Param_Array := [others => Empty_Path_Param];
      Count : Path_Param_Count := 0;
   end record;

   Empty_Path_Params : constant Path_Params :=
     (Items =>
        [others =>
           (Name  => (Data => [others => 0], Length => 0),
            Value => (Data => [others => 0], Length => 0))],
      Count => 0);

   --  Segment-by-segment template matching:
   --  - Pattern segments starting with ':' (length >= 2) capture any non-empty
   --    path segment (up to Max_Param_Value_Length bytes, <= Max_Path_Params).
   --  - Literal segments must match byte-for-byte.
   function Path_Matches_Template
     (Pattern : Bounded_Path;
      Path    : Bounded_Path) return Boolean;

   procedure Extract_Path_Params
     (Pattern : Bounded_Path;
      Path    : Bounded_Path;
      Params  : out Path_Params;
      Matched : out Boolean);

   procedure Find_Path_Param
     (Params : Path_Params;
      Name   : String;
      Value  : out Bounded_Param_Value;
      Found  : out Boolean);

   procedure Parse_Path_Param_Int64
     (Params : Path_Params;
      Name   : String;
      Value  : out Interfaces.Integer_64;
      Found  : out Boolean;
      Valid  : out Boolean);

   --  Query parameter parsing ("key=value&k2=v2") with RFC 3986 %XX decoding.
   subtype Query_Param_Index is Positive range 1 .. Max_Query_Params;
   subtype Query_Param_Count is Natural range 0 .. Max_Query_Params;

   type Query_Param is record
      Key   : Bounded_Param_Name  := Empty_Param_Name;
      Value : Bounded_Param_Value := Empty_Param_Value;
   end record;

   Empty_Query_Param : constant Query_Param :=
     (Key   => (Data => [others => 0], Length => 0),
      Value => (Data => [others => 0], Length => 0));

   type Query_Param_Array is array (Query_Param_Index) of Query_Param;

   type Query_Params is record
      Items : Query_Param_Array := [others => Empty_Query_Param];
      Count : Query_Param_Count := 0;
   end record;

   Empty_Query_Params : constant Query_Params :=
     (Items =>
        [others =>
           (Key   => (Data => [others => 0], Length => 0),
            Value => (Data => [others => 0], Length => 0))],
      Count => 0);

   procedure Parse_Query_Params
     (Query     : Bounded_Path;
      Params    : out Query_Params;
      Truncated : out Boolean);

   procedure Parse_Request_Query
     (Head      : Request_Head;
      Params    : out Query_Params;
      Truncated : out Boolean);

   procedure Find_Query_Param
     (Params : Query_Params;
      Key    : String;
      Value  : out Bounded_Param_Value;
      Found  : out Boolean);

   procedure Find_Query_Int64
     (Params : Query_Params;
      Key    : String;
      Value  : out Interfaces.Integer_64;
      Found  : out Boolean;
      Valid  : out Boolean);

   procedure Find_Query_Boolean
     (Params : Query_Params;
      Key    : String;
      Value  : out Boolean;
      Found  : out Boolean;
      Valid  : out Boolean);

end HTTP2_Router.Params;
