# Golden path — Swift / Vapor

Blessed paved-road Vapor service (server-side Swift on the swift.org Linux toolchain). **Runnable · ephemeral ·
extendable.** Meets the golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md):
`/health` `/ready` `/metrics` `/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
swift test                                          # in-process (ContractTests, XCTVapor) and the Run binary for real (ProcessTests)
GOLDEN_SELFCHECK=1 swift test --filter SelfCheckTests   # the deliberate failure (proves the lane propagates)
(cd integration && swift build && $(swift build --show-bin-path)/ItemsBackends)   # Postgres (the integration-swift CI step)
swift run Run                                       # serve on $PORT (default 8080); SIGTERM drains and stops
```

The directory is `vapor-app`, not `vapor`: SwiftPM takes a path package's identity from its directory name, and
`vapor` collides with the Vapor dependency (see `Package.swift`).

## Deep contract v2, in Vapor's idiom

| Row | Here |
|---|---|
| C1 routing | Vapor's router: `GET /items`, `GET /items/:id`, `POST /items` (`Sources/App/App.swift`) |
| C2 validation | by hand over JSONSerialization (a missing `tags` and a wrong-typed one must both be told apart); a bad body, query, id or JSON is a 422 naming the field; "64 characters" counts code points |
| C3 errors | a route throws an `ApiError`; `GoldenMiddleware` answers it (it replaces Vapor's `ErrorMiddleware`, which renders its own shape), and anything else as a 500 whose detail goes to the log; Vapor's no-route 404 becomes the envelope too |
| C4 middleware | `GoldenMiddleware` (an `AsyncMiddleware`, alone in the chain): `X-Request-ID` + one JSON access-log line (Vapor's own request log is at warning) |
| C5 metrics | Prometheus text written by hand (`Metrics.swift`), by the matched route's template (`req.route`, `/items/{id}`) |
| C6 config | `Settings.fromEnv` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the `Runtime` the routes are built with: its store, settings and metrics |
| C8 lifecycle | the store opens before serving; SIGTERM: Vapor stops the server and `execute()` returns, the runtime goes not ready and waits until no request is in flight, then the store closes (`Server.swift`) |
| C9 tests | XCTVapor in-process, and the built `Run` binary for real |
| C10 OpenAPI | skipped: Vapor's OpenAPI support is a plugin, not in the approved set |
| C11 tracing | swift-otel 1.6.0 over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set: one server span per request (swift-distributed-tracing), named by the route |

**Drain notes.** On SIGTERM, `execute()` returns at once while a request may still run, and Vapor's shutdown runs
its lifecycle handlers BEFORE waiting for it (probed: a store closed in a handler closed under the request). So the
store closes after the middleware's in-flight count reaches zero, never in a lifecycle handler.

**Dependencies:** `Package.resolved` pins the tree. swift-otel 1.6.0 brings gRPC and protobuf; two of its transitive
packages are held for the 14-day rule (grpc-swift-nio-transport 2.13.0, swift-protobuf 1.41.0), and
swift-service-context is held at 1.5.1, the first line that defers `ServiceContextModule` to swift-distributed-tracing
1.7 (Vapor's 1.3 declares it too, a "conflicting name" build error). JSON is encoded with sorted keys: Foundation on
Linux varies key order from one call to the next. Postgres (the integration tier) is `integration/`, a package of its
own (this one + PostgresNIO 1.33.3, its own `Package.resolved`) that registers its store with
`registerPostgresStore`; the image's build carries no Postgres client, its Dockerfile fails if the service's
resolution names one, and a configured `GOLDEN_DATABASE_URL` stops startup instead. PostgresNIO's `query` returns
before a statement completes, so the store runs each statement to completion (`run`), and a failed open closes its
connection. The long tail's integration tier is Postgres only, by design.

**Coverage:** `swift test --enable-code-coverage` in the test lane, ratcheted over the package's own `Sources/`
(SwiftPM's JSON totals cover every dependency).

**Image:** `swift:6.4.1-jammy-slim`, rootless (uid 10001). `.smoke`: `sh smoke/v2_smoke.sh ./Run` (the long tail's
shared POSIX-sh smoke, a synced copy of [golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).
Scaffold: `scripts/new-service.sh swift/vapor-app <your-service>`.
