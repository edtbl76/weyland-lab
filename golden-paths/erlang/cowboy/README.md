# Golden path — Erlang / Cowboy

Blessed paved-road Cowboy 2 service, shipped as a relx release. **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics`
`/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B267.

```
rebar3 eunit                       # the contract over a live listener, and the application in a BEAM of its own
rebar3 as selfcheck eunit          # the deliberate failure (proves the lane propagates)
rebar3 as integration eunit        # real backends (the integration-beam CI step; needs cmake for brod's NIF)
bash scripts/run-lang-tests.sh erlang
```

## Deep contract v2, in Cowboy's idiom

| Row | Here |
|---|---|
| C1 routing | `golden_cowboy_router`: each route with its template and its actions by method; a catch-all for the 404 |
| C2 validation | by hand (`golden_http`): Cowboy has no validation library (the catalog's recorded skip) |
| C3 errors | `golden_cowboy_handler`: a thrown `api_error` is the envelope; anything else a 500 envelope, detail logged |
| C4 middleware | `golden_cowboy_mw` / `golden_cowboy_mw_done` around `cowboy_handler`: `X-Request-ID` + one JSON access line |
| C5 metrics | prometheus.erl on a registry of the runtime's own, by the route template |
| C6 config | `golden_settings` in `start/2`: a bad value stops the application (the release exits 1) |
| C7 DI | the installed `golden_runtime`: its store, settings and metrics |
| C8 lifecycle | `start/2` opens the store before the listener; `prep_stop/1` suspends it and waits for connections (20 s; Ranch alone gives 5 s); `stop/1` closes the store |
| C9 tests | eunit over a live listener, and the application in a BEAM of its own |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | OpenTelemetry over OTLP/HTTP when the endpoint is set: the release only loads the SDK and `golden_tracing:setup/2` configures and starts it |

**Image:** a release on debian-slim, rootless. The integration clients (epgsql, eredis, brod, erlcloud) and `backends/`
exist only in the rebar3 `integration` profile; the Dockerfile fails if one reaches the release, and a configured
`GOLDEN_DATABASE_URL` stops startup. `rebar.lock` is committed. `.smoke`:
`bin/golden_cowboy escript smoke/v2_smoke.escript bin/golden_cowboy foreground` (relx's `eval` needs a running node).
Scaffold: `scripts/new-service.sh erlang/cowboy <your-service>`.
