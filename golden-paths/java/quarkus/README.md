# Golden path — Java / Quarkus

Blessed paved-road Quarkus 3.40 service (JVM mode). **Runnable · ephemeral · extendable.** Meets the golden-path
contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`)
and deep contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B263.

```
mvn test                                   # 31 tests (@QuarkusTest + RestAssured)
mvn -Pselfcheck test                       # runs ONLY the deliberate failure (proves the lane propagates)
mvn verify -Pintegration                   # the *IT tests against real backends (the integration-jvm CI step)
bash scripts/run-lang-tests.sh java        # the CI lane runs this golden path
```

## Deep contract v2, in Quarkus's idiom

| Row | Here |
|---|---|
| C1 routing | `ItemsResource` (Quarkus REST): `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | Hibernate Validator on the body record and the parameters. JAX-RS turns an unconvertible query or path value into a bare 404, so numeric parameters bind as validated strings (`@Pattern` + `@Min`/`@Max`): `limit=x` is a 422 naming `limit` |
| C3 errors | one envelope from `@ServerExceptionMapper`s (`Envelope`), including one for Jackson's `MismatchedInputException` (Quarkus REST's built-in mapper for that type outranks a superclass mapper) |
| C4 middleware | `@ServerRequestFilter(preMatching = true)` / `@ServerResponseFilter` (`RequestContext`): `X-Request-ID`, even on an unknown route, and a JSON access log |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds`, by route template (the resource's `@Path`s) |
| C6 config + C7 DI | CDI producers (`Producers`): the settings, and the store, in-memory unless `GOLDEN_DATABASE_URL` is set |
| C8 lifecycle | `StartupEvent` validates the settings and opens the store, then `/ready` flips; `quarkus.shutdown.timeout` drains before `ShutdownEvent` closes the store |
| C9 tests | `@QuarkusTest` + RestAssured, one test per row; the resettable `TestStore` alternative is enabled by the test's profile only |
| C10 OpenAPI | smallrye-openapi, native, `/openapi.json` |
| C11 tracing | quarkus-opentelemetry, switched by `TracingConfig` (a config source): on only with `OTEL_EXPORTER_OTLP_ENDPOINT`; `TracingTest` receives a real span over OTLP/HTTP |

**Image:** `quarkus-app/` plus the shared v2 smoke. The integration clients are `provided`, and Quarkus leaves them out
of `lib/main`; the Dockerfile fails the build if one appears there. On SIGTERM the JVM drains and exits 143.

`ApiPostgresIT` is a `@QuarkusTest`, not `@QuarkusIntegrationTest`: the packaged app does not carry the clients, so it
cannot start with a backend configured. The shared parts are synced copies of
[golden-paths-shared/java/](../../../golden-paths-shared/java/README.md) (ADR-0021). Scaffold:
`scripts/new-service.sh java/quarkus <your-service>`.
