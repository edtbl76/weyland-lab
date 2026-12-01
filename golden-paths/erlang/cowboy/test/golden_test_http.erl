%% A raw HTTP/1.1 client for the tests (B267): one request per connection over gen_tcp, so the tests see exactly
%% what the server sent (status, body, X-Request-ID) with nothing in between.
-module(golden_test_http).
-export([call/5, get/2]).

get(Port, Path) ->
    case call(Port, get, Path, undefined, undefined) of
        {S, B, _} -> {S, B}
    end.

%% {Status, Body, XRequestId | undefined}; {0, <<>>, undefined} when nothing answered.
call(Port, Method, Path, Body, Rid) ->
    try
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
        B = case Body of undefined -> <<>>; _ -> Body end,
        RidHeader = case Rid of undefined -> ""; _ -> ["x-request-id: ", Rid, "\r\n"] end,
        Req = [string:uppercase(atom_to_list(Method)), " ", Path, " HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n",
               "content-type: application/json\r\n", RidHeader, "content-length: ", integer_to_list(byte_size(B)),
               "\r\n\r\n", B],
        ok = gen_tcp:send(S, Req),
        Answer = recv_all(S, <<>>),
        gen_tcp:close(S),
        [Head, Rest] = binary:split(Answer, <<"\r\n\r\n">>),
        [_, Status | _] = binary:split(Head, <<" ">>, [global]),
        Echoed = case re:run(Head, "(?i)x-request-id:\\s*(\\S+)", [{capture, all_but_first, binary}]) of
                     {match, [R]} -> R;
                     nomatch -> undefined
                 end,
        {binary_to_integer(Status), string:trim(dechunk(Head, Rest)), Echoed}
    catch _:_ -> {0, <<>>, undefined}
    end.

recv_all(S, Acc) ->
    case gen_tcp:recv(S, 0, 60000) of
        {ok, D} -> recv_all(S, <<Acc/binary, D/binary>>);
        {error, _} -> Acc
    end.

%% Cowboy may send a body chunked; undo it.
dechunk(Head, Body) ->
    case re:run(Head, "(?i)transfer-encoding:\\s*chunked") of
        nomatch -> Body;
        _ -> chunks(Body, <<>>)
    end.

chunks(Bin, Acc) ->
    case binary:split(Bin, <<"\r\n">>) of
        [SizeHex, Rest] ->
            case binary_to_integer(string:trim(SizeHex), 16) of
                0 -> Acc;
                N -> <<Chunk:N/binary, "\r\n", More/binary>> = Rest, chunks(More, <<Acc/binary, Chunk/binary>>)
            end;
        _ -> Acc
    end.
