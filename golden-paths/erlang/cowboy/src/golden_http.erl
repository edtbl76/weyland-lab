%% The HTTP-side rules: the error envelope (C3), the request id and access-log line (C4), the query and id rules and
%% the body's rules (C2; by hand, Cowboy has no validation library: the catalog's recorded skip). An api_error is
%% thrown as {api_error, Status, Code, Message, Fields}. B267.
-module(golden_http).
-export([envelope/2, request_id/1, access_line/5, error_line/2, int_param/5, item_id/1, item_body/1, not_found/1,
         invalid/1, not_ready/0, internal/0, method_not_allowed/0]).

invalid(Fields) -> {api_error, 422, <<"validation_failed">>, <<"the request is invalid">>, Fields}.
not_found(Message) -> {api_error, 404, <<"not_found">>, Message, []}.
not_ready() -> {api_error, 503, <<"not_ready">>, <<"the service is starting">>, []}.
internal() -> {api_error, 500, <<"internal">>, <<"internal error">>, []}.
method_not_allowed() -> {api_error, 405, <<"method_not_allowed">>, <<"method not allowed">>, []}.

%% C3's one error shape: {"error": {code, message, request_id[, fields]}}.
envelope({api_error, _, Code, Message, Fields}, Rid) ->
    Body = #{code => Code, message => Message, request_id => Rid},
    iolist_to_binary(json:encode(#{error => case Fields of [] -> Body; _ -> Body#{fields => Fields} end})).

%% The id to use: the one sent, or a new 32-hex one.
request_id(undefined) -> binary:encode_hex(crypto:strong_rand_bytes(16), lowercase);
request_id(<<>>) -> request_id(undefined);
request_id(Sent) -> Sent.

%% C4's JSON access-log line, in the order every ecosystem writes it (a map would not keep the order).
access_line(Method, Path, Status, Rid, Seconds) ->
    Pairs = [{method, Method}, {path, Path}, {status, Status}, {request_id, Rid},
             {duration_ms, round(Seconds * 1000000) / 1000}],
    iolist_to_binary(["{", lists:join(",", [[json:encode(atom_to_binary(K)), ":", json:encode(V)] || {K, V} <- Pairs]), "}"]).

%% The log line for an unhandled error (its detail never reaches the client).
error_line(Rid, Reason) ->
    Detail = case Reason of B when is_binary(B) -> B; _ -> iolist_to_binary(io_lib:format("~0p", [Reason])) end,
    iolist_to_binary(json:encode(#{event => <<"unhandled_error">>, request_id => Rid, error => Detail})).

%% C2's rule for a query parameter: the default when absent, else an int in [Low, High] or a 422 naming it.
int_param(_Name, undefined, Default, _Low, _High) -> Default;
int_param(Name, Raw, _Default, Low, High) ->
    case string:to_integer(Raw) of
        {N, <<>>} when N >= Low, N =< High -> N;
        {N, <<>>} when is_integer(N) ->
            throw(invalid([#{field => Name, message => iolist_to_binary(io_lib:format("must be between ~b and ~b", [Low, High]))}]));
        _ -> throw(invalid([#{field => Name, message => <<"must be an integer">>}]))
    end.

%% C2's rule for the path id: a positive integer or a 422 naming it.
item_id(Raw) ->
    case string:to_integer(Raw) of
        {N, <<>>} when N >= 1 -> N;
        _ -> throw(invalid([#{field => <<"id">>, message => <<"must be a positive integer">>}]))
    end.

%% C2: the body (name 1-64 characters, at most 5 tags, each a string); every failing field named. Malformed JSON 422.
item_body(Raw) ->
    Body = try json:decode(Raw)
           catch _:_ -> throw(invalid([#{field => <<"body">>, message => <<"malformed JSON">>}]))
           end,
    is_map(Body) orelse throw(invalid([#{field => <<"body">>, message => <<"must be a JSON object">>}])),
    Name = maps:get(<<"name">>, Body, undefined),
    Tags = maps:get(<<"tags">>, Body, []),
    Fields = [F || F <- [name_error(Name), tags_error(Tags)], F =/= ok],
    Fields =:= [] orelse throw(invalid(Fields)),
    #{name => Name, tags => case Tags of null -> []; _ -> Tags end}.

name_error(undefined) -> #{field => <<"name">>, message => <<"is required">>};
name_error(N) when is_binary(N) ->
    case string:length(N) of
        L when L >= 1, L =< 64 -> ok;
        _ -> #{field => <<"name">>, message => <<"must be 1-64 characters">>}
    end;
name_error(_) -> #{field => <<"name">>, message => <<"must be a string">>}.

tags_error(null) -> ok;
tags_error(T) when is_list(T), length(T) =< 5 ->
    case lists:all(fun is_binary/1, T) of true -> ok; false -> #{field => <<"tags">>, message => <<"must be a list of strings">>} end;
tags_error(T) when is_list(T) -> #{field => <<"tags">>, message => <<"must have at most 5 items">>};
tags_error(_) -> #{field => <<"tags">>, message => <<"must be a list of strings">>}.
