%% A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash). B267.
-module(golden_broken_store).
-behaviour(golden_store).
-export([open/1, close/1, create/3, get/2, list/3]).

open(_) -> ok.
close(_) -> ok.
create(_, _, _) -> error(<<"store detail: connection reset">>).
get(_, _) -> error(<<"store detail: connection reset">>).
list(_, _, _) -> error(<<"store detail: connection reset">>).
