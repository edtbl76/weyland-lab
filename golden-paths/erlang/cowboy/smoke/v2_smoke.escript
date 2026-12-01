#!/usr/bin/env escript
%% The image's v2 smoke (B267): `bin/golden_cowboy escript smoke/v2_smoke.escript bin/golden_cowboy foreground`, run on
%% the release's own ERTS (relx's `eval` needs an already running node). Puts the release's code on the path and hands
%% over to golden_v2_smoke. Interpreted: the release has no `compiler` application, and a compiled escript needs it
%% (observed: `escript: Internal error: undef` in compile:forms).
-mode(interpret).
main(Args) ->
    [code:add_patha(E) || E <- filelib:wildcard(filename:join(os:getenv("RELEASE_ROOT_DIR"), "lib/*/ebin"))],
    golden_v2_smoke:main(Args).
