%% C7's default store: in memory, a process the runtime owns (not linked: the runtime closes it). B267.
-module(golden_memory_store).
-behaviour(golden_store).
-export([new/0, closed/1, open/1, close/1, create/3, get/2, list/3]).

new() -> {?MODULE, spawn(fun() -> loop(#{items => #{}, closed => false}) end)}.

closed({?MODULE, Pid}) -> ask(Pid, closed).

open(Pid) -> ask(Pid, open).
close(Pid) -> ask(Pid, close).
create(Pid, Name, Tags) -> ask(Pid, {create, Name, Tags}).
get(Pid, Id) -> ask(Pid, {get, Id}).
list(Pid, Limit, Offset) -> ask(Pid, {list, Limit, Offset}).

ask(Pid, Msg) ->
    Ref = monitor(process, Pid),
    Pid ! {Ref, self(), Msg},
    receive
        {Ref, Answer} -> demonitor(Ref, [flush]), Answer;
        {'DOWN', Ref, _, _, Why} -> error({store_down, Why})
    end.

loop(#{items := Items} = S) ->
    receive
        {Ref, From, Msg} ->
            {Answer, Next} = handle(Msg, S, Items),
            From ! {Ref, Answer},
            loop(Next)
    end.

handle(closed, S, _) -> {maps:get(closed, S), S};
handle(open, S, _) -> {ok, S#{closed := false}};
handle(close, S, _) -> {ok, S#{closed := true}};
handle({create, Name, Tags}, S, Items) ->
    Item = #{id => map_size(Items) + 1, name => Name, tags => Tags},
    {Item, S#{items := Items#{map_size(Items) + 1 => Item}}};
handle({get, Id}, S, Items) -> {maps:get(Id, Items, undefined), S};
handle({list, Limit, Offset}, S, Items) ->
    Sorted = [I || {_, I} <- lists:sort(maps:to_list(Items))],
    {lists:sublist(lists:nthtail(min(Offset, length(Sorted)), Sorted), Limit), S}.
