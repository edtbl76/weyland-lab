%% Deep contract v2 (B267): the service for REAL, a BEAM of its own (`erl` on the test build's code paths, the app
%% started permanent, as the release starts it), on a free port: start and SIGTERM, the startup refusals (C6), the
%% drain (C8) and an exported span (C11). The BEAM takes SIGTERM as a graceful stop (init:stop/0).
-module(golden_cowboy_process_tests).

-include_lib("eunit/include/eunit.hrl").

process_test_() ->
    [{timeout, 120, fun serves_until_sigterm/0},
     {timeout, 180, fun refuses_bad_configuration/0},
     {timeout, 120, fun drains_in_flight/0},
     {timeout, 120, fun exports_a_span/0}].

free_port() ->
    {ok, L} = gen_tcp:listen(0, []),
    {ok, P} = inet:port(L),
    gen_tcp:close(L),
    P.

%% Starts the service with Env; runs Fun(Port, Proc, OutFile); makes sure the process is gone afterwards.
with_server(Env, Fun) ->
    Port = free_port(),
    Out = filename:join("/tmp", "golden-" ++ integer_to_list(erlang:unique_integer([positive])) ++ ".log"),
    Paths = string:join(["-pa " ++ D || D <- filelib:wildcard("_build/test/lib/*/ebin")], " "),
    Start = "case application:ensure_all_started(golden_cowboy, permanent) of {ok, _} -> ok; _ -> halt(1) end.",
    Cmd = "exec erl -noshell " ++ Paths ++ " -eval '" ++ Start ++ "' > " ++ Out ++ " 2>&1",
    Vars = [{"PORT", integer_to_list(Port)} | maps:to_list(Env)],
    P = open_port({spawn_executable, "/bin/sh"}, [exit_status, {args, ["-c", Cmd]}, {env, Vars}]),
    {os_pid, OsPid} = erlang:port_info(P, os_pid),
    try Fun(Port, {P, OsPid}, Out)
    after os:cmd("kill -KILL " ++ integer_to_list(OsPid) ++ " 2>/dev/null")
    end.

out(F) -> {ok, B} = file:read_file(F), B.
has(Bin, Needle) -> binary:match(Bin, Needle) =/= nomatch.
term({_, OsPid}) -> os:cmd("kill -TERM " ++ integer_to_list(OsPid)).

wait_ready(Port, {P, _} = Proc) -> wait_ready(Port, Proc, 240, P).
wait_ready(_Port, _Proc, 0, _) -> false;
wait_ready(Port, Proc, N, P) ->
    receive {P, {exit_status, S}} -> error({server_exited_during_startup, S}) after 0 -> ok end,
    case golden_test_http:get(Port, "/ready") of
        {200, _} -> true;
        _ -> timer:sleep(250), wait_ready(Port, Proc, N - 1, P)
    end.

exit_status({P, _}, Seconds) ->
    receive {P, {exit_status, S}} -> S after Seconds * 1000 -> error({did_not_exit_within, Seconds}) end.

serves_until_sigterm() ->
    with_server(#{}, fun(Port, Proc, Out) ->
        ?assert(wait_ready(Port, Proc)),
        ?assert(has(out(Out), <<"\"event\":\"started\"">>)),
        term(Proc),
        ?assertEqual({0, ok}, {exit_status(Proc, 40), ok}),
        ?assert(has(out(Out), <<"\"event\":\"store_closed\"">>))
    end).

refuses_bad_configuration() ->
    [with_server(#{Key => Value}, fun(_Port, Proc, Out) ->
         ?assertNotEqual(0, exit_status(Proc, 60)),
         ?assertEqual({Key, true}, {Key, has(out(Out), Says)})
     end) || {Key, Value, Says} <- [{"GOLDEN_GREETING", " ", <<"GOLDEN_GREETING must not be empty">>},
                                    {"GOLDEN_DATABASE_URL", "postgresql://x", <<"integration packages are not installed">>}]].

drains_in_flight() ->
    Gate = filename:join("/tmp", "gate-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Gate, "x")),
    with_server(#{"GOLDEN_TEST_ROUTES" => "1", "GOLDEN_SLOW_GATE" => Gate}, fun(Port, Proc, Out) ->
        ?assert(wait_ready(Port, Proc)),
        Me = self(),
        spawn_link(fun() -> Me ! {slow, golden_test_http:get(Port, "/slow")} end),
        wait_file(filename:join(Gate, "entered"), 200),
        ?assert(filelib:is_file(filename:join(Gate, "entered"))),
        term(Proc),
        timer:sleep(500),
        ?assertNot(has(out(Out), <<"store_closed">>)),  % the store closed while a request was in flight
        %% Held past Ranch's 5 s connection shutdown: a request that short would finish even without the app's drain
        %% (observed: a DRAIN_MS of 0 still passed at 0.5 s), so only a longer one proves the drain.
        timer:sleep(6000),
        ?assertNot(has(out(Out), <<"store_closed">>)),
        ok = file:write_file(filename:join(Gate, "release"), <<>>),
        receive {slow, Answer} -> ?assertEqual({200, <<"{\"done\":true}">>}, Answer) after 30000 -> error(no_answer) end,
        ?assertEqual(0, exit_status(Proc, 40)),
        ?assert(has(out(Out), <<"store_closed">>))
    end).

wait_file(_F, 0) -> ok;
wait_file(F, N) -> case filelib:is_file(F) of true -> ok; false -> timer:sleep(50), wait_file(F, N - 1) end.

exports_a_span() ->
    Me = self(),
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true}]),
    {ok, RPort} = inet:port(L),
    Receiver = spawn(fun() -> receive_spans(L, Me) end),
    with_server(#{"OTEL_EXPORTER_OTLP_ENDPOINT" => "http://127.0.0.1:" ++ integer_to_list(RPort)}, fun(Port, Proc, Out) ->
        ?assert(wait_ready(Port, Proc)),
        ?assertMatch({200, _}, golden_test_http:get(Port, "/health")),
        term(Proc),
        ?assertEqual(0, exit_status(Proc, 40)),
        Body = collect_spans(<<>>, 20000),
        ?assertEqual({true, true, ok}, {has(Body, <<"golden-erlang-cowboy">>), has(Body, <<"GET /health">>), ok}),
        _ = Out
    end),
    exit(Receiver, kill).

collect_spans(Acc, Ms) ->
    case has(Acc, <<"GET /health">>) of
        true -> Acc;
        false -> receive {span_body, B} -> collect_spans(<<Acc/binary, B/binary>>, Ms) after Ms -> Acc end
    end.

receive_spans(L, Owner) ->
    {ok, C} = gen_tcp:accept(L),
    {Head, Body} = read_request(C, <<>>),
    gen_tcp:send(C, <<"HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n">>),
    gen_tcp:close(C),
    case has(Head, <<"/v1/traces">>) of true -> Owner ! {span_body, Body}; false -> ok end,
    receive_spans(L, Owner).

read_request(C, Acc) ->
    case binary:split(Acc, <<"\r\n\r\n">>) of
        [Head, Body] ->
            Len = case re:run(Head, "(?i)content-length:\\s*(\\d+)", [{capture, all_but_first, binary}]) of
                      {match, [N]} -> binary_to_integer(N);
                      nomatch -> 0
                  end,
            read_body(C, Head, Body, Len);
        _ ->
            {ok, D} = gen_tcp:recv(C, 0, 10000),
            read_request(C, <<Acc/binary, D/binary>>)
    end.

read_body(_C, Head, Body, Len) when byte_size(Body) >= Len -> {Head, Body};
read_body(C, Head, Body, Len) ->
    {ok, D} = gen_tcp:recv(C, 0, 10000),
    read_body(C, Head, <<Body/binary, D/binary>>, Len).
