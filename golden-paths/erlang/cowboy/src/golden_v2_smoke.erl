%% The deep contract v2 smoke sequence (B267; the Erlang twin of v2_smoke.py), run inside the release image:
%%   bin/golden_cowboy eval 'golden_v2_smoke:main(["bin/golden_cowboy", "foreground"]).'
%% starts the server, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope ->
%% X-Request-ID echo. Raw HTTP/1.1 over gen_tcp (no client in the release). Halts 0 every step held, 1 otherwise.
-module(golden_v2_smoke).
-export([main/1]).

main([Cmd | Args]) ->
    Port = list_to_integer(os:getenv("PORT", "8080")),
    Exe = case os:find_executable(Cmd) of false -> filename:absname(Cmd); E -> E end,
    Server = open_port({spawn_executable, Exe}, [exit_status, {args, Args}]),
    Problem = wait(Server, Port, 120),
    {os_pid, OsPid} = erlang:port_info(Server, os_pid),
    os:cmd("kill -TERM " ++ integer_to_list(OsPid)),  % the shell's builtin kill: the slim image has no procps
    receive {Server, {exit_status, _}} -> ok after 40000 -> ok end,
    ok = io:setopts(standard_io, [{encoding, unicode}]),
    case Problem of
        ok -> io:format("SMOKE OK: image serves ~ts /ready, /hello and the deep contract v2 sequence~n", [[8212]]), halt(0);
        _ -> io:format(standard_error, "SMOKE FAIL: ~ts~n", [Problem]), halt(1)
    end.

wait(_Server, _Port, 0) -> "/ready never became ready";
wait(Server, Port, N) ->
    receive {Server, {exit_status, _}} -> "server exited during startup"
    after 0 ->
        case call(Port, "GET", "/ready", <<>>, undefined) of
            {200, _, _} -> sequence(Port);
            _ -> timer:sleep(500), wait(Server, Port, N - 1)
        end
    end.

sequence(Port) ->
    try
        {200, H, _} = call(Port, "GET", "/hello", <<>>, undefined),
        <<"hello, weyland">> = maps:get(<<"message">>, json:decode(H)),
        {201, Made, _} = call(Port, "POST", "/items", <<"{\"name\":\"smoke\",\"tags\":[\"v2\"]}">>, undefined),
        Item = json:decode(Made),
        {200, Got, _} = call(Port, "GET", "/items/" ++ integer_to_list(maps:get(<<"id">>, Item)), <<>>, undefined),
        Item = json:decode(Got),
        {200, Page, _} = call(Port, "GET", "/items?limit=100", <<>>, undefined),
        true = lists:member(Item, maps:get(<<"items">>, json:decode(Page))),
        {404, NF, _} = call(Port, "GET", "/items/999999999", <<>>, undefined),
        <<"not_found">> = code(NF),
        {422, Inv, _} = call(Port, "POST", "/items", <<"{\"name\":\"\"}">>, undefined),
        <<"validation_failed">> = code(Inv),
        {_, _, <<"smoke-rid">>} = call(Port, "GET", "/health", <<>>, "smoke-rid"),
        ok
    catch C:R -> io_lib:format("the v2 sequence failed: ~0p", [{C, R}])
    end.

code(Bin) -> maps:get(<<"code">>, maps:get(<<"error">>, json:decode(Bin))).

call(Port, Method, Path, Body, Rid) ->
    try
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}], 2000),
        RidH = case Rid of undefined -> ""; _ -> ["x-request-id: ", Rid, "\r\n"] end,
        ok = gen_tcp:send(S, [Method, " ", Path, " HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n",
                              "content-type: application/json\r\n", RidH,
                              "content-length: ", integer_to_list(byte_size(Body)), "\r\n\r\n", Body]),
        Answer = recv_all(S, <<>>),
        gen_tcp:close(S),
        [Head, Rest] = binary:split(Answer, <<"\r\n\r\n">>),
        [_, Status | _] = binary:split(Head, <<" ">>, [global]),
        Echoed = case re:run(Head, "(?i)x-request-id:\\s*(\\S+)", [{capture, all_but_first, binary}]) of
                     {match, [R]} -> R;
                     nomatch -> undefined
                 end,
        {binary_to_integer(Status), Rest, Echoed}
    catch _:_ -> {0, <<>>, undefined}
    end.

recv_all(S, Acc) ->
    case gen_tcp:recv(S, 0, 5000) of
        {ok, D} -> recv_all(S, <<Acc/binary, D/binary>>);
        {error, _} -> Acc
    end.
