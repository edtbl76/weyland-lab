%% C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B267.
-module(golden_settings).
-export([from_env/1, env/0]).

-define(DEFAULT_GREETING, <<"hello, weyland">>).
-define(EMPTY_GREETING, <<"GOLDEN_GREETING must not be empty">>).

%% The process environment as a map of strings.
env() -> maps:from_list([list_to_tuple(string:split(KV, "=")) || KV <- os:getenv(), string:find(KV, "=") =/= nomatch]).

from_env(Env) ->
    Greeting = unicode:characters_to_binary(maps:get("GOLDEN_GREETING", Env, binary_to_list(?DEFAULT_GREETING))),
    case string:trim(Greeting) of
        <<>> -> error({bad_config, ?EMPTY_GREETING});
        _ -> #{greeting => Greeting}
    end.
