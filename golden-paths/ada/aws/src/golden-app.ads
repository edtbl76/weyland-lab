--  The service as AWS serves it: a dispatcher (AWS's own extension point) built with the Runtime it serves (C7), with
--  the routes (C1) and the middleware around them (C3, C4, C5) in Dispatch. B268.
with AWS.Dispatchers;
with AWS.Response;
with AWS.Status;

with Golden.Metrics;
with Golden.Settings;
with Golden.Stores;

package Golden.App is

   type Log_Procedure is access procedure (Line : String);

   procedure Stdout_Log (Line : String);
   --  One line to standard output; serialised, since every AWS line task logs.

   protected type Lifecycle is
      procedure Set_Ready (Value : Boolean);
      function Is_Ready return Boolean;
      procedure Enter;
      procedure Leave;
      function In_Flight return Natural;
   private
      Ready : Boolean := False;
      Count : Natural := 0;
   end Lifecycle;

   type Runtime is limited record
      Settings    : Golden.Settings.Settings_Type;
      Store       : Golden.Stores.Item_Store_Access;
      Metrics     : Golden.Metrics.Metrics_Type;
      State       : Lifecycle;
      Log         : Log_Procedure := Stdout_Log'Access;
      Test_Routes : Boolean := False;   --  GOLDEN_TEST_ROUTES=1: /boom and /slow, for the tests
   end record;

   type Runtime_Access is access all Runtime;

   procedure Open (Rt : in out Runtime);
   --  C8: the store opens, then ready.

   procedure Draining (Rt : in out Runtime);
   --  C8: the stop has begun; /ready answers 503.

   procedure Close (Rt : in out Runtime);

   type Dispatcher is new AWS.Dispatchers.Handler with record
      Rt : Runtime_Access;
   end record;

   overriding function Dispatch (D : Dispatcher; Request : AWS.Status.Data) return AWS.Response.Data;
   overriding function Clone (D : Dispatcher) return Dispatcher;

end Golden.App;
