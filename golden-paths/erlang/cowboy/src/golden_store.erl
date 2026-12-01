%% C7: the store the handlers depend on, behind a behaviour. A store is a {Module, Ref} pair the runtime injects; the
%% handlers never construct one. B267.
-module(golden_store).
-export([open/1, close/1, create/3, get/2, list/3]).

-callback open(term()) -> ok.
-callback close(term()) -> ok.
-callback create(term(), binary(), [binary()]) -> map().
-callback get(term(), pos_integer()) -> map() | undefined.
-callback list(term(), pos_integer(), non_neg_integer()) -> [map()].

open({M, R}) -> M:open(R).
close({M, R}) -> M:close(R).
create({M, R}, Name, Tags) -> M:create(R, Name, Tags).
get({M, R}, Id) -> M:get(R, Id).
list({M, R}, Limit, Offset) -> M:list(R, Limit, Offset).
