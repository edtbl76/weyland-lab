# Golden path — Java / Spring Boot

Blessed paved-road Spring Boot 3.5 service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B263.

```
mvn test                                   # 31 tests (MockMvc; DrainTest and TracingTest start the real app)
mvn -Pselfcheck test                       # runs ONLY the deliberate failure (proves the lane propagates)
mvn verify -Pintegration                   # the *IT tests against real backends (the integration-jvm CI step)
bash scripts/run-lang-tests.sh java        # the CI lane runs this golden path
```

## Deep contract v2, in Spring's idiom

| Row | Here |
|---|---|
| C1 routing | `ItemsController`: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | Bean Validation: a `@Valid` record body, `@Validated` constrained parameters; strict Jackson binding (a number is not a tag string); a bad body, query, id or malformed JSON is **422** with per-field errors |
| C3 errors | one envelope from a `@RestControllerAdvice` (`Envelope`); 500 hides the detail (it goes to the log) |
| C4 middleware | `RequestIdFilter` (a `OncePerRequestFilter`, first in the chain): `X-Request-ID` + one JSON access-log line |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by route template (Micrometer) |
| C6 config | the `Settings` bean: an empty `GOLDEN_GREETING` stops the context from starting |
| C7 DI | Spring beans: the `ItemStore` bean is in-memory unless `GOLDEN_DATABASE_URL` is set |
| C8 lifecycle | `Readiness` (a `SmartLifecycle` after the web server) flips `/ready`; `server.shutdown=graceful` drains, then the store's bean closes |
| C9 tests | MockMvc, one test per row |
| C10 OpenAPI | springdoc, native, `/openapi.json` (no UI) |
| C11 tracing | the OpenTelemetry Spring Boot starter, on only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set; `TracingTest` receives a real server span over OTLP/HTTP |

**Image:** the Boot jar plus the shared v2 smoke, compiled on its own (`.smoke` runs it). The integration clients are
`provided`, but Spring Boot's repackager bundles `provided` dependencies, so `pom.xml` excludes their groups and the
Dockerfile fails the build if one is packaged. On SIGTERM the JVM drains and exits 143.

The framework-neutral parts are synced copies of [golden-paths-shared/java/](../../../golden-paths-shared/java/README.md)
(ADR-0020, ADR-0021): edit the source there, never a copy. Scaffold: `scripts/new-service.sh java/spring-boot
<your-service>`; the onboarding declaration works as in the [FastAPI reference](../../python/fastapi/README.md).
