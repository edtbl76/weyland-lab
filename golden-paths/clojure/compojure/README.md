# Golden path — Clojure / Ring + Compojure

Blessed paved-road Clojure service: the Compojure routing DSL (`routes`), with `wrap-routes` naming each matched template, served by Jetty. **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready`
`/metrics` `/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B263.

```
lein test                                  # 20 tests (clojure.test + ring-mock; ^:integration excluded)
lein test :selfcheck                       # runs ONLY the deliberate failure (proves the lane propagates)
lein with-profile +integration test        # the ^:integration tests against real backends (the integration-clojure CI step)
bash scripts/run-lang-tests.sh clojure     # the CI lane runs this golden path
```

## Deep contract v2

`golden.core` is this path's ROUTING (C1). Everything else is Ring middleware and handlers in `golden.v2`, shared with
the other Clojure path:

| Row | Here |
|---|---|
| C1 routing | the Compojure routing DSL (`routes`), with `wrap-routes` naming each matched template |
| C2 validation | `clojure.spec` (ships with Clojure); a bad body, query, id or malformed JSON is **422** with per-field errors |
| C3 errors | one envelope from the `wrap-envelope` middleware; 500 hides the detail (it goes to the log) |
| C4 middleware | Ring middleware: `X-Request-ID` + one JSON access-log line per request |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by the template the router matched (Prometheus simpleclient) |
| C6 config | `Settings.fromEnv`: an empty `GOLDEN_GREETING` stops the service at startup |
| C7 DI | a plain deps map (`golden.v2/deps`) handed to `make-app` |
| C8 lifecycle | Jetty starts, then the store opens and `/ready` flips; on SIGTERM Jetty drains (a `StatisticsHandler`, 20 s stop timeout), then the store closes |
| C9 tests | clojure.test + ring-mock against `make-app`, one test per row (the shared `golden.contract-test`) |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | a server span per request (the OpenTelemetry Java SDK, by interop) when `OTEL_EXPORTER_OTLP_ENDPOINT` is set |

**Image:** the uberjar plus the shared v2 smoke; the integration clients are in the `:provided` profile, and the
Dockerfile fails the build if one reaches the uberjar. On SIGTERM the JVM drains and exits 143.

Two shared sources sync into this path: [golden-paths-shared/java/](../../../golden-paths-shared/java/README.md) (the
store, settings and backends; ADR-0021, compiled through `:java-source-paths`) and
[golden-paths-shared/clojure/](../../../golden-paths-shared/clojure/README.md) (`golden.v2` and the tests). This path
runs clojure.test, so its `.golden-shared` skips the shared JUnit backend test. Scaffold:
`scripts/new-service.sh clojure/compojure <your-service>`.
