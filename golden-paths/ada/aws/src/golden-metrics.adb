with Ada.Long_Float_Text_IO;
with Ada.Strings.Fixed;

package body Golden.Metrics is

   use Ada.Strings.Unbounded;

   Bounds : constant array (1 .. Bucket_Count) of Duration :=
     [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0];
   --  the labels as every ecosystem prints them
   type Label is access constant String;
   Labels : constant array (1 .. Bucket_Count) of Label :=
     [new String'("0.005"), new String'("0.01"), new String'("0.025"), new String'("0.05"), new String'("0.1"),
      new String'("0.25"), new String'("0.5"), new String'("1.0"), new String'("2.5"), new String'("5.0"),
      new String'("10.0")];

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   function Seconds (D : Duration) return String is
      Buffer : String (1 .. 40);
   begin
      Ada.Long_Float_Text_IO.Put (Buffer, Long_Float (D), Aft => 6, Exp => 0);
      return Ada.Strings.Fixed.Trim (Buffer, Ada.Strings.Left);
   end Seconds;

   protected body Metrics_Type is

      procedure Hit_Hello is
      begin
         Hello := Hello + 1;
      end Hit_Hello;

      procedure Observe (Route : String; Status : Natural; Took : Duration) is
         Key : constant String := Route & " " & Image (Status);
         H   : Histogram := (if Latency.Contains (Route) then Latency.Element (Route) else (others => <>));
      begin
         Requests.Include (Key, (if Requests.Contains (Key) then Requests.Element (Key) else 0) + 1);
         for I in Bounds'Range loop
            if Took <= Bounds (I) then
               H.Buckets (I) := H.Buckets (I) + 1;
            end if;
         end loop;
         H.Sum := H.Sum + Took;
         H.Count := H.Count + 1;
         Latency.Include (Route, H);
      end Observe;

      function Render return Unbounded_String is
         Out_Text : Unbounded_String;
         procedure Line (S : String) is
         begin
            Append (Out_Text, S & ASCII.LF);
         end Line;
      begin
         Line ("# HELP golden_hello_requests_total Calls to the demo /hello endpoint");
         Line ("# TYPE golden_hello_requests_total counter");
         Line ("golden_hello_requests_total " & Image (Hello));
         Line ("# HELP http_requests_total HTTP requests by route template and status");
         Line ("# TYPE http_requests_total counter");
         for C in Requests.Iterate loop
            declare
               Key   : constant String := Count_Maps.Key (C);
               Space : constant Natural := Ada.Strings.Fixed.Index (Key, " ", Ada.Strings.Backward);
            begin
               Line ("http_requests_total{route=""" & Key (Key'First .. Space - 1) & """,status="""
                     & Key (Space + 1 .. Key'Last) & """} " & Image (Count_Maps.Element (C)));
            end;
         end loop;
         Line ("# HELP http_request_duration_seconds HTTP request latency by route template");
         Line ("# TYPE http_request_duration_seconds histogram");
         for C in Latency.Iterate loop
            declare
               Route : constant String := Histogram_Maps.Key (C);
               H     : constant Histogram := Histogram_Maps.Element (C);
            begin
               for I in Bounds'Range loop
                  Line ("http_request_duration_seconds_bucket{route=""" & Route & """,le=""" & Labels (I).all & """} "
                        & Image (H.Buckets (I)));
               end loop;
               Line ("http_request_duration_seconds_bucket{route=""" & Route & """,le=""+Inf""} " & Image (H.Count));
               Line ("http_request_duration_seconds_sum{route=""" & Route & """} " & Seconds (H.Sum));
               Line ("http_request_duration_seconds_count{route=""" & Route & """} " & Image (H.Count));
            end;
         end loop;
         return Out_Text;
      end Render;

   end Metrics_Type;

end Golden.Metrics;
