--  Golden path - Ada / AWS (Ada Web Server), deep contract v2 (B268). Runnable, ephemeral, extendable; scaffold FROM
--  it: scripts/new-service.sh ada/aws <your-service>.
--
--  The process: startup refuses a bad configuration (C6); the store opens before serving; SIGTERM drains (C8).
--  AWS.Server.Shutdown does NOT drain: it shuts the socket of every slot that is not closed, a request mid-response
--  included (AWS 25.2, Get_For_Shutdown), so the stop waits until no request is in flight before calling it, then the
--  store closes.
with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Text_IO;

with AWS.Config;
with AWS.Config.Set;
with AWS.Dispatchers;
with AWS.Server;

with Golden.App;
with Golden.Http;
with Golden.Settings;
with Golden.Signals;
with Golden.Stores;

procedure Server is
   Rt   : aliased Golden.App.Runtime;
   Web  : AWS.Server.HTTP;
   Cfg  : AWS.Config.Object := AWS.Config.Get_Current;
   Port : Positive;
begin
   begin
      Rt.Settings := Golden.Settings.From_Env;
      Port := Golden.Settings.Port_From_Env;
      Rt.Store := Golden.Stores.Store_From_Env;
   exception
      when E : Golden.Settings.Config_Error =>
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "{""event"":""startup_refused"",""error"":"
                               & Golden.Http.Json_String (Ada.Exceptions.Exception_Message (E)) & "}");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
   end;
   Rt.Test_Routes := Ada.Environment_Variables.Exists ("GOLDEN_TEST_ROUTES")
     and then Ada.Environment_Variables.Value ("GOLDEN_TEST_ROUTES") = "1";

   Golden.App.Open (Rt);
   AWS.Config.Set.Server_Name (Cfg, Golden.Service_Name);
   AWS.Config.Set.Server_Port (Cfg, Port);
   AWS.Config.Set.Max_Connection (Cfg, 16);
   AWS.Server.Start (Web, Golden.App.Dispatcher'(AWS.Dispatchers.Handler with Rt => Rt'Unchecked_Access), Cfg);
   Rt.Log ("{""event"":""started"",""service"":" & Golden.Http.Json_String (Golden.Service_Name) & "}");

   Golden.Signals.Stop.Wait;
   Golden.App.Draining (Rt);
   while Rt.State.In_Flight > 0 loop
      delay 0.05;
   end loop;
   AWS.Server.Shutdown (Web);
   Golden.App.Close (Rt);
   Rt.Log ("{""event"":""store_closed""}");
end Server;
