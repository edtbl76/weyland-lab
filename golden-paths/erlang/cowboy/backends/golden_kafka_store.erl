%% Publishes item.created to Kafka (Redpanda) after each create (brod, pure Erlang); an undelivered event is an error on
%% that request, never silent. B267.
-module(golden_kafka_store).
-behaviour(golden_store).
-export([new/3, endpoints/1, open/1, close/1, create/3, get/2, list/3]).

new(Inner, Bootstrap, Topic) ->
    Client = list_to_atom("golden_kafka_" ++ integer_to_list(erlang:unique_integer([positive]))),
    {?MODULE, #{inner => Inner, bootstrap => Bootstrap, topic => Topic, client => Client}}.

%% host:port[,host:port] as brod's endpoints.
endpoints(Bootstrap) ->
    [begin [H, P] = string:split(string:trim(HP), ":"), {H, list_to_integer(P)} end || HP <- string:split(Bootstrap, ",", all)].

open(#{inner := Inner, bootstrap := Bootstrap, topic := Topic, client := Client}) ->
    ok = golden_store:open(Inner),
    {ok, _} = application:ensure_all_started(brod),
    ok = brod:start_client(endpoints(Bootstrap), Client, [{auto_start_producers, true}, {allow_topic_auto_creation, true}]),
    ok = brod:start_producer(Client, Topic, [{required_acks, -1}]).

close(#{inner := Inner, client := Client}) ->
    brod:stop_client(Client),
    golden_store:close(Inner).

get(#{inner := Inner}, Id) -> golden_store:get(Inner, Id).
list(#{inner := Inner}, Limit, Offset) -> golden_store:list(Inner, Limit, Offset).

create(#{inner := Inner, topic := Topic, client := Client}, Name, Tags) ->
    #{id := Id} = Made = golden_store:create(Inner, Name, Tags),
    Payload = json:encode(#{type => <<"item.created">>, item => Made}),
    case brod:produce_sync(Client, Topic, 0, integer_to_binary(Id), iolist_to_binary(Payload)) of
        ok -> Made;
        {error, Reason} -> error(iolist_to_binary(io_lib:format("item.created for ~b was not delivered: ~0p", [Id, Reason])))
    end.
