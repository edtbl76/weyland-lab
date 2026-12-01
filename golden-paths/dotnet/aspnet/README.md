# Golden path — C#/.NET 10 / ASP.NET Core minimal API

Blessed paved-road ASP.NET Core service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B266.

```
dotnet test --filter 'Category!=selfcheck'          # the contract (every v2 row), the drain, the start/stop (golden.sln)
dotnet test --filter 'Category=selfcheck'           # the deliberate failure (proves the lane propagates)
dotnet test IntegrationTests/IntegrationTests.csproj # against real backends (the integration-dotnet CI step)
bash scripts/run-lang-tests.sh dotnet               # the CI lane runs this golden path
```

## Deep contract v2, in ASP.NET Core's idiom

| Row | Here |
|---|---|
| C1 routing | minimal API: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | DataAnnotations on `ItemIn` through `Validator.TryValidateObject`; the body's shape is checked by hand first, so `tags: [1]` is a 422 naming `tags` |
| C3 errors | one middleware: an `ApiError` (thrown by the C2 rules) or any unhandled exception becomes the envelope, the detail logged; endpoint routing's 404 and 405 get it too. Not `ProblemDetails`: the contract has one error shape |
| C4 middleware | `app.Use`: `X-Request-ID` + one JSON access-log line |
| C5 metrics | `http_requests_total{route,status}` + `http_request_duration_seconds` by the `RouteEndpoint` pattern, on a prometheus-net registry of the app's own |
| C6 config | `GreetingOptions` validated on start (`ValidateOnStart`): an empty `GOLDEN_GREETING` stops startup |
| C7 DI | the built-in container: `IItemStore`, options, metrics and the log sink |
| C8 lifecycle | `StoreLifecycle` (`IHostedLifecycleService`): the store opens in `StartedAsync` (the server listens; `/ready` is 503 until then) and closes in `StoppedAsync`, after `HostOptions.ShutdownTimeout`'s drain |
| C9 tests | `WebApplicationFactory<Program>`, one per row; real Kestrel (`UseKestrel`) for the drain and the start/stop |
| C10 OpenAPI | native: `Microsoft.AspNetCore.OpenApi`, `GET /openapi/v1.json` |
| C11 tracing | OpenTelemetry's ASP.NET Core instrumentation over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set, the span named by the route |

**Projects:** `App` (the service), `tests` (the unit contract; both in `golden.sln`), `Backends` (Npgsql,
StackExchange.Redis, Confluent.Kafka, AWSSDK.S3; the Postgres store migrates under `pg_advisory_xact_lock`),
`IntegrationTests` (outside `golden.sln`) and `Smoke` (the v2 smoke). The app never references `Backends`: a
configured `GOLDEN_DATABASE_URL` stops startup instead of falling back to memory, and the Dockerfile fails the build if
a client assembly is published. A service that uses a backend references `Backends` and registers its store.
**Image:** the published app and `smoke/` (`.smoke`: `dotnet smoke/Smoke.dll dotnet App.dll`). Scaffold:
`scripts/new-service.sh dotnet/aspnet <your-service>`.
