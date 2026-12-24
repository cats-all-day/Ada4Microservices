--  Implementation of HTTP2_Router.Pipeline chain builders.

package body HTTP2_Router.Pipeline
  with SPARK_Mode => On
is
   procedure Add_Before_Auth_Step
     (Chain : in out Before_Auth_Chain;
      Step  : Middleware_Step_ID;
      OK    : out Boolean)
   is
   begin
      if Chain.Count = Max_Before_Auth_Steps then
         OK := False;
         return;
      end if;
      Chain.Count := Chain.Count + 1;
      Chain.Steps (Chain.Count) := Step;
      OK := True;
   end Add_Before_Auth_Step;

   procedure Add_After_Auth_Step
     (Chain : in out After_Auth_Chain;
      Step  : Middleware_Step_ID;
      OK    : out Boolean)
   is
   begin
      if Chain.Count = Max_After_Auth_Steps then
         OK := False;
         return;
      end if;
      Chain.Count := Chain.Count + 1;
      Chain.Steps (Chain.Count) := Step;
      OK := True;
   end Add_After_Auth_Step;

end HTTP2_Router.Pipeline;
