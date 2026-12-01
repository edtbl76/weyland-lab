%% Deep contract v2, integration tier (B267): the adapters against REAL Postgres, Valkey, Redpanda and MinIO, and this
%% path's own API on Postgres. Compiled only in the `integration` profile (`rebar3 as integration eunit`, the
%% integration-erlang CI step). A missing backend setting FAILS: never "passed".
-module(golden_cowboy_integration_tests).
-include_lib("eunit/include/eunit.hrl").

-define(REQUIRED, ["GOLDEN_DATABASE_URL", "GOLDEN_VALKEY_URL", "GOLDEN_KAFKA_BOOTSTRAP", "GOLDEN_S3_ENDPOINT",
                   "GOLDEN_S3_ACCESS_KEY", "GOLDEN_S3_SECRET_KEY"]).

setting(Key) ->
    Missing = [K || K <- ?REQUIRED, os:getenv(K, "") =:= ""],
    Missing =:= [] orelse error({backend_settings_missing, Missing,
                                "refusing to run (an unchecked backend is never 'passed')"}),
    os:getenv(Key).

database() -> setting("GOLDEN_DATABASE_URL").

integration_test_() ->
    [{timeout, 60, T} || T <- [fun postgres_reopen/0, fun valkey_second_read/0, fun redpanda_item_created/0,
                                      fun minio_attachment/0, fun composed_from_env/0, fun concurrent_opens/0,
                                      fun api_on_postgres/0]].

postgres_reopen() ->
    S = golden_pg_store:new(database()),
    ok = golden_store:open(S),
    Made = golden_store:create(S, <<"pg-item">>, [<<"x">>]),
    ?assertEqual(Made, golden_store:get(S, maps:get(id, Made))),
    golden_store:close(S),
    Again = golden_pg_store:new(database()),
    ok = golden_store:open(Again),
    ?assertEqual(Made, golden_store:get(Again, maps:get(id, Made))),
    golden_store:close(Again).

valkey_second_read() ->
    S = golden_valkey_store:new(golden_pg_store:new(database()), setting("GOLDEN_VALKEY_URL")),
    ok = golden_store:open(S),
    #{id := Id} = Made = golden_store:create(S, <<"cached">>, [<<"a">>, <<"b">>]),
    ?assertEqual({Made, 0}, {golden_store:get(S, Id), golden_valkey_store:hits(S)}), % Postgres, then cached
    ?assertEqual({Made, 1}, {golden_store:get(S, Id), golden_valkey_store:hits(S)}), % Valkey
    golden_store:close(S).

redpanda_item_created() ->
    Bootstrap = setting("GOLDEN_KAFKA_BOOTSTRAP"),
    Topic = iolist_to_binary(["items-", integer_to_list(erlang:unique_integer([positive]))]),
    S = golden_kafka_store:new(golden_pg_store:new(database()), Bootstrap, Topic),
    ok = golden_store:open(S),
    Made = golden_store:create(S, <<"evented">>, []),
    golden_store:close(S),
    {ok, {_HighWatermark, Messages}} = brod:fetch(golden_kafka_store:endpoints(Bootstrap), Topic, 0, 0),
    ?assertNotEqual([], Messages),
    %% a kafka_message record: {kafka_message, Offset, Key, Value, TsType, Ts, Headers}
    ?assertEqual(#{<<"type">> => <<"item.created">>, <<"item">> => json:decode(iolist_to_binary(json:encode(Made)))},
                 json:decode(element(4, hd(Messages)))).

minio_attachment() ->
    A = golden_s3_attachments:new(setting("GOLDEN_S3_ENDPOINT"), os:getenv("GOLDEN_S3_BUCKET", "golden-items"),
                                  setting("GOLDEN_S3_ACCESS_KEY"), setting("GOLDEN_S3_SECRET_KEY"),
                                  os:getenv("GOLDEN_S3_REGION", "us-east-1")),
    ok = golden_s3_attachments:ensure_bucket(A),
    ok = golden_s3_attachments:put(A, 7, <<"attachment-bytes">>),
    ?assertEqual(<<"attachment-bytes">>, golden_s3_attachments:get(A, 7)).

composed_from_env() ->
    database(),
    ?assertMatch({golden_kafka_store, _}, golden_stores:from_env(golden_settings:env())),
    ?assertMatch({golden_memory_store, _}, golden_stores:from_env(#{})).

%% Replicas open the store at the same moment: proven on a database of its own (the race starts from no table).
%% CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory lock serialises them.
concurrent_opens() ->
    {ok, Admin} = epgsql:connect(golden_pg_store:options(database())),
    %% a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    {ok, _, _} = epgsql:squery(Admin, "DROP DATABASE IF EXISTS golden_race_erlang WITH (FORCE)"),
    {ok, _, _} = epgsql:squery(Admin, "CREATE DATABASE golden_race_erlang"),
    try
        RaceUrl = re:replace(database(), "/[^/]*\\z", "/golden_race_erlang", [{return, list}]),
        Me = self(),
        [spawn(fun() ->
             R = try S = golden_pg_store:new(RaceUrl), ok = golden_store:open(S), golden_store:close(S), ok
                 catch C:E -> {C, E} end,
             Me ! {opened, R}
         end) || _ <- lists:seq(1, 8)],
        Results = [receive {opened, R} -> R after 60000 -> timeout end || _ <- lists:seq(1, 8)],
        ?assertEqual([], [R || R <- Results, R =/= ok])
    after
        epgsql:squery(Admin, "DROP DATABASE IF EXISTS golden_race_erlang WITH (FORCE)"),
        epgsql:close(Admin)
    end.

%% This path's own API on Postgres: an item created through the API is read back through a NEW runtime on a NEW
%% connection, so the API is on the database, not on memory.
api_on_postgres() ->
    {ok, _} = application:ensure_all_started(cowboy),
    {ok, _} = application:ensure_all_started(prometheus),
    {ok, _} = golden_cowboy_app:start_listener(integration_http, 0),
    Port = ranch:get_port(integration_http),
    try
        First = fresh(golden_pg_store:new(database())),
        {201, Made, _} = golden_test_http:call(Port, post, "/items", <<"{\"name\":\"api-postgres\",\"tags\":[\"it\"]}">>, undefined),
        golden_runtime:close(First),
        Second = fresh(golden_pg_store:new(database())),
        Id = integer_to_list(maps:get(<<"id">>, json:decode(Made))),
        {200, Got, _} = golden_test_http:call(Port, get, "/items/" ++ Id, undefined, undefined),
        ?assertEqual(json:decode(Made), json:decode(Got)),
        golden_runtime:close(Second)
    after
        cowboy:stop_listener(integration_http)
    end.

fresh(Store) ->
    Runtime = golden_runtime:new(golden_settings:from_env(#{}), Store, golden_cowboy_tests:log_to(self())),
    ok = golden_runtime:open(Runtime),
    ok = golden_runtime:install(Runtime),
    Runtime.
