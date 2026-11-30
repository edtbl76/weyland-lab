# Golden path — Go / Echo v5

Blessed paved-road Echo v5 service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B264.

```
go test -race ./...                        # the contract (every v2 row), the drain, the process-level run
go test -tags deliberate -run DeliberateFailure ./...   # the deliberate failure (proves the lane propagates)
go test -tags backends -run Integration . weyland.lab/golden/shared   # against real backends (the integration-go CI step)
bash scripts/run-lang-tests.sh go          # the CI lane runs this golden path
```

## Deep contract v2, in Echo v5's idiom

| Row | Here |
|---|---|
| C1 routing | `e.GET("/items/:id")` and friends |
| C2 validation | `c.Bind` + `c.Validate` (`e.Validator` is validator/v10 from `shared/bind`) |
| C3 errors | handlers return errors; one middleware writes the envelope (the router's `ErrNotFound` arrives there too) and recovers a panic; `HTTPErrorHandler` is the last resort |
| C4 middleware | `echo.MiddlewareFunc`: `X-Request-ID` + one JSON access-log line |
| C5 metrics | by `c.RouteInfo().Path` (v5 routes before `Use` middleware runs) |
| C8 lifecycle | `shared.Serve` (Echo is an `http.Handler`) |
| C9 tests | `httptest` through the shared harness |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | a server span per request named with the route template |
| C6 config + C7 DI | `shared.SettingsFrom` (an empty `GOLDEN_GREETING` stops startup); `newApp(appOptions)` closes over the store and settings |

`main()` wraps `run(ctx, env, stdout, stderr)`, the whole service, so the tests start it for real on an ephemeral port
and stop it by ending the context, as SIGTERM does.

**Image:** the server and the stdlib-only v2 smoke (`.smoke`: `./v2smoke ./server`). The backend clients compile only
with `-tags backends`; the default binary refuses `GOLDEN_DATABASE_URL`, and the Dockerfile fails the build if a client
is linked in. The shared half is a synced copy of
[golden-paths-shared/go/](../../../golden-paths-shared/go/README.md) in `shared/`. Scaffold:
`scripts/new-service.sh go/echo <your-service>`.
