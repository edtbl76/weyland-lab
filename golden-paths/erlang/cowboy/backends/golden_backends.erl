%% The real backends (B267). Compiled ONLY in the rebar3 `integration` profile (backends/ is its extra_src_dir), with
%% its clients, so a release never carries them; golden_stores refuses a configured backend without them. Composed from
%% the env:
%%
%%   GOLDEN_DATABASE_URL     Postgres  -> golden_pg_store       (the source of truth; migrates its table on open)
%%   GOLDEN_VALKEY_URL       Valkey    -> golden_valkey_store   (read-through cache for get)
%%   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> golden_kafka_store    (publishes item.created to GOLDEN_KAFKA_TOPIC; brod)
%%   GOLDEN_S3_ENDPOINT      MinIO     -> golden_s3_attachments (bucket, keys and region are config, never a literal)
%%
%% Proven only against real backends (integration/, the integration-erlang CI step), never a mock.
-module(golden_backends).
-export([compose/1, migration_lock/0, holder/0, hold/2, held/1, url/1]).

%% The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden").
migration_lock() -> 16#676F6C64656E.

compose(Env) ->
    Store0 = golden_pg_store:new(maps:get("GOLDEN_DATABASE_URL", Env)),
    Store1 = case maps:get("GOLDEN_VALKEY_URL", Env, "") of
                 "" -> Store0;
                 Url -> golden_valkey_store:new(Store0, Url)
             end,
    case maps:get("GOLDEN_KAFKA_BOOTSTRAP", Env, "") of
        "" -> Store1;
        Bootstrap ->
            Topic = case maps:get("GOLDEN_KAFKA_TOPIC", Env, "") of "" -> <<"items">>; T -> list_to_binary(T) end,
            golden_kafka_store:new(Store1, Bootstrap, Topic)
    end.

%% A process that holds one value (a store's client connection, linked to it), so a store's ref can be immutable.
holder() -> spawn(fun() -> hold_loop(undefined) end).
hold(H, Fun) -> H ! {hold, self(), Fun}, receive {held, H, V} -> V end.
held(H) -> H ! {get, self()}, receive {held, H, V} -> V end.

hold_loop(V) ->
    receive
        {hold, From, Fun} -> New = Fun(V), From ! {held, self(), New}, hold_loop(New);
        {get, From} -> From ! {held, self(), V}, hold_loop(V)
    end.

%% scheme://[user[:pass]@]host[:port][/path] as a map.
url(Url) ->
    #{host := Host} = U = uri_string:parse(Url),
    {User, Pass} = case maps:get(userinfo, U, "") of
                       "" -> {"", ""};
                       Info -> case string:split(Info, ":") of [A, B] -> {A, B}; [A] -> {A, ""} end
                   end,
    #{host => Host, port => maps:get(port, U, undefined), user => uri_string:percent_decode(User),
      password => uri_string:percent_decode(Pass), path => string:trim(maps:get(path, U, ""), leading, "/")}.
