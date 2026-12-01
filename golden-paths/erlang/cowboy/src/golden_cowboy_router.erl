%% C1 (B267): the routes, each with its template (C5's label, C11's span name) and its actions by method. Every route
%% goes to golden_cowboy_handler; the last one catches every other path, so an unknown route is the 404 envelope.
-module(golden_cowboy_router).
-export([dispatch/0]).

dispatch() ->
    cowboy_router:compile([{'_', [
        route("/health", <<"/health">>, #{<<"GET">> => health}),
        route("/ready", <<"/ready">>, #{<<"GET">> => ready}),
        route("/hello", <<"/hello">>, #{<<"GET">> => hello}),
        route("/metrics", <<"/metrics">>, #{<<"GET">> => metrics}),
        route("/items", <<"/items">>, #{<<"GET">> => index, <<"POST">> => create}),
        route("/items/:id", <<"/items/{id}">>, #{<<"GET">> => show}),
        %% the tests' routes (they answer 404 unless GOLDEN_TEST_ROUTES=1): an unhandled error, an in-flight request
        route("/boom", <<"/boom">>, #{<<"GET">> => boom}),
        route("/slow", <<"/slow">>, #{<<"GET">> => slow}),
        route("/[...]", <<"unmatched">>, #{})
    ]}]).

route(Path, Template, Actions) -> {Path, golden_cowboy_handler, #{route => Template, actions => Actions}}.
