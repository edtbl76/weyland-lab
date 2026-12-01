%% Deep contract v2 (B267): the minimal contract and C1-C8, one test per row, over a REAL Cowboy listener on an
%% ephemeral port (the same dispatch and middlewares the service runs). Each test installs a fresh runtime (store,
%% settings, metrics, log capture), so the rows never share state. The rows and expected values are every other
%% ecosystem's (docs/concepts/golden-path-capabilities.md). The service run for real: golden_cowboy_process_tests.
-module(golden_cowboy_tests).

-include_lib("eunit/include/eunit.hrl").

-export([log_to/1]).

contract_test_() ->
    {setup, fun setup/0, fun cleanup/1, fun rows/1}.

setup() ->
    {ok, _} = application:ensure_all_started(cowboy),
    {ok, _} = application:ensure_all_started(prometheus),
    os:putenv("GOLDEN_TEST_ROUTES", "1"),
    {ok, _} = golden_cowboy_app:start_listener(test_http, 0),
    ranch:get_port(test_http).

cleanup(_Port) ->
    ok = cowboy:stop_listener(test_http).

rows(Port) ->
    [{Name, {timeout, 30, fun() -> Fun(Port) end}} || {Name, Fun} <- [
        {"the minimal contract: /health, /hello and /metrics", fun minimal/1},
        {"C1: create, get and list", fun c1_create_get_list/1},
        {"C1: limit and offset page the list", fun c1_paging/1},
        {"C2: an invalid body is a 422 naming the field", fun c2_body/1},
        {"C2: an invalid query or id is a 422 naming it", fun c2_query/1},
        {"C2: malformed JSON is a 422", fun c2_malformed/1},
        {"C3: an unknown id is a 404 envelope with the request id", fun c3_unknown_id/1},
        {"C3: an unknown route is a 404 envelope", fun c3_unknown_route/1},
        {"C3: a method the route does not take is an envelope", fun c3_method/1},
        {"C3: an unhandled error is a 500 that hides the detail", fun c3_unhandled/1},
        {"C3: a store failure is a 500 on every items route", fun c3_store_failure/1},
        {"C4: the request id is echoed or generated", fun c4_request_id/1},
        {"C4: one JSON access-log line per request", fun c4_access_line/1},
        {"C5: per-route counter and histogram by template", fun c5_metrics/1},
        {"C6: the greeting shapes /hello, and an empty one is refused", fun c6_greeting/1},
        {"C6: a backend without the integration packages is refused", fun c6_backends/1},
        {"C7: the injected store serves the routes", fun c7_injected/1},
        {"C8: /ready is 503 once draining, and closing closes the store", fun c8_ready/1}
    ]].

%% ── helpers ──────────────────────────────────────────────────────────────────────────────────────────────────────

%% A fresh runtime whose log lines go to this test process; returns it.
fresh() -> fresh(golden_memory_store:new(), #{}).
fresh(Store, Env) ->
    Runtime = golden_runtime:new(golden_settings:from_env(Env), Store, log_to(self())),
    ok = golden_runtime:open(Runtime),
    ok = golden_runtime:install(Runtime),
    Runtime.

log_to(Pid) -> fun(Line) -> Pid ! {golden_log, Line}, ok end.

lines() -> lines([]).
lines(Acc) ->
    receive {golden_log, L} -> lines([L | Acc]) after 50 -> lists:reverse(Acc) end.

req(Port, Method, Path) -> golden_test_http:call(Port, Method, Path, undefined, undefined).
req(Port, Method, Path, Body) -> golden_test_http:call(Port, Method, Path, Body, undefined).
req_rid(Port, Method, Path, Rid) -> golden_test_http:call(Port, Method, Path, undefined, Rid).

json(Bin) -> json:decode(Bin).
code(Bin) ->
    try maps:get(<<"code">>, maps:get(<<"error">>, json(Bin))) catch _:_ -> undefined end.
names_field(Bin, Field) ->
    Fields = try maps:get(<<"fields">>, maps:get(<<"error">>, json(Bin))) catch _:_ -> [] end,
    lists:any(fun(F) -> maps:get(<<"field">>, F) =:= Field end, Fields).
has(Bin, Needle) -> binary:match(Bin, Needle) =/= nomatch.

%% ── rows ─────────────────────────────────────────────────────────────────────────────────────────────────────────

minimal(Port) ->
    fresh(),
    ?assertMatch({200, <<"{\"status\":\"ok\"}">>, _}, req(Port, get, "/health")),
    {200, Hello, _} = req(Port, get, "/hello"),
    ?assertEqual(#{<<"service">> => <<"golden-erlang-cowboy">>, <<"message">> => <<"hello, weyland">>}, json(Hello)),
    {200, Metrics, _} = req(Port, get, "/metrics"),
    ?assert(has(Metrics, <<"golden_hello_requests_total 1">>)).

c1_create_get_list(Port) ->
    fresh(),
    {Status, Made, _} = req(Port, post, "/items", <<"{\"name\":\"widget\",\"tags\":[\"a\"]}">>),
    ?assertEqual({201, #{<<"id">> => 1, <<"name">> => <<"widget">>, <<"tags">> => [<<"a">>]}}, {Status, json(Made)}),
    {200, Got, _} = req(Port, get, "/items/1"),
    ?assertEqual(json(Made), json(Got)),
    {200, Page, _} = req(Port, get, "/items"),
    ?assertEqual(#{<<"items">> => [json(Made)], <<"limit">> => 20, <<"offset">> => 0}, json(Page)).

c1_paging(Port) ->
    fresh(),
    [req(Port, post, "/items", <<"{\"name\":\"", N/binary, "\"}">>) || N <- [<<"a">>, <<"b">>, <<"c">>]],
    {200, Page, _} = req(Port, get, "/items?limit=1&offset=1"),
    ?assertEqual(#{<<"items">> => [#{<<"id">> => 2, <<"name">> => <<"b">>, <<"tags">> => []}],
                   <<"limit">> => 1, <<"offset">> => 1}, json(Page)).

c2_body(Port) ->
    fresh(),
    Long = iolist_to_binary(["{\"name\":\"", lists:duplicate(65, $x), "\"}"]),
    [begin
         {S, T, _} = req(Port, post, "/items", Body),
         ?assert({Body, S, T} =:= {Body, S, T} andalso S =:= 422 andalso code(T) =:= <<"validation_failed">>
                  andalso names_field(T, Field))
     end || {Body, Field} <- [{<<"{\"name\":\"\"}">>, <<"name">>}, {Long, <<"name">>}, {<<"{\"tags\":[]}">>, <<"name">>},
                              {<<"{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}">>, <<"tags">>},
                              {<<"{\"name\":\"ok\",\"tags\":[1]}">>, <<"tags">>},
                              {<<"{\"name\":\"ok\",\"tags\":\"not-a-list\"}">>, <<"tags">>},
                              {<<"{\"name\":1}">>, <<"name">>}]].

c2_query(Port) ->
    fresh(),
    [begin
         {S, T, _} = req(Port, get, Path),
         ?assertEqual({Path, 422, true}, {Path, S, names_field(T, Field)})
     end || {Path, Field} <- [{"/items?limit=0", <<"limit">>}, {"/items?limit=101", <<"limit">>},
                              {"/items?offset=-1", <<"offset">>}, {"/items?limit=x", <<"limit">>},
                              {"/items/abc", <<"id">>}]].

c2_malformed(Port) ->
    fresh(),
    {S, T, _} = req(Port, post, "/items", <<"{\"name\":">>),
    ?assertEqual({422, <<"validation_failed">>}, {S, code(T)}).

c3_unknown_id(Port) ->
    fresh(),
    {S, T, _} = req_rid(Port, get, "/items/999", "rid-404"),
    ?assertEqual({404, #{<<"error">> => #{<<"code">> => <<"not_found">>, <<"message">> => <<"item 999 not found">>,
                                          <<"request_id">> => <<"rid-404">>}}}, {S, json(T)}).

c3_unknown_route(Port) ->
    fresh(),
    {S, T, _} = req_rid(Port, get, "/nope", "rid-nope"),
    ?assertEqual({404, <<"not_found">>, true}, {S, code(T), has(T, <<"rid-nope">>)}).

c3_method(Port) ->
    fresh(),
    {S, T, _} = req_rid(Port, delete, "/health", "rid-method"),
    ?assert(lists:member(S, [404, 405])),
    ?assert(has(T, <<"\"request_id\":\"rid-method\"">>)).

c3_unhandled(Port) ->
    fresh(),
    {S, T, _} = req_rid(Port, get, "/boom", "rid-boom"),
    ?assertEqual({500, <<"internal">>, false, true}, {S, code(T), has(T, <<"secret detail">>), has(T, <<"rid-boom">>)}),
    ?assert(has(iolist_to_binary(lines()), <<"secret detail">>)),
    ?assertMatch({200, _, _}, req(Port, get, "/health")).

c3_store_failure(Port) ->
    fresh({golden_broken_store, undefined}, #{}),
    [begin
         {S, T, _} = req(Port, M, P, B),
         ?assertEqual({M, P, 500, <<"internal">>, false}, {M, P, S, code(T), has(T, <<"store detail">>)})
     end || {M, P, B} <- [{post, "/items", <<"{\"name\":\"x\"}">>}, {get, "/items/1", undefined}, {get, "/items", undefined}]],
    ?assertEqual(3, length(binary:matches(iolist_to_binary(lines()), <<"store detail">>))).

c4_request_id(Port) ->
    fresh(),
    ?assertMatch({_, _, <<"abc-123">>}, req_rid(Port, get, "/health", "abc-123")),
    {_, _, Rid} = req(Port, get, "/health"),
    ?assertMatch({match, _}, re:run(Rid, "\\A[0-9a-f]{32}\\z")).

c4_access_line(Port) ->
    fresh(),
    req_rid(Port, get, "/items/42", "log-rid"),
    Mine = [L || L <- lines(), has(L, <<"\"path\":\"/items/42\"">>)],
    ?assertEqual(1, length(Mine)),
    ?assertMatch({match, _}, re:run(hd(Mine),
        "\\A\\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+\\}\\z")).

c5_metrics(Port) ->
    fresh(),
    req(Port, get, "/items/12345"),
    {200, T, _} = req(Port, get, "/metrics"),
    ?assert(has(T, <<"http_requests_total{route=\"/items/{id}\",status=\"404\"} 1">>)),
    ?assert(has(T, <<"http_request_duration_seconds_bucket{">>)),
    ?assertNot(has(T, <<"route=\"/items/12345\"">>)).

c6_greeting(Port) ->
    fresh(golden_memory_store:new(), #{"GOLDEN_GREETING" => "hi there"}),
    {200, T, _} = req(Port, get, "/hello"),
    ?assert(has(T, <<"hi there">>)),
    ?assertError({bad_config, <<"GOLDEN_GREETING must not be empty">>},
                 golden_settings:from_env(#{"GOLDEN_GREETING" => " "})).

c6_backends(_Port) ->
    %% the unit lane runs WITHOUT the integration packages: they never reach a release
    ?assertNotEqual([], golden_stores:missing_backends()),
    ?assertError({bad_config, <<"GOLDEN_DATABASE_URL is set but the integration packages are not installed", _/binary>>},
                 golden_stores:from_env(#{"GOLDEN_DATABASE_URL" => "postgresql://x"})).

c7_injected(Port) ->
    Store = golden_memory_store:new(),
    golden_store:create(Store, <<"pre-seeded">>, [<<"di">>]),
    fresh(Store, #{}),
    {200, T, _} = req(Port, get, "/items/1"),
    ?assert(has(T, <<"\"name\":\"pre-seeded\"">>)).

c8_ready(Port) ->
    Store = golden_memory_store:new(),
    Runtime = fresh(Store, #{}),
    ?assertMatch({200, _, _}, req(Port, get, "/ready")),
    golden_runtime:draining(Runtime),
    {S, T, _} = req(Port, get, "/ready"),
    ?assertEqual({503, <<"not_ready">>}, {S, code(T)}),
    golden_runtime:close(Runtime),
    ?assert(golden_memory_store:closed(Store)).
