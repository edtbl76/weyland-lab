%% The ItemStore on Postgres (epgsql). One connection: a template, not a pool tuning guide. B267.
-module(golden_pg_store).
-behaviour(golden_store).
-export([new/1, options/1, migrate/1, open/1, close/1, create/3, get/2, list/3]).

-define(ITEMS_TABLE, "CREATE TABLE IF NOT EXISTS items ("
                     "  id   BIGSERIAL PRIMARY KEY,"
                     "  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),"
                     "  tags TEXT[] NOT NULL DEFAULT '{}')").

new(Url) -> {?MODULE, #{url => Url, conn => golden_backends:holder()}}.

%% A postgresql:// URL as epgsql's connect options.
options(Url) ->
    #{host := H, port := P, user := U, password := W, path := D} = golden_backends:url(Url),
    #{host => H, port => case P of undefined -> 5432; _ -> P end, username => U, password => W, database => D}.

open(#{url := Url, conn := Holder}) ->
    C = golden_backends:hold(Holder, fun(_) -> {ok, C} = epgsql:connect(options(Url)), C end),
    migrate(C).

%% Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
%% one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
migrate(C) ->
    Result = epgsql:with_transaction(C, fun(Tx) ->
        {ok, [], []} = epgsql:squery(Tx, "SET LOCAL client_min_messages TO warning"),
        {ok, _, _} = epgsql:equery(Tx, "SELECT pg_advisory_xact_lock($1)", [golden_backends:migration_lock()]),
        {ok, [], []} = epgsql:squery(Tx, ?ITEMS_TABLE),
        ok
    end),
    case Result of ok -> ok; Failed -> error({migration_failed, Failed}) end.

close(#{conn := Holder}) ->
    golden_backends:hold(Holder, fun(undefined) -> undefined; (C) -> epgsql:close(C), undefined end),
    ok.

conn(#{conn := Holder}) ->
    case golden_backends:held(Holder) of undefined -> error(<<"postgres: not open">>); C -> C end.

create(Ref, Name, Tags) ->
    {ok, 1, _, [Row]} = epgsql:equery(conn(Ref), "INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags",
                                      [Name, Tags]),
    item(Row).

get(Ref, Id) ->
    case epgsql:equery(conn(Ref), "SELECT id, name, tags FROM items WHERE id = $1", [Id]) of
        {ok, _, [Row]} -> item(Row);
        {ok, _, []} -> undefined
    end.

list(Ref, Limit, Offset) ->
    {ok, _, Rows} = epgsql:equery(conn(Ref), "SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2", [Limit, Offset]),
    [item(R) || R <- Rows].

item({Id, Name, Tags}) -> #{id => Id, name => Name, tags => Tags}.
