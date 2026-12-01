%% C7: the store the env asks for. A configured backend without the integration packages is a startup failure, never a
%% silent fallback to memory. The clients (epgsql, eredis, brod, erlcloud) and backends/ exist only in the rebar3
%% `integration` profile, so a release never carries them. B267.
-module(golden_stores).
-export([from_env/1, missing_backends/0]).

-define(WITHOUT_BACKENDS, <<"GOLDEN_DATABASE_URL is set but the integration packages are not installed">>).

%% What the backends need and this build lacks.
missing_backends() ->
    [atom_to_binary(M) || M <- [golden_backends, epgsql, eredis, brod, erlcloud_s3], code:ensure_loaded(M) =/= {module, M}].

%% golden_backends exists only in the integration profile (checked above by missing_backends/0): called through a
%% variable so xref does not report a release build's missing module as an undefined call.
backends() -> golden_backends.

from_env(Env) ->
    case maps:get("GOLDEN_DATABASE_URL", Env, "") of
        "" -> golden_memory_store:new();
        _ ->
            case missing_backends() of
                [] -> (backends()):compose(Env);
                Missing -> error({bad_config, iolist_to_binary([?WITHOUT_BACKENDS, " (missing: ",
                                                                lists:join(<<", ">>, Missing), ")"])})
            end
    end.
