# Golden path — Java / Micronaut

Blessed paved-road Micronaut 4.10 service (JVM mode, compile-time DI). **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics`
`/hello`) and deep contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B263.

```
mvn test                                   # 30 tests (@MicronautTest; @MockBean store and log)
mvn -Pselfcheck test                       # runs ONLY the deliberate failure (proves the lane propagates)
mvn verify -Pintegration                   # the *IT tests against real backends (the integration-jvm CI step)
bash scripts/run-lang-tests.sh java        # the CI lane runs this golden path
```

## Deep contract v2, in Micronaut's idiom

| Row | Here |
|---|---|
| C1 routing | `ItemsController`: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | micronaut-validation on a `@Serdeable @Introspected` record and constrained parameters (build-time processors); a bad body, query, id or malformed JSON is **422** |
| C3 errors | one envelope from global `@Error` handlers (`ErrorHandlers`) |
| C4 middleware | a `@ServerFilter` (`RequestIdFilter`): `X-Request-ID` + one JSON access-log line |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by the matched route template |
| C6 config + C7 DI | a `@Factory` (`Beans`): the settings, and the store, in-memory unless `GOLDEN_DATABASE_URL` is set |
| C8 lifecycle | a `ServerStartupEvent` listener (`Readiness`) opens the store and flips `/ready`; graceful shutdown drains, then the store's bean closes |
| C9 tests | `@MicronautTest`, one test per row (dynamic tests for the case tables) |
| C10 OpenAPI | micronaut-openapi writes the document at compile time; `OpenApiController` serves it at `/openapi.json` |
| C11 tracing | micronaut-tracing-opentelemetry-http + the OTLP exporter, on only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set |

**Micronaut notes:** config is `application.properties`, not YAML (Micronaut 4 reads `application.yml` only with
snakeyaml on the classpath, and silently ignores it otherwise). The AWS SDK's own BOM aligns its modules (the Micronaut
BOM pins older ones). Test compilation skips the OpenAPI processor, or a document of the test controllers alone would
shadow the real one. Serde coerces a scalar into a string (`tags: [1]` binds as `"1"`) and does not name the property on
a shape mismatch (`tags: "x"` is a 422 naming `body`).

**Image:** the shaded jar plus the shared v2 smoke; the Dockerfile fails the build if a client is shaded in. On
SIGTERM the JVM drains and exits 143. The shared parts are synced copies of
[golden-paths-shared/java/](../../../golden-paths-shared/java/README.md) (ADR-0021). Scaffold:
`scripts/new-service.sh java/micronaut <your-service>`.
