# Golden path — server-side Dart / shelf

Blessed paved-road shelf service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
dart test                                      # in-process (contract_test.dart) and the compiled server for real (process_test.dart)
dart test -t selfcheck --run-skipped           # the deliberate failure (proves the lane propagates)
(cd integration && dart pub get && dart run bin/items_backends.dart)   # Postgres (the integration-dart CI step)
dart run bin/server.dart                       # serve on $PORT (default 8080); SIGTERM drains and stops
```

## Deep contract v2, in shelf's idiom

| Row | Here |
|---|---|
| C1 routing | shelf_router: `GET /items`, `GET /items/<id>`, `POST /items` (`lib/src/app.dart`) |
| C2 validation | by hand over dart:convert (no validation library is idiomatic); a bad body, query, id or JSON is a 422 naming the field; "64 characters" counts code points (`runes`), not UTF-16 units |
| C3 errors | a handler throws an `ApiError`; the middleware answers it, and anything else as a 500 whose detail goes to the log; the router's not-found handler answers the envelope too (shelf_router has no 405: a wrong method is a 404) |
| C4 middleware | a shelf `Middleware` in the `Pipeline`: `X-Request-ID` + one JSON access-log line |
| C5 metrics | Prometheus text written by hand (`lib/src/metrics.dart`), by the template each route records in its response context (a route that throws rethrows with its template, so an unknown id still counts under `/items/{id}`) |
| C6 config | `settingsFromEnv` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the `Runtime` the handler is built with: its store, settings and metrics |
| C8 lifecycle | the store opens before serving; SIGTERM (`ProcessSignal.sigterm`): not ready, the server stops accepting, the server waits until no connection is active, then the store closes (`lib/src/server.dart`) |
| C9 tests | package:test in-process through `buildHandler`, and the compiled server for real |
| C10 OpenAPI | skipped: shelf produces no native document |
| C11 tracing | OpenTelemetry (`opentelemetry` 0.18.11+1) over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set: one server span per request, named by the route |

**Drain notes.** `HttpServer.close()` stops accepting but returns at once, with requests still running (probed: closing
the store then cut the request in flight), so the stop waits on `connectionsInfo().active`. The OTel SDK's flush and
shutdown return nothing to await while its exporter is still sending, so the server never calls `exit()`: the VM ends
once its event loop is empty, after the last export.

**Dependencies:** `pubspec.lock` pins the tree; Dart 3.14.0 and `debian:trixie-20261104-slim`, pinned (they floated on
`dart:stable` and `trixie-slim`). Postgres (the integration tier) is `integration/`, a package of its own (this one +
postgres 3.6.0, its own lock) that registers its store with `registerPostgresStore`: Dart has no optional
dependencies, so the image's build carries no Postgres client, its Dockerfile fails if the service's lock names one,
and a configured `GOLDEN_DATABASE_URL` stops startup instead. The long tail's integration tier is Postgres only, by
design.

**Coverage:** coverage 1.16.0's `test_with_coverage` over `lib/` in the test lane, ratcheted.

**Image:** the AOT executable on `debian:trixie-20261104-slim`, rootless (uid 10001). `.smoke`:
`sh smoke/v2_smoke.sh /app/server` (the long tail's shared POSIX-sh smoke, a synced copy of
[golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)). Scaffold: `scripts/new-service.sh dart/shelf
<your-service>`.
