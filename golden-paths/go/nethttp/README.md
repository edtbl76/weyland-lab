# Golden path — Go / net/http

Blessed paved-road net/http service. The standard library only: no router, no validation library. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B264.

```
go test -race ./...                        # the contract (every v2 row), the drain, the process-level run
go test -tags deliberate -run DeliberateFailure ./...   # the deliberate failure (proves the lane propagates)
go test -tags backends -run Integration . weyland.lab/golden/shared   # against real backends (the integration-go CI step)
bash scripts/run-lang-tests.sh go          # the CI lane runs this golden path
```

## Deep contract v2, in net/http's idiom

| Row | Here |
|---|---|
| C1 routing | `http.ServeMux` method patterns: `GET /items`, `GET /items/{id}`, `POST /items` |
| C2 validation | by hand: `shared.DecodeItem`, `IntParam`, `ItemID` (the stdlib has no validation library: catalog skip) |
| C3 errors | handlers return an `error`; one adapter (`handle`) writes the envelope and recovers a panic; the `/` catch-all is the 404 |
| C4 middleware | a `func(http.Handler) http.Handler`: `X-Request-ID` + one JSON access-log line |
| C5 metrics | by `r.Pattern`, which the mux sets on the request it routes: the innermost layer passes it out |
| C8 lifecycle | `shared.Serve`: `http.Server.Shutdown` drains, then the store closes |
| C9 tests | `httptest` through the shared harness |
| C10 OpenAPI | skipped: the standard library produces no document |
| C11 tracing | a span started before routing, renamed once `r.Pattern` is known |
| C6 config + C7 DI | `shared.SettingsFrom` (an empty `GOLDEN_GREETING` stops startup); `newApp(appOptions)` closes over the store and settings |

`main()` wraps `run(ctx, env, stdout, stderr)`, the whole service, so the tests start it for real on an ephemeral port
and stop it by ending the context, as SIGTERM does.

**Image:** the server and the stdlib-only v2 smoke (`.smoke`: `./v2smoke ./server`). The backend clients compile only
with `-tags backends`; the default binary refuses `GOLDEN_DATABASE_URL`, and the Dockerfile fails the build if a client
is linked in. The shared half is a synced copy of
[golden-paths-shared/go/](../../../golden-paths-shared/go/README.md) in `shared/`. Scaffold:
`scripts/new-service.sh go/nethttp <your-service>`.
