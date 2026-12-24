--  Serverless HTTP/2 liveness (/healthz) and readiness (/readyz) probe
--  handlers reflecting caller-supplied pool and backend readiness state.

with HTTP2.Types;
with HTTP2.HPACK;
with HTTP2_Router.Types;    use HTTP2_Router.Types;
with HTTP2_Router.Auth;     use HTTP2_Router.Auth;
with HTTP2_Router.Dispatch; use HTTP2_Router.Dispatch;

package HTTP2_Router.Health
  with Pure, SPARK_Mode => On
is
   Liveness_Path        : constant String := "/healthz";
   Readiness_Path       : constant String := "/readyz";
   Max_Health_Body_Size : constant := 256;

   type Readiness_State is record
      Shutting_Down        : Boolean := False;
      Pool_Ready           : Boolean := True;
      Backend_Ready        : Boolean := True;
      Active_Connections   : Natural := 0;
      Max_Connections      : Natural := 0;
      Available_Pool_Slots : Natural := 0;
   end record;

   Default_Readiness : constant Readiness_State :=
     (Shutting_Down        => False,
      Pool_Ready           => True,
      Backend_Ready        => True,
      Active_Connections   => 0,
      Max_Connections      => 0,
      Available_Pool_Slots => 0);

   function Is_Ready (State : Readiness_State) return Boolean is
     (not State.Shutting_Down
      and then State.Pool_Ready
      and then State.Backend_Ready);

   function Liveness_Route return Route_Entry is
     (Make_Route
        (Pattern     => Liveness_Path,
         Methods     => GET_And_HEAD,
         Target      => Target_Health_Live,
         Auth_Policy => Public_Route_Policy));

   function Readiness_Route return Route_Entry is
     (Make_Route
        (Pattern     => Readiness_Path,
         Methods     => GET_And_HEAD,
         Target      => Target_Health_Ready,
         Auth_Policy => Public_Route_Policy));

   --  Liveness probe handler (/healthz): 200 OK for GET/HEAD, 405 otherwise.
   procedure Handle_Liveness
     (Method      : HTTP_Method;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_Health_Body_Size,
          Post => Body_Len <= Max_Health_Body_Size
                  and then Body_Len <= Body_Buf'Length
                  and then (if Method = Method_HEAD then Body_Len = 0),
          Contract_Cases =>
            (Method = Method_GET or else Method = Method_HEAD =>
               HTTP_Status = Status_200_OK and then Headers.Count = 5,
             others =>
               HTTP_Status = Status_405_Method_Not_Allowed
               and then Headers.Count = 6);

   --  Readiness probe handler (/readyz): 200 OK iff GET/HEAD and Is_Ready,
   --  503 Service Unavailable for GET/HEAD when not ready, 405 otherwise.
   procedure Handle_Readiness
     (Method      : HTTP_Method;
      State       : Readiness_State;
      Headers     : out HTTP2.HPACK.Field_List;
      Body_Buf    : out HTTP2.Types.Octet_Array;
      Body_Len    : out Natural;
      HTTP_Status : out HTTP_Status_Code)
     with Pre  => Body_Buf'Length >= Max_Health_Body_Size,
          Post => Body_Len <= Max_Health_Body_Size
                  and then Body_Len <= Body_Buf'Length
                  and then (if Method = Method_HEAD then Body_Len = 0),
          Contract_Cases =>
            ((Method = Method_GET or else Method = Method_HEAD)
               and then Is_Ready (State) =>
               HTTP_Status = Status_200_OK and then Headers.Count = 5,
             (Method = Method_GET or else Method = Method_HEAD)
               and then not Is_Ready (State) =>
               HTTP_Status = Status_503_Service_Unavailable
               and then Headers.Count = 5,
             others =>
               HTTP_Status = Status_405_Method_Not_Allowed
               and then Headers.Count = 6);

end HTTP2_Router.Health;
