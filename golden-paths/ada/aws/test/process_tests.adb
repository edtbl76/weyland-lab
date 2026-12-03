with Ada.Command_Line;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces.C;

with AUnit.Assertions; use AUnit.Assertions;

with AWS.Client;
with AWS.Messages;
with AWS.Response;
with GNAT.OS_Lib;
with GNAT.Sockets;

package body Process_Tests is

   use Ada.Strings.Unbounded;
   use type GNAT.OS_Lib.Process_Id;

   function C_Kill (Pid, Sig : Interfaces.C.int) return Interfaces.C.int with Import, Convention => C,
     External_Name => "kill";
   SIGTERM : constant := 15;

   Work : constant String := "/tmp/golden-ada-process-tests";

   function Server_Path return String is
     (Ada.Directories.Compose (Ada.Directories.Containing_Directory (Ada.Command_Line.Command_Name), "server"));

   function Contains (Haystack, Needle : String) return Boolean is (Ada.Strings.Fixed.Index (Haystack, Needle) > 0);

   function Read (Path : String) return String is
      F      : Ada.Text_IO.File_Type;
      Result : Unbounded_String;
   begin
      if not Ada.Directories.Exists (Path) then
         return "";
      end if;
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Result, Ada.Text_IO.Get_Line (F) & ASCII.LF);
      end loop;
      Ada.Text_IO.Close (F);
      return To_String (Result);
   end Read;

   procedure Touch (Path : String) is
      F : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Close (F);
   end Touch;

   function Free_Port return String is
      use GNAT.Sockets;
      S    : Socket_Type;
      Addr : Sock_Addr_Type := (Family_Inet, Inet_Addr ("127.0.0.1"), 0);
   begin
      Create_Socket (S);
      Bind_Socket (S, Addr);
      Addr := Get_Socket_Name (S);
      Close_Socket (S);
      return Ada.Strings.Fixed.Trim (Addr.Port'Image, Ada.Strings.Left);
   end Free_Port;

   No_Args : constant GNAT.OS_Lib.Argument_List (1 .. 0) := [others => null];

   --  Runs the server to completion; its exit code, its output in Log.
   function Run_To_Exit (Log : String) return Integer is
      Success : Boolean;
      Code    : Integer;
   begin
      GNAT.OS_Lib.Spawn (Server_Path, No_Args, Log, Success, Code, Err_To_Out => True);
      return Code;
   end Run_To_Exit;

   procedure Wait_For (Path, Needle : String; What : String) is
   begin
      for I in 1 .. 200 loop
         exit when Contains (Read (Path), Needle);
         delay 0.05;
      end loop;
      Assert (Contains (Read (Path), Needle), What & ": never saw " & Needle & " in " & Read (Path));
   end Wait_For;

   procedure Fresh_Work is
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);
   end Fresh_Work;

   --  C6
   procedure Test_Refuses_Bad_Configuration (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Environment_Variables;
      Log : constant String := Work & "/refusal.log";
   begin
      Fresh_Work;
      Set ("GOLDEN_GREETING", "");
      Assert (Run_To_Exit (Log) = 1, "an empty greeting exits 1: " & Read (Log));
      Assert (Contains (Read (Log), "{""event"":""startup_refused"",""error"":""GOLDEN_GREETING must not be empty""}"),
              "and says why: " & Read (Log));
      Clear ("GOLDEN_GREETING");
      Set ("GOLDEN_DATABASE_URL", "postgresql://db/golden");
      Assert (Run_To_Exit (Log) = 1, "a backend this build lacks exits 1: " & Read (Log));
      Assert (Contains (Read (Log), "(missing: postgres)"), "and names it: " & Read (Log));
      Clear ("GOLDEN_DATABASE_URL");
   end Test_Refuses_Bad_Configuration;

   --  C8: serve, then SIGTERM: exit 0 with the store closed
   procedure Test_Stops_On_Sigterm (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Log     : constant String := Work & "/stop.log";
      Port    : constant String := Free_Port;
      Pid     : GNAT.OS_Lib.Process_Id;
      Done    : GNAT.OS_Lib.Process_Id;
      Success : Boolean;
   begin
      Fresh_Work;
      Ada.Environment_Variables.Set ("PORT", Port);
      Pid := GNAT.OS_Lib.Non_Blocking_Spawn (Server_Path, No_Args, Log, Err_To_Out => True);
      Ada.Environment_Variables.Clear ("PORT");
      Wait_For (Log, """event"":""started""", "start");
      Assert (Contains (AWS.Response.Message_Body (AWS.Client.Get ("http://127.0.0.1:" & Port & "/health")), "ok"),
              "it serves");
      Assert (Integer (C_Kill (Interfaces.C.int (GNAT.OS_Lib.Pid_To_Integer (Pid)), SIGTERM)) = 0, "SIGTERM sent");
      GNAT.OS_Lib.Wait_Process (Done, Success);
      Assert (Done = Pid and then Success, "SIGTERM exits 0: " & Read (Log));
      Assert (Contains (Read (Log), "{""event"":""store_closed""}"), "the store closes: " & Read (Log));
   end Test_Stops_On_Sigterm;

   procedure Wait_Exists (Path : String; What : String) is
   begin
      for I in 1 .. 200 loop
         exit when Ada.Directories.Exists (Path);
         delay 0.05;
      end loop;
      Assert (Ada.Directories.Exists (Path), What & ": " & Path & " never appeared");
   end Wait_Exists;

   --  C8: a request in flight when SIGTERM arrives completes before the store closes
   procedure Test_Drains_In_Flight (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Environment_Variables;
      Log     : constant String := Work & "/drain.log";
      Gate    : constant String := Work & "/gate";
      Port    : constant String := Free_Port;
      Pid     : GNAT.OS_Lib.Process_Id;
      Done    : GNAT.OS_Lib.Process_Id;
      Success : Boolean;
      Code    : Natural;
      Text    : Unbounded_String;
   begin
      Fresh_Work;
      Ada.Directories.Create_Path (Gate);
      Set ("PORT", Port);
      Set ("GOLDEN_TEST_ROUTES", "1");
      Set ("GOLDEN_SLOW_GATE", Gate);
      Pid := GNAT.OS_Lib.Non_Blocking_Spawn (Server_Path, No_Args, Log, Err_To_Out => True);
      Clear ("PORT");
      Clear ("GOLDEN_TEST_ROUTES");
      Clear ("GOLDEN_SLOW_GATE");
      Wait_For (Log, """event"":""started""", "start");
      declare
         --  starts here, once the server is up. The request is in the body's statements, not its declarations: a
         --  task's declarations elaborate during its activation, and the parent waits at `begin` until activation
         --  completes, so a GET there would block this test until the request it is about to release returned.
         task Slow is
            entry Result (Code : out Natural; Text : out Unbounded_String);
         end Slow;

         task body Slow is
            R : AWS.Response.Data;
         begin
            R := AWS.Client.Get ("http://127.0.0.1:" & Port & "/slow", Timeouts => AWS.Client.Timeouts (Each => 30.0));
            select
               accept Result (Code : out Natural; Text : out Unbounded_String) do
                  Code := Natural'Value (AWS.Messages.Image (AWS.Response.Status_Code (R)));
                  Text := To_Unbounded_String (AWS.Response.Message_Body (R));
               end Result;
            or
               terminate;   --  a failed assertion leaves the block without asking
            end select;
         end Slow;
      begin
         Wait_Exists (Gate & "/entered", "the slow request");
         Assert (Integer (C_Kill (Interfaces.C.int (GNAT.OS_Lib.Pid_To_Integer (Pid)), SIGTERM)) = 0, "SIGTERM sent");
         delay 0.5;
         Assert (not Contains (Read (Log), "store_closed"), "the store stays open while a request is in flight");
         Touch (Gate & "/release");
         Slow.Result (Code, Text);
      exception
         when others =>
            --  free the request (the block waits for Slow to finish before it can leave) and the server, then fail
            Touch (Gate & "/release");
            GNAT.OS_Lib.Kill (Pid, Hard_Kill => True);
            raise;
      end;
      Assert (Code = 200 and then Contains (To_String (Text), "{""done"":true}"),
              "the in-flight request completes:" & Code'Image & " " & To_String (Text));
      GNAT.OS_Lib.Wait_Process (Done, Success);
      Assert (Done = Pid and then Success, "then exits 0: " & Read (Log));
      Assert (Ada.Strings.Fixed.Index (Read (Log), "store_closed") > Ada.Strings.Fixed.Index (Read (Log), "/slow"),
              "the store closes after the request is answered: " & Read (Log));
   end Test_Drains_In_Flight;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Refuses_Bad_Configuration'Access, "C6 startup refuses bad configuration");
      Register_Routine (T, Test_Stops_On_Sigterm'Access, "C8 SIGTERM stops it and closes the store");
      Register_Routine (T, Test_Drains_In_Flight'Access, "C8 SIGTERM drains a request in flight");
   end Register_Tests;

   overriding function Name (T : Test) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Golden Ada/AWS deep contract v2 (the server process)");
   end Name;

end Process_Tests;
