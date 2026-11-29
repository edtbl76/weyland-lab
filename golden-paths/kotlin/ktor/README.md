# Golden path — Kotlin / Ktor

Blessed paved-road Ktor 3 service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B263.

```
gradle test                                # 21 tests (testApplication), ktlint via gradle ktlintCheck
gradle test -Pselfcheck                    # runs ONLY the deliberate failure (proves the lane propagates)
gradle integrationTest                     # the *IT tests against real backends (the integration-kotlin CI step)
bash scripts/run-lang-tests.sh kotlin      # the CI lane runs this golden path
```

## Deep contract v2, in Ktor's idiom

| Row | Here |
|---|---|
| C1 routing | `routing { }`: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | kotlinx.serialization data classes (strict: a JSON number is not a tag string) + the `RequestValidation` plugin; a bad body, query, id or malformed JSON is **422** with per-field errors |
| C3 errors | one envelope from the `StatusPages` plugin; 500 hides the detail (it goes to the log) |
| C4 middleware | the `CallId` plugin (`X-Request-ID`) + an application plugin: one JSON access-log line per request |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by route template (Micrometer) |
| C6 config | `Settings.fromEnv()`: an empty `GOLDEN_GREETING` stops the module from loading |
| C7 DI | Koin-free: the store and settings are the module's parameters and live in the Application's attributes |
| C8 lifecycle | `ApplicationStarted` opens the store and flips `/ready`; Netty's 20 s shutdown grace period drains, then `ApplicationStopped` closes the store |
| C9 tests | `testApplication`, one test per row |
| C10 OpenAPI | skipped: Ktor produces no native document |
| C11 tracing | the OpenTelemetry Ktor instrumentation (`KtorServerTelemetry`), on only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set; `TracingTest` receives a real span over OTLP/HTTP |

**Image:** the shaded jar plus the shared v2 smoke; the integration clients are `compileOnly`, and the Dockerfile fails
the build if one is shaded in. On SIGTERM the JVM drains and exits 143. Ktor 2 -> 3 and Kotlin 2.4 (owner-approved
2026-11-29): Ktor 2's last release was 2024-11.

The framework-neutral parts are synced copies of [golden-paths-shared/java/](../../../golden-paths-shared/java/README.md)
(ADR-0021), compiled by Gradle beside the Kotlin; Ktor keeps the shared JUnit backend test. Scaffold:
`scripts/new-service.sh kotlin/ktor <your-service>`.
