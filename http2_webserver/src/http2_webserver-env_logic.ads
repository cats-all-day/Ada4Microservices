--  Pure SPARK Gold environment-variable and CLI-option parsing/application
--  logic extracted from HTTP2_Webserver.Env.

with HTTP2_Webserver.Config;

package HTTP2_Webserver.Env_Logic
  with Pure, SPARK_Mode => On
is
   type Env_Error_Kind is
     (Env_OK,
      Err_Invalid_Length,
      Err_Invalid_Value,
      Err_Unknown_Option);

   procedure Apply_Env_Var
     (Cfg   : in out HTTP2_Webserver.Config.Runtime_Config;
      Name  : String;
      Value : String;
      Err   : out Env_Error_Kind)
     with Global => null;

   procedure Apply_CLI_Option
     (Cfg   : in out HTTP2_Webserver.Config.Runtime_Config;
      Arg   : String;
      Value : String;
      Err   : out Env_Error_Kind)
     with Global => null;

end HTTP2_Webserver.Env_Logic;
