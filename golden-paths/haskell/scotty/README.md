# Golden path — Haskell / Scotty

Blessed paved-road Scotty service (on Warp). **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
cabal test contract                                   # in-process (Network.Wai.Test) and the built executable for real
cabal test selfcheck -fselfcheck                      # the deliberate failure (proves the lane propagates)
(cd integration && cabal run exe:items-backends)      # Postgres (the integration-haskell CI step; needs libpq-dev)
cabal run exe:golden-haskell-scotty                   # serve on $PORT (default 8080); SIGTERM drains and stops
```

## Deep contract v2, in Scotty's idiom

`Golden.Core` holds the framework-free rules (settings, stores, the HTTP rules, metrics, the runtime); `Lib` wires them
into Scotty and Warp.

| Row | Here |
|---|---|
| C1 routing | Scotty: `GET /items`, `GET /items/:id`, `POST /items` |
| C2 validation | by hand over aeson (`itemBody`); a bad body, query, id or JSON is a 422 naming the field; `Data.Text` counts characters |
| C3 errors | a route throws an `ApiError`; Scotty's `defaultHandler` answers it, and anything else as a 500 whose detail goes to the log; Scotty's `notFound` route answers the envelope too |
| C4 middleware | a WAI middleware around Scotty's app: `X-Request-ID` (set on the request too, so the error handler sees it) + one JSON access-log line |
| C5 metrics | Prometheus text written by hand, by the route's template: Scotty does not expose the matched route, so the middleware labels from the same route table the routes follow (`routeTable`) |
| C6 config | `settingsFromEnv` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the `Runtime` the routes are built with: its store, settings and metrics |
| C8 lifecycle | the store opens before serving; SIGTERM: not ready, close the listening socket, Warp's graceful shutdown waits for the open connections (`setGracefulShutdownTimeout`), then the store closes |
| C9 tests | hspec: in-process over `goldenApplication`, and the executable for real (cabal puts it on PATH through `build-tool-depends`) |
| C10 OpenAPI | skipped: Scotty produces no native document |
| C11 tracing | hs-opentelemetry 1.0.0.0 over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set (the SDK reads the OTEL environment): one server span per request, named by the route |

**Dependencies:** `cabal.project` sets `index-state` to 2026-11-19, so the solver sees Hackage as it stood then and every
version it picks is at least 14 days old, transitive ones included; `cabal.project.freeze` pins the result. Postgres (the
integration tier) is `integration/`, a package of its own (this one + postgresql-simple 0.7.0.1, its own freeze) that
registers its store with `registerPostgresStore`; the image's build carries no Postgres client, its Dockerfile fails if
the service's freeze names one, and a configured `GOLDEN_DATABASE_URL` stops startup instead. postgresql-libpq is held at
0.10.2.0: 0.11 requires libpq 14.12, and the haskell 9.8 image is Debian bullseye (libpq 13). The long tail's
integration tier is Postgres only, by design.

**Known issue:** the haskell 9.8 images are built on Debian bullseye, past end of life: its security pool returns 404.
The runtime image is bookworm (see the Dockerfile), and the integration step reads libpq from Debian's own archive. A
GHC on a supported Debian is the lasting fix.

**Test runtime:** the test suite is linked `-threaded`: Warp (the C11 test's receiver) needs the threaded runtime, and
without it the receiver accepted connections and never answered.

**Coverage:** GHC's hpc in the test lane, ratcheted: the contract suite's expressions over the library.

**Image:** the executable on `debian:bookworm-slim`, rootless (uid 10001). `.smoke`: `sh smoke/v2_smoke.sh /app/server`
(the long tail's shared POSIX-sh smoke, a synced copy of
[golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)). Scaffold: `scripts/new-service.sh
haskell/scotty <your-service>`.
