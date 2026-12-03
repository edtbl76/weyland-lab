--  The integration tier's TAP program (B268), run by scripts/ci/golden-integration.sh ada against a real Postgres:
--  the migration lock, a store that survives a reopen, eight replicas opening at once, and the service's own handler on
--  Postgres. Exit 0 only when every check held.
with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with AWS.Client;
with AWS.Config;
with AWS.Config.Set;
with AWS.Dispatchers;
with AWS.Response;
with AWS.Server;
with AWS.Server.Status;
with GNATCOLL.SQL.Exec;
with GNATCOLL.SQL.Postgres;

with Golden.App;
with Golden.Settings;
with Golden.Stores;
with PgStore;

procedure Items_Backends is

   use Ada.Strings.Unbounded;
   use Ada.Text_IO;

   Number, Failed : Natural := 0;

   procedure Ok (Cond : Boolean; Name : String; Detail : String := "") is
   begin
      Number := Number + 1;
      Put_Line ((if Cond then "ok " else "not ok ") & Ada.Strings.Fixed.Trim (Number'Image, Ada.Strings.Left)
                & " - " & Name);
      if not Cond then
         Failed := Failed + 1;
         if Detail /= "" then
            Put_Line ("# " & Detail);
         end if;
      end if;
   end Ok;

   function Store_Of (URL : String) return Golden.Stores.Item_Store_Access is
   begin
      Ada.Environment_Variables.Set ("GOLDEN_DATABASE_URL", URL);
      return Golden.Stores.Store_From_Env;
   end Store_Of;

   Database : constant String :=
     (if Ada.Environment_Variables.Exists ("GOLDEN_DATABASE_URL") then Ada.Environment_Variables.Value ("GOLDEN_DATABASE_URL")
      else "");

   Shared_Lock : String := "113728257549678";   --  a variable: the comparison is made at run time
   pragma Warnings (Off, Shared_Lock);   --  (never assigned again, on purpose)

   function Error_Text (E : Ada.Exceptions.Exception_Occurrence) return String is
     (Ada.Exceptions.Exception_Name (E) & ": " & Ada.Exceptions.Exception_Message (E));

begin
   if Database = "" then
      Put_Line ("Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is "
                & "never 'passed')");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Golden.Stores.Register_Postgres_Store (PgStore.Make'Access);

   --  the shared decimal form, parsed at run time (a comparison of two literals would be decided by the compiler)
   Ok (Long_Long_Integer'Value (Shared_Lock) = PgStore.Migration_Lock,
       "the migration takes the same advisory lock as every other ecosystem");

   declare
      Store, Again : Golden.Stores.Item_Store_Access;
      Made, Got    : Golden.Stores.Item;
      Found        : Boolean;
      Tags         : Golden.Stores.String_Vectors.Vector;
      use type Golden.Stores.Item;
   begin
      Tags.Append ("x");
      Store := Store_Of (Database);
      Store.Open;
      Store.Create ("pg-item", Tags, Made);
      Again := Store_Of (Database);
      Again.Open;
      Again.Get (Made.Id, Found, Got);
      Store.Close;
      Again.Close;
      Ok (Found and then Got = Made, "Postgres stores items across a reopen", "read back: " & To_String (Got.Name));
   exception
      when E : others => Ok (False, "Postgres stores items across a reopen", Error_Text (E));
   end;

   --  Replicas open the store at the same moment: proven on a database of its own (the race starts from no table),
   --  eight opens at once, each on its own connection and task. CREATE TABLE IF NOT EXISTS alone fails one opener
   --  (23505 / 42P07); the advisory lock serialises them.
   declare
      use GNATCOLL.SQL.Exec;
      Slash : constant Natural := Ada.Strings.Fixed.Index (Database, "/", Ada.Strings.Backward);
      Race  : constant String := Database (Database'First .. Slash) & "golden_race_ada";
      Admin : Database_Connection;
      Errors : Unbounded_String;

      protected Collected is
         procedure Add (Text : String);
         function All_Errors return Unbounded_String;
      private
         Text_So_Far : Unbounded_String;
      end Collected;

      protected body Collected is
         procedure Add (Text : String) is
         begin
            Append (Text_So_Far, Text & "; ");
         end Add;

         function All_Errors return Unbounded_String is (Text_So_Far);
      end Collected;

      procedure Admin_Run (SQL : String) is
      begin
         Execute (Admin, SQL);
         if not Success (Admin) then
            raise PgStore.Store_Error with SQL & ": " & Last_Error_Message (Admin);
         end if;
      end Admin_Run;
   begin
      --  the admin connection: the same server, autocommit (CREATE DATABASE cannot run in a transaction)
      declare
         Parts : constant String := Database (Ada.Strings.Fixed.Index (Database, "://") + 3 .. Slash - 1);
         At_Pos : constant Natural := Ada.Strings.Fixed.Index (Parts, "@", Ada.Strings.Backward);
         Auth : constant String := Parts (Parts'First .. At_Pos - 1);
         Server : constant String := Parts (At_Pos + 1 .. Parts'Last);
         Sep : constant Natural := Ada.Strings.Fixed.Index (Auth, ":");
         Colon : constant Natural := Ada.Strings.Fixed.Index (Server, ":");
         Descr : constant Database_Description := GNATCOLL.SQL.Postgres.Setup
           (Database => Database (Slash + 1 .. Database'Last),
            User     => (if Sep = 0 then Auth else Auth (Auth'First .. Sep - 1)),
            Password => (if Sep = 0 then "" else Auth (Sep + 1 .. Auth'Last)),
            Host     => (if Colon = 0 then Server else Server (Server'First .. Colon - 1)),
            Port     => (if Colon = 0 then -1 else Integer'Value (Server (Colon + 1 .. Server'Last))),
            SSL      => GNATCOLL.SQL.Postgres.Disable);
      begin
         Admin := Descr.Build_Connection;
      end;
      Automatic_Transactions (Admin, False);
      Admin_Run ("SET client_min_messages TO warning");
      --  a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
      Admin_Run ("DROP DATABASE IF EXISTS golden_race_ada WITH (FORCE)");
      Admin_Run ("CREATE DATABASE golden_race_ada");
      declare
         task type Opener;
         task body Opener is
            S : Golden.Stores.Item_Store_Access;
         begin
            S := PgStore.Make (Race);
            S.Open;
            S.Close;
         exception
            when E : others => Collected.Add (Error_Text (E));
         end Opener;
         Openers : array (1 .. 8) of Opener;
         pragma Unreferenced (Openers);
      begin
         null;   --  the block waits here until all eight have finished
      end;
      Errors := Collected.All_Errors;
      Admin_Run ("DROP DATABASE IF EXISTS golden_race_ada WITH (FORCE)");
      Free (Admin);
      Ok (Length (Errors) = 0, "concurrent opens migrate the table once", To_String (Errors));
   exception
      when E : others => Ok (False, "concurrent opens migrate the table once", Error_Text (E));
   end;

   --  This path's own application on Postgres: an item created through it is read back through a NEW runtime on a NEW
   --  store, so the handler is on the database, not on memory.
   declare
      Made_Body, Got_Body : Unbounded_String;

      procedure Quiet (Line : String) is null;

      function Serve (Call : access function (Base : String) return String) return String is
         Rt  : aliased Golden.App.Runtime;
         Web : AWS.Server.HTTP;
         Cfg : AWS.Config.Object := AWS.Config.Get_Current;
      begin
         Rt.Settings := Golden.Settings.From_Env;
         Rt.Store := Store_Of (Database);
         Rt.Log := Quiet'Unrestricted_Access;
         Golden.App.Open (Rt);
         AWS.Config.Set.Server_Port (Cfg, 0);
         AWS.Config.Set.Server_Host (Cfg, "127.0.0.1");
         AWS.Server.Start (Web, Golden.App.Dispatcher'(AWS.Dispatchers.Handler with Rt => Rt'Unchecked_Access), Cfg);
         declare
            Result : constant String := Call ("http://127.0.0.1:" & Ada.Strings.Fixed.Trim
                                                (AWS.Server.Status.Port (Web)'Image, Ada.Strings.Left));
         begin
            AWS.Server.Shutdown (Web);
            Golden.App.Close (Rt);
            return Result;
         end;
      end Serve;

      function Create (Base : String) return String is
        (AWS.Response.Message_Body (AWS.Client.Post (Base & "/items", "{""name"":""api-postgres"",""tags"":[""it""]}",
                                                       Content_Type => "application/json")));

      function Id_Of (Json : String) return String is
         From : constant Natural := Ada.Strings.Fixed.Index (Json, """id"":") + 5;
      begin
         return Json (From .. Ada.Strings.Fixed.Index (Json, ",", From) - 1);
      end Id_Of;
   begin
      Made_Body := To_Unbounded_String (Serve (Create'Access));
      declare
         Id : constant String := Id_Of (To_String (Made_Body));
         function Read_Back (Base : String) return String is
           (AWS.Response.Message_Body (AWS.Client.Get (Base & "/items/" & Id)));
      begin
         Got_Body := To_Unbounded_String (Serve (Read_Back'Access));
      end;
      Ok (Got_Body = Made_Body and then Ada.Strings.Fixed.Index (To_String (Got_Body), """name"":""api-postgres""") > 0,
          "the handler on Postgres", "created " & To_String (Made_Body) & ", read back " & To_String (Got_Body));
   exception
      when E : others => Ok (False, "the handler on Postgres", Error_Text (E));
   end;

   Put_Line ("1.." & Ada.Strings.Fixed.Trim (Number'Image, Ada.Strings.Left));
   Ada.Command_Line.Set_Exit_Status (if Failed = 0 then Ada.Command_Line.Success else Ada.Command_Line.Failure);
end Items_Backends;
