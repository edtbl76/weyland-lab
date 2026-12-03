--  C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (the format is a few
--  lines). Protected: every AWS line task records into it.
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Strings.Unbounded;

package Golden.Metrics is

   Bucket_Count : constant := 11;
   type Bucket_Counts is array (1 .. Bucket_Count) of Natural;

   type Histogram is record
      Buckets : Bucket_Counts := [others => 0];
      Sum     : Duration := 0.0;
      Count   : Natural := 0;
   end record;

   package Count_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Natural);
   package Histogram_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Histogram);

   protected type Metrics_Type is
      procedure Hit_Hello;
      procedure Observe (Route : String; Status : Natural; Took : Duration);
      --  One request under its route template ("unmatched" when no route matched).
      function Render return Ada.Strings.Unbounded.Unbounded_String;
   private
      Hello    : Natural := 0;
      Requests : Count_Maps.Map;       --  key: route & " " & status (statuses are 3 digits, so this sorts as route, status)
      Latency  : Histogram_Maps.Map;
   end Metrics_Type;

end Golden.Metrics;
