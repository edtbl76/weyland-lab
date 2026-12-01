%% C5 plus the minimal contract's hello counter: prometheus.erl, on a registry of the runtime's own (the tests build
%% many runtimes). B267.
-module(golden_metrics).
-export([new/0, hello/1, observe/4, render/1]).

-define(BUCKETS, [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0]).

new() ->
    Reg = list_to_atom("golden_metrics_" ++ integer_to_list(erlang:unique_integer([positive]))),
    prometheus_counter:declare([{name, golden_hello_requests_total}, {registry, Reg},
                                {help, "Calls to the demo /hello endpoint"}]),
    prometheus_counter:declare([{name, http_requests_total}, {registry, Reg}, {labels, [route, status]},
                                {help, "HTTP requests by route template and status"}]),
    prometheus_histogram:declare([{name, http_request_duration_seconds}, {registry, Reg}, {labels, [route]},
                                  {buckets, ?BUCKETS}, {help, "HTTP request latency by route template"}]),
    Reg.

hello(Reg) -> prometheus_counter:inc(Reg, golden_hello_requests_total, [], 1).

%% One request under its route template ("unmatched" when no route matched).
observe(Reg, Route, Status, Seconds) ->
    prometheus_counter:inc(Reg, http_requests_total, [Route, Status], 1),
    prometheus_histogram:observe(Reg, http_request_duration_seconds, [Route], Seconds).

render(Reg) -> prometheus_text_format:format(Reg).
