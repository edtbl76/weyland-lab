%% Golden path — Erlang / Cowboy (B160; deep contract v2, B267). Runnable, ephemeral, extendable. The minimal contract
%% (docs/design/golden-paths.md): GET /health /ready /metrics /hello on $PORT (default 8080). Deep contract v2
%% (docs/concepts/golden-path-capabilities.md), each row in Cowboy's idiom:
%%
%%   C1 routing      golden_cowboy_router: GET /items?limit&offset, GET /items/:id, POST /items
%%   C2 validation   by hand (golden_http): Cowboy has no validation library, the catalog's recorded skip
%%   C3 errors       golden_cowboy_handler: an api_error is the envelope; anything else a 500 envelope, detail logged
%%   C4 middleware   golden_cowboy_mw / golden_cowboy_mw_done: X-Request-ID + one JSON access-log line per request
%%   C5 metrics      prometheus.erl: http_requests_total{route,status} + http_request_duration_seconds, by template
%%   C6 config       golden_settings at start/2: an empty GOLDEN_GREETING stops the application (exit non-zero)
%%   C7 DI           the installed golden_runtime: its store, settings and metrics
%%   C8 lifecycle    start/2 opens the store before the listener; prep_stop/1 drains it; stop/1 closes the store
%%   C9 tests        eunit over a live listener, and the application in a BEAM of its own
%%   C10 OpenAPI     skipped: Cowboy produces no native document
%%   C11 tracing     OpenTelemetry over OTLP/HTTP, when the endpoint is set (golden_tracing)
%%
%% Scaffold FROM it: scripts/new-service.sh erlang/cowboy <your-service>.
-module(golden_cowboy_app).
-behaviour(application).

-export([start/2, prep_stop/1, stop/1, start_listener/2, service/0]).

-define(LISTENER, golden_cowboy_http).
-define(DRAIN_MS, 20000).

%% The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
service() -> <<"golden-erlang-cowboy">>.

start(_Type, _Args) ->
    Env = golden_settings:env(),
    try golden_runtime:from_env(Env) of
        Runtime ->
            ok = golden_tracing:setup(service(), Env),
            ok = golden_runtime:open(Runtime),
            ok = golden_runtime:install(Runtime),
            {ok, _} = start_listener(?LISTENER, port(Env)),
            golden_runtime:log(Runtime, json:encode(#{event => <<"started">>, service => service()})),
            golden_cowboy_sup:start_link()
    catch
        error:{bad_config, Message} ->
            golden_runtime:stdout(json:encode(#{event => <<"startup_refused">>, error => Message})),
            {error, {bad_config, Message}}
    end.

%% C8: the stop has begun. No longer ready; stop accepting; let in-flight requests finish (up to DRAIN_MS). Without
%% this wait, stopping the listener gives each connection only Ranch's 5 s shutdown before killing it.
prep_stop(State) ->
    golden_runtime:draining(golden_runtime:current()),
    ok = ranch:suspend_listener(?LISTENER),
    drain(erlang:monotonic_time(millisecond) + ?DRAIN_MS),
    State.

drain(Deadline) ->
    case ranch:procs(?LISTENER, connections) of
        [] -> ok;
        _ ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(50), drain(Deadline);
                false -> ok
            end
    end.

%% After the drain: the listener goes, then the store closes. The spans left are exported by opentelemetry itself as
%% it stops, after this application (golden_tracing:setup/2 starts it inside start/2; a test removing an explicit
%% flush here still received the span).
stop(_State) ->
    _ = cowboy:stop_listener(?LISTENER),
    Runtime = golden_runtime:current(),
    golden_runtime:close(Runtime),
    golden_runtime:log(Runtime, json:encode(#{event => <<"store_closed">>})),
    ok.

start_listener(Name, Port) ->
    cowboy:start_clear(Name, [{port, Port}], #{
        env => #{dispatch => golden_cowboy_router:dispatch()},
        middlewares => [cowboy_router, golden_cowboy_mw, cowboy_handler, golden_cowboy_mw_done]
    }).

%% Port from $PORT (the scaffold seam), default 8080 to match the golden-path contract.
port(Env) ->
    case maps:get("PORT", Env, "") of
        "" -> 8080;
        P -> list_to_integer(P)
    end.
