with Ada.Environment_Variables;
with Ada.Strings.Fixed;

package body Golden.Settings is

   use Ada.Environment_Variables;

   function From_Env return Settings_Type is
      Greeting : constant String := (if Exists ("GOLDEN_GREETING") then Value ("GOLDEN_GREETING") else Default_Greeting);
   begin
      if Ada.Strings.Fixed.Trim (Greeting, Ada.Strings.Both) = "" then
         raise Config_Error with Empty_Greeting;
      end if;
      return (Greeting => Ada.Strings.Unbounded.To_Unbounded_String (Greeting));
   end From_Env;

   function Port_From_Env return Positive is
      Raw : constant String := (if Exists ("PORT") then Value ("PORT") else "8080");
   begin
      if Raw'Length in 1 .. 5 and then (for all C of Raw => C in '0' .. '9') and then Natural'Value (Raw) in 1 .. 65535
      then
         return Natural'Value (Raw);
      end if;
      raise Config_Error with Bad_Port;
   end Port_From_Env;

end Golden.Settings;
