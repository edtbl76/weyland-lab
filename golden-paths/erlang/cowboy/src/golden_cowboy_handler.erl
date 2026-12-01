%% C1-C3 + C7 (B267): one handler for every route. It runs the route's action for the method; an api_error it throws
%% is the envelope (C2's 422, C3's 404/405/503), anything else is a 500 envelope whose detail goes to the log only.
%% The store, settings and metrics are the installed runtime's (C7): an action never constructs one.
-module(golden_cowboy_handler).
-behaviour(cowboy_handler).
-export([init/2]).

init(Req0, #{route := Route, actions := Actions, rid := Rid} = Opts) ->
    Method = cowboy_req:method(Req0),
    Req = try
              case maps:find(Method, Actions) of
                  {ok, Action} -> action(Action, Req0);
                  error when Route =:= <<"unmatched">> ->
                      throw(golden_http:not_found(<<"no route for ", Method/binary, " ", (cowboy_req:path(Req0))/binary>>));
                  error -> throw(golden_http:method_not_allowed())
              end
          catch
              throw:{api_error, _, _, _, _} = E -> error_reply(E, Rid, Req0);
              _:Reason ->
                  golden_runtime:log(golden_runtime:current(), golden_http:error_line(Rid, Reason)),
                  error_reply(golden_http:internal(), Rid, Req0)
          end,
    {ok, Req, Opts}.

runtime() -> golden_runtime:current().

action(health, Req) -> json(200, #{status => <<"ok">>}, Req);
action(ready, Req) ->
    golden_runtime:ready(runtime()) orelse throw(golden_http:not_ready()),
    json(200, #{status => <<"ready">>}, Req);
action(hello, Req) ->
    #{settings := #{greeting := Greeting}, metrics := Metrics} = runtime(),
    golden_metrics:hello(Metrics),
    json(200, #{service => golden_cowboy_app:service(), message => Greeting}, Req);
action(metrics, Req) ->
    Body = golden_metrics:render(maps:get(metrics, runtime())),
    reply(200, <<"text/plain; version=0.0.4">>, Body, Req);
action(index, Req) ->
    Qs = cowboy_req:parse_qs(Req),
    Limit = golden_http:int_param(<<"limit">>, proplists:get_value(<<"limit">>, Qs), 20, 1, 100),
    Offset = golden_http:int_param(<<"offset">>, proplists:get_value(<<"offset">>, Qs), 0, 0, 2147483647),
    Items = golden_store:list(maps:get(store, runtime()), Limit, Offset),
    json(200, #{items => Items, limit => Limit, offset => Offset}, Req);
action(show, Req) ->
    Id = golden_http:item_id(cowboy_req:binding(id, Req)),
    case golden_store:get(maps:get(store, runtime()), Id) of
        undefined -> throw(golden_http:not_found(iolist_to_binary(io_lib:format("item ~b not found", [Id]))));
        Item -> json(200, Item, Req)
    end;
action(create, Req0) ->
    {ok, Raw, Req} = cowboy_req:read_body(Req0),
    #{name := Name, tags := Tags} = golden_http:item_body(Raw),
    json(201, golden_store:create(maps:get(store, runtime()), Name, Tags), Req);
action(boom, Req) ->
    test_routes() orelse throw(no_route(Req)),
    error(<<"secret detail">>);
action(slow, Req) ->
    test_routes() orelse throw(no_route(Req)),
    Gate = os:getenv("GOLDEN_SLOW_GATE"),
    ok = file:write_file(filename:join(Gate, "entered"), <<>>),
    wait_for(filename:join(Gate, "release")),
    json(200, #{done => true}, Req).

no_route(Req) -> golden_http:not_found(<<"no route for GET ", (cowboy_req:path(Req))/binary>>).
test_routes() -> os:getenv("GOLDEN_TEST_ROUTES") =:= "1".
wait_for(F) -> case filelib:is_file(F) of true -> ok; false -> timer:sleep(50), wait_for(F) end.

json(Status, Data, Req) -> reply(Status, <<"application/json">>, json:encode(Data), Req).

reply(Status, Type, Body, Req) ->
    Sent = cowboy_req:reply(Status, #{<<"content-type">> => Type}, Body, Req),
    Sent#{golden_status => Status}.

error_reply({api_error, Status, _, _, _} = E, Rid, Req) ->
    reply(Status, <<"application/json">>, golden_http:envelope(E, Rid), Req).
