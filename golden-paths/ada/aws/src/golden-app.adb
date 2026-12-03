with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with AWS.Messages;
with AWS.Parameters;
with AWS.Response.Set;

with Golden.Http;

package body Golden.App is

   use Ada.Strings.Unbounded;

   Json_Type    : constant String := "application/json";
   Metrics_Type : constant String := "text/plain; version=0.0.4; charset=utf-8";

   protected Output is
      entry Seize;
      procedure Release;
   private
      Busy : Boolean := False;
   end Output;

   protected body Output is
      entry Seize when not Busy is
      begin
         Busy := True;
      end Seize;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end Output;

   procedure Stdout_Log (Line : String) is
   begin
      Output.Seize;
      Ada.Text_IO.Put_Line (Line);
      Ada.Text_IO.Flush;
      Output.Release;
   end Stdout_Log;

   protected body Lifecycle is
      procedure Set_Ready (Value : Boolean) is
      begin
         Ready := Value;
      end Set_Ready;

      function Is_Ready return Boolean is (Ready);

      procedure Enter is
      begin
         Count := Count + 1;
      end Enter;

      procedure Leave is
      begin
         Count := Count - 1;
      end Leave;

      function In_Flight return Natural is (Count);
   end Lifecycle;

   procedure Open (Rt : in out Runtime) is
   begin
      Rt.Store.Open;
      Rt.State.Set_Ready (True);
   end Open;

   procedure Draining (Rt : in out Runtime) is
   begin
      Rt.State.Set_Ready (False);
   end Draining;

   procedure Close (Rt : in out Runtime) is
   begin
      Rt.State.Set_Ready (False);
      Rt.Store.Close;
   end Close;

   --  What a route answered.
   type Answer is record
      Status       : Natural := 200;
      Content_Type : Unbounded_String := To_Unbounded_String (Json_Type);
      Text         : Unbounded_String;
   end record;

   function Json (Status : Natural; Text : String) return Answer is
     ((Status, To_Unbounded_String (Json_Type), To_Unbounded_String (Text)));

   function Problem_Answer (P : Golden.Http.Problem; Rid : String) return Answer is
     (Json (P.Status, Golden.Http.Envelope (P, Rid)));

   function Body_Text (Request : AWS.Status.Data) return String is
      use type Ada.Streams.Stream_Element_Offset;
      Data   : constant Ada.Streams.Stream_Element_Array := AWS.Status.Binary_Data (Request);
      Result : String (1 .. Data'Length);
   begin
      for I in Data'Range loop
         Result (Integer (I - Data'First) + 1) := Character'Val (Data (I));
      end loop;
      return Result;
   end Body_Text;

   procedure Touch (Path : String) is
      F : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Close (F);
   end Touch;

   --  C1: the route table. Sets Route to the template the request matched ("unmatched" when none did).
   function Route_Request
     (Rt : in out Runtime; Request : AWS.Status.Data; Method, Path, Rid : String; Route : out Unbounded_String)
      return Answer
   is
      use Golden.Http;
      No_Route : constant Answer := Problem_Answer (Not_Found ("no route for " & Method & " " & Path), Rid);
      Items    : constant String := "/items/";
      P        : Problem;
   begin
      Route := To_Unbounded_String ("unmatched");
      if Method = "GET" and then Path = "/health" then
         Route := To_Unbounded_String ("/health");
         return Json (200, "{""status"":""ok""}");

      elsif Method = "GET" and then Path = "/ready" then
         Route := To_Unbounded_String ("/ready");
         return (if Rt.State.Is_Ready then Json (200, "{""status"":""ready""}") else Problem_Answer (Not_Ready, Rid));

      elsif Method = "GET" and then Path = "/hello" then
         Route := To_Unbounded_String ("/hello");
         Rt.Metrics.Hit_Hello;
         return Json (200, "{""service"":" & Json_String (Service_Name) & ",""message"":"
                      & Json_String (To_String (Rt.Settings.Greeting)) & "}");

      elsif Method = "GET" and then Path = "/metrics" then
         Route := To_Unbounded_String ("/metrics");
         return (200, To_Unbounded_String (Metrics_Type), Rt.Metrics.Render);

      elsif Method = "GET" and then Path = "/items" then
         Route := To_Unbounded_String ("/items");
         declare
            Params        : constant AWS.Parameters.List := AWS.Status.Parameters (Request);
            Limit, Offset : Integer;
            Listed        : Unbounded_String;
         begin
            Int_Param (Params.Get ("limit"), Params.Exist ("limit"), "limit", 20, 1, 100, Limit, P);
            Int_Param (Params.Get ("offset"), Params.Exist ("offset"), "offset", 0, 0, Integer'Last, Offset, P);
            if Is_Problem (P) then
               return Problem_Answer (P, Rid);
            end if;
            for I of Rt.Store.List (Limit, Offset) loop
               Append (Listed, (if Length (Listed) > 0 then "," else "") & Item_Json (I));
            end loop;
            return Json (200, "{""items"":[" & To_String (Listed) & "],""limit"":"
                         & Ada.Strings.Fixed.Trim (Limit'Image, Ada.Strings.Left) & ",""offset"":"
                         & Ada.Strings.Fixed.Trim (Offset'Image, Ada.Strings.Left) & "}");
         end;

      elsif Method = "POST" and then Path = "/items" then
         Route := To_Unbounded_String ("/items");
         declare
            Name    : Unbounded_String;
            Tags    : Golden.Stores.String_Vectors.Vector;
            Created : Golden.Stores.Item;
         begin
            Item_Body (Body_Text (Request), Name, Tags, P);
            if Is_Problem (P) then
               return Problem_Answer (P, Rid);
            end if;
            Rt.Store.Create (To_String (Name), Tags, Created);
            return Json (201, Item_Json (Created));
         end;

      elsif Method = "GET" and then Path'Length > Items'Length
        and then Path (Path'First .. Path'First + Items'Length - 1) = Items
        and then Ada.Strings.Fixed.Index (Path (Path'First + Items'Length .. Path'Last), "/") = 0
      then
         Route := To_Unbounded_String ("/items/{id}");
         declare
            Id     : Natural;
            Found  : Boolean;
            Result : Golden.Stores.Item;
         begin
            Item_Id (Path (Path'First + Items'Length .. Path'Last), Id, P);
            if Is_Problem (P) then
               return Problem_Answer (P, Rid);
            end if;
            Rt.Store.Get (Id, Found, Result);
            return (if Found then Json (200, Item_Json (Result))
                    else Problem_Answer (Not_Found ("item" & Id'Image & " not found"), Rid));
         end;

      --  the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
      elsif Method = "GET" and then Path = "/boom" then
         Route := To_Unbounded_String ("/boom");
         if Rt.Test_Routes then
            raise Program_Error with "secret detail";
         end if;
         return No_Route;

      elsif Method = "GET" and then Path = "/slow" then
         Route := To_Unbounded_String ("/slow");
         if not Rt.Test_Routes then
            return No_Route;
         end if;
         declare
            Gate : constant String := Ada.Environment_Variables.Value ("GOLDEN_SLOW_GATE");
         begin
            Touch (Gate & "/entered");
            while not Ada.Directories.Exists (Gate & "/release") loop
               delay 0.05;
            end loop;
            return Json (200, "{""done"":true}");
         end;
      end if;
      return No_Route;
   end Route_Request;

   --  C3 + C4 + C5 around every request; C8 counts it in flight.
   overriding function Dispatch (D : Dispatcher; Request : AWS.Status.Data) return AWS.Response.Data is
      use type Ada.Real_Time.Time;
      Rt     : Runtime renames D.Rt.all;
      Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Rid    : constant String := Golden.Http.Request_Id (AWS.Status.Header (Request).Get ("X-Request-ID"));
      Method : constant String := AWS.Status.Method (Request);
      Path   : constant String := AWS.Status.URI (Request);
      Route  : Unbounded_String := To_Unbounded_String ("unmatched");
      Result : Answer;
   begin
      Rt.State.Enter;
      begin
         Result := Route_Request (Rt, Request, Method, Path, Rid, Route);
      exception
         when E : others =>
            Rt.Log ("{""event"":""unhandled_error"",""request_id"":" & Golden.Http.Json_String (Rid) & ",""error"":"
                    & Golden.Http.Json_String (Ada.Exceptions.Exception_Name (E) & ": "
                                               & Ada.Exceptions.Exception_Message (E)) & "}");
            Result := Problem_Answer (Golden.Http.Internal, Rid);
      end;
      declare
         Took     : constant Duration := Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Start);
         Response : AWS.Response.Data := AWS.Response.Build
           (To_String (Result.Content_Type), To_String (Result.Text),
            Status_Code => AWS.Messages.Status_Code'Value
              ("S" & Ada.Strings.Fixed.Trim (Result.Status'Image, Ada.Strings.Left)));
      begin
         AWS.Response.Set.Add_Header (Response, "X-Request-ID", Rid);
         Rt.Metrics.Observe (To_String (Route), Result.Status, Took);
         Rt.Log (Golden.Http.Access_Line (Method, Path, Result.Status, Rid, Took));
         Rt.State.Leave;
         return Response;
      end;
   end Dispatch;

   overriding function Clone (D : Dispatcher) return Dispatcher is (D);

end Golden.App;
