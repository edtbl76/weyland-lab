# Golden path — Scala / http4s

Blessed paved-road functional-Scala service (cats-effect + http4s Ember). **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics`
`/hello`) and deep contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B263.

```
sbt test                                   # 29 tests (the HttpApp run in-process, munit-cats-effect); sbt scalafmtCheckAll
sbt -Dselfcheck=true test                  # runs ONLY the deliberate failure (proves the lane propagates)
sbt -Dintegration=true test                # the *IT suites against real backends (the integration-scala CI step)
bash scripts/run-lang-tests.sh scala       # the CI lane runs this golden path
```

## Deep contract v2, in http4s's idiom

| Row | Here |
|---|---|
| C1 routing | the http4s DSL: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | circe decoders bind the typed body (a number is not a tag string), the rules on top; a bad body, query, id or malformed JSON is **422** with per-field errors |
| C3 errors | one envelope from the `HttpApp`'s own error handling; 500 hides the detail (it goes to the log) |
| C4 middleware | http4s middleware (`HttpApp => HttpApp`): `X-Request-ID` + one JSON access-log line per request |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by route template (Prometheus simpleclient, a registry per app) |
| C6 config | `Settings.fromEnv()` before the server starts: an empty `GOLDEN_GREETING` stops it |
| C7 DI | constructor injection: `Main.httpApp(settings, store, ready, log, ...)` is a plain function of its dependencies |
| C8 lifecycle | `Resource`: the server, then the store (opened, then `/ready` flips); released in reverse, and Ember's 20 s shutdown timeout drains first |
| C9 tests | the `HttpApp` run in-process (munit-cats-effect), one test per row |
| C10 OpenAPI | skipped: http4s produces no native document |
| C11 tracing | a server span per request (`Tracing.middleware`, the OpenTelemetry Java SDK) when `OTEL_EXPORTER_OTLP_ENDPOINT` is set |

**Image:** the native-packager stage plus the shared v2 smoke; the integration clients are `Provided`, and the
Dockerfile fails the build if one is staged. On SIGTERM the JVM drains and exits 143.

The framework-neutral parts are synced copies of [golden-paths-shared/java/](../../../golden-paths-shared/java/README.md)
(ADR-0021), compiled by sbt from `src/main/java`. This path runs munit, not JUnit 5, so its `.golden-shared` skips the
shared JUnit backend test and `ItemsBackendsIT.scala` covers the same cases. Scaffold:
`scripts/new-service.sh scala/http4s <your-service>`.
