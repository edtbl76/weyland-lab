with AUnit;
with AUnit.Test_Cases;

--  Deep contract v2 against the built server, as a process (C6's refusal, C8's signal and drain): what in-process
--  tests cannot show.
package Process_Tests is

   type Test is new AUnit.Test_Cases.Test_Case with null record;
   type Test_Access is access all Test;

   overriding procedure Register_Tests (T : in out Test);
   overriding function Name (T : Test) return AUnit.Message_String;

end Process_Tests;
