%% C4 + C5 + C11 as two Cowboy middlewares around cowboy_handler (B267):
%%   [cowboy_router, golden_cowboy_mw, cowboy_handler, golden_cowboy_mw_done]
%% Before: the request id (echoed or generated, set on the response), the clock and the server span, handed to the
%% handler in its opts. After: one JSON access-log line, the per-route metrics, the span named by the route template.
-module(golden_cowboy_mw).
-behaviour(cowboy_middleware).
-export([execute/2]).

execute(Req, #{handler_opts := Opts} = Env) ->
    Rid = golden_http:request_id(cowboy_req:header(<<"x-request-id">>, Req)),
    Span = golden_tracing:start_server_span(Req),
    Started = erlang:monotonic_time(),
    {ok, cowboy_req:set_resp_header(<<"x-request-id">>, Rid, Req),
     Env#{handler_opts := Opts#{rid => Rid, started => Started, span => Span}}}.
