# Golden path — Julia / Oxygen.jl

Blessed paved-road Oxygen.jl service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
julia --project=. -e 'using Pkg; Pkg.test()'      # the contract in-process and main.jl for real (test/runtests.jl)
GOLDEN_SELFCHECK=1 julia --project=. -e 'using Pkg; Pkg.test()'   # the deliberate failure (proves the lane propagates)
julia --project=integration -t 4 integration/items_backends.jl   # Postgres (the integration-julia CI step; after
                                                                 # Pkg.instantiate() in integration/)
julia --project=. main.jl                         # serve on $PORT (default 8080); stop with SIGUSR2
```

## Deep contract v2, in Oxygen's idiom

| Row | Here |
|---|---|
| C1 routing | Oxygen's `@get`/`@post`: `GET /items`, `GET /items/{id}`, `POST /items` (`src/app.jl`) |
| C2 validation | by hand over JSON3 (no validation library in common use); a bad body, query, id or JSON is a 422 naming the field; the id arrives as a string, because a typed `id::Int` that fails to parse is Oxygen's own 500 |
| C3 errors | a route throws an `ApiError`; one middleware answers it, and anything else as a 500 whose detail goes to the log. `serve` and `internalrequest` both run with `catch_errors=false`, so every exception reaches that middleware; the router's plain 404 and 405 become the envelope too |
| C4 middleware | the same middleware: `X-Request-ID` + one JSON access-log line (Oxygen's own access log is off) |
| C5 metrics | Prometheus text written by hand (`src/metrics.jl`), by the template the router matched (`req.context[:route]`) |
| C6 config | `settings_from_env` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the installed `Runtime`: its store, settings and metrics (Julia has no native DI) |
| C8 lifecycle | the store opens before serving; SIGUSR2 (the image's `STOPSIGNAL`): not ready, HTTP.jl's graceful close (waits for in-flight requests), then the store closes (`src/server.jl`) |
| C9 tests | in-process through `Oxygen.internalrequest` (the router and middleware the server runs), and `main.jl` for real |
| C10 OpenAPI | Oxygen's own document, `GET /openapi.json` |
| C11 tracing | skipped: no maintained OpenTelemetry SDK for Julia (owner, 2026-12-01) |

**Why SIGUSR2.** Julia's runtime ends the process on SIGTERM itself (it prints `signal 15: Terminated` and exits 143,
with no hook and no `atexit`), and it delivers SIGINT as an `InterruptException` into whichever task is running, so an
in-flight request answers 500. `src/server.jl` watches SIGUSR2 with libuv's own signal handle on Julia's event loop,
and the Dockerfile's `STOPSIGNAL SIGUSR2` makes Kubernetes and `docker stop` send it. OpenResty's path does the same
with SIGQUIT.

**Dependencies:** the Manifest pins every package. Postgres (the integration tier) is the `GoldenPgStoreExt` package
extension on a weak dependency, LibPQ 1.18.0: `Pkg.instantiate()` never installs it, the Dockerfile fails if it is
there, and a configured `GOLDEN_DATABASE_URL` stops startup instead of falling back to memory. `integration/` is its
own environment: this path, LibPQ, and the main Manifest's versions unchanged (TimeZones held at 1.22.4 for the 14-day
rule). The long tail's integration tier is Postgres only, by design.

**Coverage:** Julia's own `--code-coverage`, ratcheted in the test lane; the servers the process tests start write
their own `.cov` files, merged per line with the test process's.

**Image:** `julia:1.11.9`, rootless (uid 10001). `.smoke`: `sh smoke/v2_smoke.sh julia --project=. main.jl` (the long
tail's shared POSIX-sh smoke, a synced copy of [golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).
Scaffold: `scripts/new-service.sh julia/oxygen <your-service>`.
