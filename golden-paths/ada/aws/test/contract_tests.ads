with AUnit;
with AUnit.Test_Cases;

--  Deep contract v2 in-process (C9): AWS serves the dispatcher on a free port with this suite's own Runtime, and
--  AWS.Client drives it (AWS has no mock request API, so the test client is its real one). One test per row and rule.
package Contract_Tests is

   type Test is new AUnit.Test_Cases.Test_Case with null record;
   type Test_Access is access all Test;

   overriding procedure Register_Tests (T : in out Test);
   overriding function Name (T : Test) return AUnit.Message_String;
   overriding procedure Set_Up_Case (T : in out Test);
   overriding procedure Tear_Down_Case (T : in out Test);

end Contract_Tests;
