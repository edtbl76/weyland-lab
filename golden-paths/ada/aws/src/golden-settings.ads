--  C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves.
with Ada.Strings.Unbounded;

package Golden.Settings is

   Config_Error : exception;
   --  Raised with the reason as its message; the server prints it and exits 1.

   Default_Greeting : constant String := "hello, weyland";
   Empty_Greeting   : constant String := "GOLDEN_GREETING must not be empty";
   Bad_Port         : constant String := "PORT must be an integer between 1 and 65535";

   type Settings_Type is record
      Greeting : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function From_Env return Settings_Type;
   --  GOLDEN_GREETING: the default when unset; empty (or only spaces) is a Config_Error.

   function Port_From_Env return Positive;
   --  PORT: 8080 when unset; anything but 1-65535 is a Config_Error.

end Golden.Settings;
