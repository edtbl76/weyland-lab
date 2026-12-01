%% The process's runtime: the settings, the store, the metrics registry, readiness and the log. The handlers read the
%% installed one (a persistent term); the tests install their own. golden_cowboy_app boots it from the env and closes
%% it after the listener has drained. B267.
-module(golden_runtime).
-export([new/3, from_env/1, install/1, current/0, log/2, stdout/1, ready/1, open/1, draining/1, close/1]).

new(Settings, Store, Log) ->
    #{settings => Settings, store => Store, metrics => golden_metrics:new(), log => Log, ready => atomics:new(1, [])}.

%% C6 + C7 from the env: refuses a bad configuration (error {bad_config, Msg}) before anything serves.
from_env(Env) -> new(golden_settings:from_env(Env), golden_stores:from_env(Env), fun stdout/1).

stdout(Line) -> io:put_chars([Line, $\n]).

install(Runtime) -> persistent_term:put(?MODULE, Runtime).
current() -> persistent_term:get(?MODULE).

log(#{log := Log}, Line) -> Log(Line).
ready(#{ready := R}) -> atomics:get(R, 1) =:= 1.

%% C8: the store opens, then the service is ready.
open(#{store := Store, ready := R}) -> ok = golden_store:open(Store), atomics:put(R, 1, 1).

%% C8: the graceful stop has begun; the service is no longer ready.
draining(#{ready := R}) -> atomics:put(R, 1, 0).

close(#{store := Store} = Runtime) -> draining(Runtime), golden_store:close(Store).
