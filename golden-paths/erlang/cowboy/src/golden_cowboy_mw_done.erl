%% The second half of golden_cowboy_mw (B267): runs after cowboy_handler, with the status the handler replied with.
-module(golden_cowboy_mw_done).
-behaviour(cowboy_middleware).
-export([execute/2]).

execute(Req, #{handler_opts := #{route := Route, rid := Rid, started := Started, span := Span}} = Env) ->
    Seconds = erlang:convert_time_unit(erlang:monotonic_time() - Started, native, microsecond) / 1000000,
    Status = maps:get(golden_status, Req, 500),
    Method = cowboy_req:method(Req),
    Runtime = golden_runtime:current(),
    golden_metrics:observe(maps:get(metrics, Runtime), Route, Status, Seconds),
    golden_runtime:log(Runtime, golden_http:access_line(Method, cowboy_req:path(Req), Status, Rid, Seconds)),
    golden_tracing:end_server_span(Span, Method, Route, Status),
    {ok, Req, Env}.
