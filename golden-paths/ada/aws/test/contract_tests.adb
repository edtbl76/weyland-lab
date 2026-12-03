with Ada.Containers.Indefinite_Vectors;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with AUnit.Assertions; use AUnit.Assertions;

with AWS.Client;
with AWS.Config;
with AWS.Config.Set;
with AWS.Dispatchers;
with AWS.Headers;
with AWS.Messages;
with AWS.Response;
with AWS.Server;
with AWS.Server.Status;

with Golden.App;
with Golden.Http;
with Golden.Settings;
with Golden.Stores;

package body Contract_Tests is

   use Ada.Strings.Unbounded;

   package Line_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   protected Captured is
      procedure Add (Line : String);
      function Lines return Line_Vectors.Vector;
   private
      All_Lines : Line_Vectors.Vector;
   end Captured;

   protected body Captured is
      procedure Add (Line : String) is
      begin
         All_Lines.Append (Line);
      end Add;

      function Lines return Line_Vectors.Vector is (All_Lines);
   end Captured;

   procedure Capture (Line : String) is
   begin
      Captured.Add (Line);
   end Capture;

   Store   : aliased Golden.Stores.Memory_Store;
   Rt      : aliased Golden.App.Runtime;
   Web     : AWS.Server.HTTP;
   Base    : Unbounded_String;

   function Contains (Haystack, Needle : String) return Boolean is (Ada.Strings.Fixed.Index (Haystack, Needle) > 0);

   function Logged (Needle : String) return Boolean is
   begin
      for L of Captured.Lines loop
         if Contains (L, Needle) then
            return True;
         end if;
      end loop;
      return False;
   end Logged;

   function URL (Path : String) return String is (To_String (Base) & Path);

   function Get (Path : String; Request_Id : String := "") return AWS.Response.Data is
      H : AWS.Headers.List;
   begin
      if Request_Id /= "" then
         H.Add ("X-Request-ID", Request_Id);
      end if;
      return AWS.Client.Get (URL (Path), Headers => H);
   end Get;

   function Post (Body_Text : String) return AWS.Response.Data is
     (AWS.Client.Post (URL ("/items"), Body_Text, Content_Type => "application/json"));

   function Status (R : AWS.Response.Data) return Natural is
     (Natural'Value (AWS.Messages.Image (AWS.Response.Status_Code (R))));

   function Text (R : AWS.Response.Data) return String is (AWS.Response.Message_Body (R));

   procedure Expect (R : AWS.Response.Data; Code : Natural; Needle : String; What : String) is
   begin
      Assert (Status (R) = Code, What & ": status" & Status (R)'Image & ", wanted" & Code'Image & "; body " & Text (R));
      Assert (Contains (Text (R), Needle), What & ": body " & Text (R) & " lacks " & Needle);
   end Expect;

   --  the id in {"id":N,...}
   function Id_Of (Json : String) return String is
      From : constant Natural := Ada.Strings.Fixed.Index (Json, """id"":") + 5;
      To   : constant Natural := Ada.Strings.Fixed.Index (Json, ",", From);
   begin
      return Json (From .. To - 1);
   end Id_Of;

   overriding procedure Set_Up_Case (T : in out Test) is
      pragma Unreferenced (T);
      Cfg : AWS.Config.Object := AWS.Config.Get_Current;
   begin
      Rt.Settings := (Greeting => To_Unbounded_String ("hi from the tests"));
      Rt.Store := Store'Access;
      Rt.Log := Capture'Access;
      Rt.Test_Routes := True;
      Golden.App.Open (Rt);
      AWS.Config.Set.Server_Port (Cfg, 0);
      AWS.Config.Set.Server_Host (Cfg, "127.0.0.1");
      AWS.Server.Start (Web, Golden.App.Dispatcher'(AWS.Dispatchers.Handler with Rt => Rt'Access), Cfg);
      Base := To_Unbounded_String ("http://127.0.0.1:" & Ada.Strings.Fixed.Trim (AWS.Server.Status.Port (Web)'Image,
                                                                                 Ada.Strings.Left));
   end Set_Up_Case;

   overriding procedure Tear_Down_Case (T : in out Test) is
      pragma Unreferenced (T);
   begin
      AWS.Server.Shutdown (Web);
      Golden.App.Close (Rt);
   end Tear_Down_Case;

   --  C1 + the minimal contract
   procedure Test_Minimal_Routes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Expect (Get ("/health"), 200, "{""status"":""ok""}", "GET /health");
      Expect (Get ("/ready"), 200, "{""status"":""ready""}", "GET /ready");
      Expect (Get ("/hello"), 200, "{""service"":""golden-ada-aws"",""message"":""hi from the tests""}", "GET /hello");
      Expect (Get ("/metrics"), 200, "golden_hello_requests_total", "GET /metrics");
      Assert (Contains (AWS.Response.Content_Type (Get ("/metrics")), "text/plain"), "metrics is text/plain");
   end Test_Minimal_Routes;

   procedure Test_Create_Get_List (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Created : constant AWS.Response.Data := Post ("{""name"":""widget/one"",""tags"":[""a"",""b""]}");
      Id      : constant String := Id_Of (Text (Created));
   begin
      Expect (Created, 201, """name"":""widget/one"",""tags"":[""a"",""b""]", "POST /items");
      Expect (Get ("/items/" & Id), 200, """id"":" & Id & ",""name"":""widget/one""", "GET /items/{id}");
      Expect (Get ("/items?limit=100&offset=0"), 200, """name"":""widget/one""", "GET /items");
      Expect (Get ("/items"), 200, """limit"":20,""offset"":0}", "GET /items defaults");
      Expect (Get ("/items?offset=100000"), 200, "{""items"":[],""limit"":20,""offset"":100000}", "past the end");
   end Test_Create_Get_List;

   --  C2
   procedure Test_Body_Validation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Long_Name : constant String := [1 .. 65 => 'x'];
      --  64 characters of two bytes each: valid, since the rule counts characters
      Wide_Name : constant String := [for I in 1 .. 128 => (if I mod 2 = 1 then Character'Val (16#C3#)
                                                             else Character'Val (16#A9#))];
   begin
      Expect (Post ("{""name"":""" & Long_Name & """,""tags"":[""1"",""2"",""3"",""4"",""5"",""6""]}"), 422,
              """fields"":[{""field"":""name"",""message"":""must be a string of 1-64 characters""},"
              & "{""field"":""tags"",""message"":""must be a list of at most 5 strings""}]", "both fields named");
      Expect (Post ("{""name"":"""",""tags"":[1]}"), 422, """field"":""tags""", "a non-string tag");
      Expect (Post ("{""name"":5}"), 422, """field"":""name""", "a non-string name");
      Expect (Post ("{""name"":"), 422, """field"":""body"",""message"":""malformed JSON""", "malformed JSON");
      Expect (Post ("[1]"), 422, """field"":""body"",""message"":""must be a JSON object""", "not an object");
      Expect (Post ("{""name"":""" & Wide_Name & """}"), 201, """tags"":[]", "64 two-byte characters, no tags");
      Expect (Post ("{""name"":""n"",""tags"":null}"), 201, """tags"":[]", "null tags are no tags");
   end Test_Body_Validation;

   procedure Test_Query_And_Id_Validation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Expect (Get ("/items?limit=0"), 422, """field"":""limit"",""message"":""must be between 1 and 100""", "limit 0");
      Expect (Get ("/items?limit=101"), 422, """field"":""limit""", "limit 101");
      Expect (Get ("/items?limit=abc"), 422, """field"":""limit"",""message"":""must be an integer""", "limit abc");
      Expect (Get ("/items?offset=-1"), 422, """field"":""offset"",""message"":""must be between 0 and 2147483647""",
              "offset -1");
      Expect (Get ("/items/abc"), 422, """field"":""id"",""message"":""must be a positive integer""", "id abc");
      Expect (Get ("/items/0"), 422, """field"":""id""", "id 0");
   end Test_Query_And_Id_Validation;

   --  C3
   procedure Test_Error_Envelope (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Expect (Get ("/items/999999", "rid-404"), 404,
              "{""error"":{""code"":""not_found"",""message"":""item 999999 not found"",""request_id"":""rid-404""}}",
              "unknown id");
      Expect (Get ("/nope"), 404, """code"":""not_found"",""message"":""no route for GET /nope""", "unknown route");
      Expect (AWS.Client.Post (URL ("/health"), "x"), 404, "no route for POST /health", "wrong method");
      Expect (Get ("/boom", "rid-500"), 500,
              "{""error"":{""code"":""internal"",""message"":""internal error"",""request_id"":""rid-500""}}", "boom");
      Assert (not Contains (Text (Get ("/boom")), "secret"), "the 500 body hides the detail");
      Assert (Logged ("""event"":""unhandled_error"",""request_id"":""rid-500"""), "the 500 is logged");
      Assert (Logged ("secret detail"), "the log keeps the detail");
   end Test_Error_Envelope;

   --  C4
   procedure Test_Request_Id_And_Access_Log (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Sent      : constant AWS.Response.Data := Get ("/health", "abc-123");
      Generated : constant String := AWS.Response.Header (Get ("/health"), "X-Request-ID");
   begin
      Assert (AWS.Response.Header (Sent, "X-Request-ID") = "abc-123", "a sent id is echoed");
      Assert (Generated'Length = 32 and then (for all C of Generated => C in '0' .. '9' | 'a' .. 'f'),
              "a missing id is generated as 32 hex: " & Generated);
      Assert (Logged ("{""method"":""GET"",""path"":""/health"",""status"":200,""request_id"":""abc-123"","
                      & """duration_ms"":"), "one access line, in the shared order");
   end Test_Request_Id_And_Access_Log;

   --  C5
   procedure Test_Route_Metrics (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Ignored : constant AWS.Response.Data := Get ("/items/424242");
      Body_Text : constant String := Text (Get ("/metrics"));
      pragma Unreferenced (Ignored);
   begin
      Assert (Contains (Body_Text, "http_requests_total{route=""/items/{id}"",status=""404""}"),
              "a 404 counts under the route template: " & Body_Text);
      Assert (Contains (Body_Text, "http_requests_total{route=""unmatched"",status=""404""}"), "unmatched routes");
      Assert (Contains (Body_Text, "http_request_duration_seconds_bucket{route=""/items/{id}"",le=""+Inf""}"),
              "a latency histogram per route");
      Assert (Contains (Body_Text, "http_request_duration_seconds_count{route=""/items/{id}""}"), "histogram count");
   end Test_Route_Metrics;

   --  C6
   procedure Test_Config_Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Environment_Variables;

      function Refusal (Check : access procedure) return String is
      begin
         Check.all;
         return "";
      exception
         when E : Golden.Settings.Config_Error => return Ada.Exceptions.Exception_Message (E);
      end Refusal;

      procedure Settings is
         Ignored : constant Golden.Settings.Settings_Type := Golden.Settings.From_Env;
         pragma Unreferenced (Ignored);
      begin
         null;
      end Settings;

      procedure Port is
         Ignored : constant Positive := Golden.Settings.Port_From_Env;
         pragma Unreferenced (Ignored);
      begin
         null;
      end Port;

      procedure Store is
         Ignored : constant Golden.Stores.Item_Store_Access := Golden.Stores.Store_From_Env;
         pragma Unreferenced (Ignored);
      begin
         null;
      end Store;
   begin
      Clear ("GOLDEN_GREETING");
      Assert (To_String (Golden.Settings.From_Env.Greeting) = "hello, weyland", "the default greeting");
      Set ("GOLDEN_GREETING", "  ");
      Assert (Refusal (Settings'Access) = "GOLDEN_GREETING must not be empty", "a blank greeting is refused");
      Clear ("GOLDEN_GREETING");
      Set ("PORT", "99999");
      Assert (Refusal (Port'Access) = "PORT must be an integer between 1 and 65535", "a bad port is refused");
      Clear ("PORT");
      Assert (Golden.Settings.Port_From_Env = 8080, "the default port");
      Set ("GOLDEN_DATABASE_URL", "postgresql://db/golden");
      Assert (Refusal (Store'Access) = "GOLDEN_DATABASE_URL is set but this build has no Postgres store "
              & "(missing: postgres)", "a configured backend this build lacks is refused");
      Clear ("GOLDEN_DATABASE_URL");
      Assert (Golden.Stores.Store_From_Env.all in Golden.Stores.Memory_Store'Class, "memory is the default");
   end Test_Config_Refusals;

   --  C7
   procedure Test_Injected_Store (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Ignored : constant AWS.Response.Data := Post ("{""name"":""straight to the store""}");
      pragma Unreferenced (Ignored);
      Found   : Boolean := False;
   begin
      for I of Store.List (100, 0) loop
         Found := Found or else To_String (I.Name) = "straight to the store";
      end loop;
      Assert (Found, "the dispatcher writes to the store it was built with");
   end Test_Injected_Store;

   --  C8 (readiness; the signal and the drain are in Process_Tests)
   procedure Test_Ready_Follows_Lifecycle (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Golden.App.Draining (Rt);
      Expect (Get ("/ready", "rid-503"), 503,
              "{""error"":{""code"":""not_ready"",""message"":""the service is starting"",""request_id"":""rid-503""}}",
              "draining");
      Rt.State.Set_Ready (True);
      Expect (Get ("/ready"), 200, "ready", "ready again");
   end Test_Ready_Follows_Lifecycle;

   procedure Test_Json_Strings (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Golden.Http.Json_String ("a""b\c/d" & ASCII.LF & ASCII.HT & Character'Val (1))
              = """a\""b\\c/d\n\t\u0001""", "escapes: " & Golden.Http.Json_String ("a""b\c/d" & ASCII.LF));
      Assert (Golden.Http.Char_Length ("h" & Character'Val (16#C3#) & Character'Val (16#A9#)) = 2, "UTF-8 characters");
   end Test_Json_Strings;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Minimal_Routes'Access, "C1 the minimal contract's routes");
      Register_Routine (T, Test_Create_Get_List'Access, "C1 create, get, list");
      Register_Routine (T, Test_Body_Validation'Access, "C2 the body's rules");
      Register_Routine (T, Test_Query_And_Id_Validation'Access, "C2 the query and id rules");
      Register_Routine (T, Test_Error_Envelope'Access, "C3 one error envelope");
      Register_Routine (T, Test_Request_Id_And_Access_Log'Access, "C4 request id and access log");
      Register_Routine (T, Test_Route_Metrics'Access, "C5 metrics by route template");
      Register_Routine (T, Test_Config_Refusals'Access, "C6 configuration refusals");
      Register_Routine (T, Test_Injected_Store'Access, "C7 the injected store");
      Register_Routine (T, Test_Ready_Follows_Lifecycle'Access, "C8 readiness");
      Register_Routine (T, Test_Json_Strings'Access, "JSON strings and characters");
   end Register_Tests;

   overriding function Name (T : Test) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Golden Ada/AWS deep contract v2 (in-process)");
   end Name;

end Contract_Tests;
