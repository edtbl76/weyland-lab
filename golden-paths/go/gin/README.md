# Golden path — Go / Gin

Blessed paved-road Gin service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B264.

```
go test -race ./...                        # the contract (every v2 row), the drain, the process-level run
go test -tags deliberate -run DeliberateFailure ./...   # the deliberate failure (proves the lane propagates)
go test -tags backends -run Integration . weyland.lab/golden/shared   # against real backends (the integration-go CI step)
bash scripts/run-lang-tests.sh go          # the CI lane runs this golden path
```

## Deep contract v2, in Gin's idiom

| Row | Here |
|---|---|
| C1 routing | `r.GET("/items/:id")` and friends |
| C2 validation | `binding` tags on `shared/bind.ItemIn` (Gin bundles validator/v10), named by JSON field |
| C3 errors | handlers record `c.Error`; one middleware writes the envelope and recovers a panic; `NoRoute` is the 404 |
| C4 middleware | `gin.HandlerFunc`: `X-Request-ID` + one JSON access-log line |
| C5 metrics | by `c.FullPath()` (Gin routes before middleware runs) |
| C8 lifecycle | `shared.Serve` (the engine is an `http.Handler`) |
| C9 tests | `httptest` through the shared harness |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | a server span per request named with `c.FullPath()` |
| C6 config + C7 DI | `shared.SettingsFrom` (an empty `GOLDEN_GREETING` stops startup); `newApp(appOptions)` closes over the store and settings |

`main()` wraps `run(ctx, env, stdout, stderr)`, the whole service, so the tests start it for real on an ephemeral port
and stop it by ending the context, as SIGTERM does.

**Image:** the server and the stdlib-only v2 smoke (`.smoke`: `./v2smoke ./server`). The backend clients compile only
with `-tags backends`; the default binary refuses `GOLDEN_DATABASE_URL`, and the Dockerfile fails the build if a client
is linked in. The shared half is a synced copy of
[golden-paths-shared/go/](../../../golden-paths-shared/go/README.md) in `shared/`. Scaffold:
`scripts/new-service.sh go/gin <your-service>`.
