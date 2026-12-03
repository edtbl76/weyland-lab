with AUnit.Test_Suites; use AUnit.Test_Suites;

with Contract_Tests;
with Process_Tests;
with Selfcheck_Tests;
with Test_Config;

function Golden_Suite return Access_Test_Suite is
   Result : constant Access_Test_Suite := New_Suite;
   Contract  : constant Contract_Tests.Test_Access := new Contract_Tests.Test;
   Processes : constant Process_Tests.Test_Access := new Process_Tests.Test;
begin
   Result.Add_Test (Contract);
   Result.Add_Test (Processes);
   if Test_Config.Selfcheck then
      Result.Add_Test (Selfcheck_Tests.Test_Access'(new Selfcheck_Tests.Test));
   end if;
   return Result;
end Golden_Suite;
