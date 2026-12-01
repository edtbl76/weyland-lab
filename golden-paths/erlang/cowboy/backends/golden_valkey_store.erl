%% A read-through Valkey cache in front of another store (eredis speaks Valkey's protocol). B267.
-module(golden_valkey_store).
-behaviour(golden_store).
-export([new/2, hits/1, open/1, close/1, create/3, get/2, list/3]).

-define(TTL, "60").

new(Inner, Url) -> {?MODULE, #{inner => Inner, url => Url, conn => golden_backends:holder(), hits => counters:new(1, [])}}.

hits({?MODULE, #{hits := H}}) -> counters:get(H, 1).

open(#{inner := Inner, url := Url, conn := Holder}) ->
    ok = golden_store:open(Inner),
    #{host := Host, port := Port, path := Db} = golden_backends:url(Url),
    C = golden_backends:hold(Holder, fun(_) ->
        {ok, C} = eredis:start_link([{host, Host}, {port, Port}, {database, case Db of "" -> 0; _ -> list_to_integer(Db) end}]),
        C
    end),
    {ok, <<"PONG">>} = eredis:q(C, ["PING"]),  % fail at startup, not on the first request
    ok.

close(#{inner := Inner, conn := Holder}) ->
    golden_backends:hold(Holder, fun(undefined) -> undefined; (C) -> eredis:stop(C), undefined end),
    golden_store:close(Inner).

create(#{inner := Inner}, Name, Tags) -> golden_store:create(Inner, Name, Tags).
list(#{inner := Inner}, Limit, Offset) -> golden_store:list(Inner, Limit, Offset).

get(#{inner := Inner, conn := Holder, hits := Hits}, Id) ->
    C = golden_backends:held(Holder),
    Key = ["item:", integer_to_list(Id)],
    case eredis:q(C, ["GET", Key]) of
        {ok, undefined} ->
            Found = golden_store:get(Inner, Id),
            Found =/= undefined andalso eredis:q(C, ["SET", Key, json:encode(Found), "EX", ?TTL]),
            Found;
        {ok, Cached} ->
            counters:add(Hits, 1, 1),
            #{<<"id">> := I, <<"name">> := N, <<"tags">> := T} = json:decode(Cached),
            #{id => I, name => N, tags => T}
    end.
