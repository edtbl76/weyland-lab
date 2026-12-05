# Golden-path capability coverage — the design pass (B163)

B153 built 48 golden paths (21 + 14 in B160 + 13 in B164) that meet a **minimal** contract: `/health`, `/ready`,
`/metrics`, `/hello`, lane tests, a coverage floor, a buildkit image and a smoke Job. That proves each language's
paved road builds and serves; it does not demonstrate the framework. A service scaffolded today
(`scripts/new-service.sh`) inherits a ~160-line stub. B163 deepens every path so a scaffold inherits a working
example of its framework, and so the lab exercises the whole development loop across many stacks
(owner: "The payoff is mostly integrity and exercising the process of software development over and over").

This page is the **design pass, with no code**: the deep contract, the per-framework idiom catalog, the integration
tier per language ecosystem, the path-set decision and the sub-item breakdown. Linear EMA-220.
Related: [design/golden-paths.md](../design/golden-paths.md) (the minimal contract and the harness).

## The key decision: one deep contract, implemented in each framework's idiom

The minimal contract works because CI checks the **contract**, never the framework. B163 keeps that altitude: a
**deep contract (v2)** that every service path implements with its framework's own modules. The behaviour is
identical across 38 services, so the smoke Job's assertions and the lane-test cases are the same everywhere,
while the code is idiomatic Django, Spring, Axum, Phoenix and so on. The alternative, a free-form "cover the
framework's modules" per path, gives 38 incomparable checklists and no uniform proof; rejected.

### Deep contract v2 (service paths)

| # | Capability | Required behaviour (checked by lane tests AND the smoke Job) |
|---|---|---|
| C1 | **Routing** | `GET /items` (query `limit` 1-100, default 20; `offset` ≥ 0), `GET /items/{id}` (path param), `POST /items` |
| C2 | **Validation + typed binding** | `POST /items` body `{"name": string 1-64, "tags": [string] ≤ 5}` bound to a typed model; a bad body is **422** with per-field errors |
| C3 | **Structured errors** | one envelope for every error: `{"error": {"code": "...", "message": "...", "request_id": "..."}}`; 404 for an unknown id, 422 for validation, 500 for an unhandled exception (a `GET /boom` route in tests only) — never a framework default page |
| C4 | **Middleware** | `X-Request-ID`: echoed if sent, generated if not, present on every response and in the log line; one JSON access-log line per request (method, path, status, duration_ms, request_id) |
| C5 | **Metrics middleware** | per-route `http_requests_total{route,status}` and a latency histogram, on top of the existing `/metrics` |
| C6 | **Config + env** | `GOLDEN_GREETING` (default `hello, weyland`) shapes `/hello`; an invalid value (empty) **fails startup** with a clear message — config is validated, not read lazily |
| C7 | **DI / app context** | an `ItemStore` interface injected through the framework's mechanism; the in-memory implementation is the default, so the path runs with no backend |
| C8 | **Lifecycle** | a startup hook initialises the store; `/ready` answers 503 until it has; SIGTERM drains in-flight requests before exit |
| C9 | **Testing idiom** | the framework's own test client (FastAPI `TestClient`, Spring `MockMvc`, Go `httptest`, Axum `oneshot`, Phoenix `ConnTest`, …), one test per row above |
| C10 | **API description** | an OpenAPI document where the framework produces one natively (FastAPI, Litestar, NestJS, Spring, Quarkus, Micronaut, ASP.NET, Vapor via plugin); elsewhere skipped (B155 captures contracts from these) |
| C11 | **Tracing hook** | OTel spans per request when `OTEL_EXPORTER_OTLP_ENDPOINT` is set; a documented no-op otherwise (the minimal contract's "OTel hook or stub", made real where an SDK exists) |

Every row keeps the minimal contract green; the smoke Job gains one sequence: create → get → list → 404 envelope →
422 envelope → `X-Request-ID` echo. **Frontend and mobile paths** get an adapted v2 (below), not C1-C11.

## Framework idiom catalog (service paths: 38)

How each framework meets C2/C3/C4/C7/C8 natively. "Skip" names a capability the framework has no idiom for, with
the reason; the path still meets the behaviour with plain code, it just has no framework module to show.

| Path | Validation / binding | Errors | Middleware | DI / context | Lifecycle | Skips |
|---|---|---|---|---|---|---|
| python/fastapi | Pydantic models | exception handlers | `@app.middleware` | `Depends` | lifespan | — |
| python/litestar | msgspec Structs (`JSONBody`) + `Parameter` | exception handlers | ASGI middleware | `Provide` + `NamedDependency` | on_startup / on_shutdown | — |
| python/flask | marshmallow schema | `errorhandler` | `before/after_request` | app context + `g` / extension | app factory | DI framework (none native) |
| python/django | DRF serializers | DRF exception handler | Django middleware | apps registry / settings | `AppConfig.ready` | DI (none native) |
| java/spring-boot | Bean Validation `@Valid` | `@RestControllerAdvice` | `OncePerRequestFilter` | Spring beans | `SmartLifecycle`, graceful shutdown | — |
| java/quarkus | Hibernate Validator | `ExceptionMapper` | `ContainerRequestFilter` | CDI | `StartupEvent` | — |
| java/micronaut | `@Valid` + `@Introspected` | `ExceptionHandler` | `@Filter` | compile-time DI | `StartupEvent` | — |
| kotlin/ktor | kotlinx.serialization + RequestValidation plugin | StatusPages | interceptors / plugins | Koin-free: `Application` attributes | `ApplicationStarted` | DI container (not native) |
| scala/http4s | circe decoders | `HttpApp` error handling | `Middleware` | Resource / constructor | `Resource` lifecycle | — |
| clojure/ring | malli / spec | middleware wrapper | ring middleware | component map | `-main` start/stop | DI (none native) |
| clojure/compojure | malli / spec | middleware wrapper | ring middleware | component map | `-main` start/stop | DI (none native) |
| go/nethttp | by hand (`shared.DecodeItem`; stdlib only) | error-returning handlers + one adapter | `func(http.Handler) http.Handler` | `newApp(appOptions)` closure | `shared.Serve` (`Server.Shutdown`) | validation lib (stdlib only), OpenAPI |
| go/gin | binding tags (bundled `validator/v10`) | `c.Error` + one middleware | `gin.HandlerFunc` | `newApp(appOptions)` closure | `shared.Serve` (`Server.Shutdown`) | OpenAPI |
| go/echo | `Bind` + `Validator` (`validator/v10`) | one middleware; `HTTPErrorHandler` last resort | `echo.MiddlewareFunc` | `newApp(appOptions)` closure | `shared.Serve` (`Server.Shutdown`) | OpenAPI |
| go/fiber | `BodyParser` + `validator/v10` | one middleware; `ErrorHandler` last resort | `fiber.Handler` + `c.Next()` | `newApp(appOptions)` closure | `ShutdownWithTimeout`; tests via `app.Test` (fasthttp, not net/http) | OpenAPI |
| rust/axum | `Json<Value>` extractor + `validator` (shared) | `Failure: IntoResponse` + one `from_fn` middleware | `middleware::from_fn_with_state` | `State<AppState>` | `with_graceful_shutdown` | OpenAPI |
| rust/actix | `web::Json<Value>` + `JsonConfig` error handler + `validator` | `ResponseError`, read back by one `from_fn` middleware | `middleware::from_fn` | `web::Data` | `ServerHandle::stop(true)` | OpenAPI |
| rust/rocket | `Json<Value>` data guard (`Result`) + `validator` | `Responder` forwarding to the default catcher | fairings (request/response) | managed `State` | `Shutdown` + its grace | OpenAPI; 405 (Rocket answers a wrong method 404) |
| node/express | zod (validator middleware) | error middleware | `app.use` | closure / factory | `server.close` | DI (none native) |
| node/fastify | JSON Schema (built in) | `setErrorHandler` | hooks (`onRequest`) | decorators / plugins | `onReady`/`onClose` | — |
| node/nestjs | `ValidationPipe` + class-validator | exception filters | middleware + interceptors | modules / providers | `OnModuleInit`, shutdown hooks | — |
| dotnet/aspnet | DataAnnotations (`Validator`) on `ItemIn`, the body's shape by hand | one middleware: an `ApiError` or any exception → the envelope (not `ProblemDetails`: the contract has one shape) | `app.Use` middleware | built-in DI | `IHostedLifecycleService` + `HostOptions.ShutdownTimeout` | — |
| ruby/rails | ActiveModel validations (`ItemForm`) | `rescue_from` + a catch-all route | Rack middleware (shared, first in the stack) | `Golden.runtime` (no native DI) | initializer + Puma hooks | DI (none native), OpenAPI |
| ruby/sinatra | dry-validation contract | `error` blocks + `not_found` | Rack middleware (shared) | `Golden.runtime` (no native DI) | config.ru + Puma hooks | DI (none native), OpenAPI |
| php/slim | respect/validation, per field | Slim error middleware, one handler (`ErrorRenderer`) | PSR-15 middleware | PHP-DI (Slim bridge) | FrankenPHP worker: open before serving, Caddy + FrankenPHP drain | OpenAPI |
| elixir/phoenix | Ecto embedded schema + changeset (`ItemInput`) | `FallbackController` for `{:error, %ApiError{}}`; `ErrorJSON` (render_errors) for no route and exceptions | `Golden.RequestPlug`, first in the endpoint (route from `Phoenix.Router.route_info/4`) | the installed `Golden.Runtime` | `Golden.Runtime.Server` first child, `prep_stop` + Bandit `shutdown_timeout` | OpenAPI |
| elixir/plug | schemaless Ecto changeset (`ItemInput`) | `Golden.RequestPlug.answer/2` for `ApiError`; `Plug.ErrorHandler` for the rest | `Golden.RequestPlug` (route from `:plug_route`) | the installed `Golden.Runtime` | `Golden.Runtime.Server` first child, `prep_stop` + Bandit `shutdown_timeout` | OpenAPI |
| erlang/cowboy | hand validation (`golden_http`) | one handler: a thrown `api_error` or anything else becomes the envelope | cowboy middlewares around `cowboy_handler` | the installed `golden_runtime` | `start/2` opens the store; `prep_stop/1` suspends the listener and drains; `stop/1` closes | validation lib (none idiomatic), OpenAPI |
| swift/vapor-app | by hand over JSONSerialization | `GoldenMiddleware` (replaces `ErrorMiddleware`) | `AsyncMiddleware` (route from `req.route`) | the `Runtime` the routes are built with | after `execute()` returns: not ready, wait for in-flight, close | OpenAPI (plugin not approved) |
| dart/shelf | by hand over dart:convert | the Pipeline middleware: an `ApiError`, or anything else as a 500; the router's not-found handler | `Pipeline` middleware (each route records its template) | the `Runtime` the handler is built with | open before serving; SIGTERM: stop accepting, wait for no active connection, close | validation lib, OpenAPI |
| haskell/scotty | by hand over aeson | `defaultHandler` (an `ApiError`, or anything else as a 500) | WAI middleware (template from the route table) | the `Runtime` the routes are built with | SIGTERM: not ready, close the socket, Warp's graceful shutdown, then close | OpenAPI |
| julia/oxygen | by hand over JSON3 | one middleware (`catch_errors=false`): an `ApiError`, or anything else as a 500 | that middleware (route from `req.context[:route]`) | the installed `Runtime` | open before `serve`; SIGUSR2 (STOPSIGNAL): graceful `close`, then the store | DI (none), tracing (no maintained SDK) |
| perl/mojolicious | `Mojolicious::Validator` + the tags rule | `answer()` for `Golden::ApiError`; `before_render` turns `not_found`/`exception` into the envelope | `around_dispatch` hook | the app's `runtime` attribute | the script: store open before listen; SIGTERM: `Mojo::IOLoop->stop_gracefully`, then close | OpenAPI |
| r/plumber | by hand over jsonlite | `setErrorHandler` + `set404Handler` (and the 405 plumber renders) | `golden_call` around `pr$call` (hooks never see a returned response) | the runtime the router is built with | open before serving; `run.sh` turns SIGTERM into a stop file the service loop checks | validation lib (none idiomatic) |
| lua/openresty | by hand (`golden.app`) | `handle()`: an API error table, or anything else as a 500 | `handle()` in `content_by_lua` (nginx's access log off) | the runtime passed to `handle()` | `init_worker_by_lua` opens; SIGQUIT drains; `exit_worker_by_lua` closes | DI, validation lib, OpenAPI, tracing (no published SDK) |
| ada/aws | by hand over GNATCOLL.JSON | a `Problem` answered by the dispatcher (any exception a 500) | `Dispatch` around the route table | an AWS dispatcher holding the `Runtime` | SIGTERM (protected handler): not ready, wait for in-flight, `Shutdown`, close (AWS's `Shutdown` cuts requests) | OpenAPI, tracing |
| c/libmicrohttpd | cJSON + rules by hand | a `golden_problem` answered by the handler (an internal error a 500) | `golden_handle` around the route table | a `golden_runtime` with a store interface (a function table) | SIGTERM via `sigwait`: not ready, quiesce, wait for in-flight, stop, close (`MHD_stop_daemon` cuts requests) | OpenAPI, tracing |
| cpp/httplib | nlohmann/json + rules by hand | `set_exception_handler` (an `ApiError`, or anything else as a 500) + `set_error_handler` | `set_pre_routing_handler` + `set_logger` | the `Runtime` `install()` wires in; an abstract `ItemStore` | SIGTERM via `sigwait`: not ready, `Server::stop()` (it drains), close | OpenAPI, tracing |

The long-tail rows (dart through cpp) carry the most skips: their frameworks are thin, which is itself what the path
should demonstrate honestly. They meet the behaviour of every row; the skip column only says no framework module exists.

### Adapted v2 for frontend and mobile paths (10)

Frontend (angular, astro, nextjs, react-router, vite-react, vue) and mobile (flutter, react-native, swift-tokamak,
swift-ios) are clients. Their depth is: **routing** (a list and a detail route with a param), **forms + validation**
(a create-item form with field errors), **data fetching** against the deep contract's `/items` with loading, empty
and error states (the error envelope rendered), **state** (the framework's idiom: signals, stores, hooks, providers),
and **component tests** in the framework's runner. Their API calls are tested against a recorded contract fixture of
the deep contract; they have **no integration tier** (they own no backend). swift-ios stays compile-only (B168,
no macOS in the lab).

The frontends' idioms (B269). Each tests against the recorded contract fixture
(`golden-paths-shared/frontend/contract/items.json`, recorded from python/fastapi by
`scripts/record-frontend-contract-fixture.sh`), and its smoke renders `/items` and `/items/1` from that fixture:

| Path | Routing | Forms | State | Tests | Smoke render |
|---|---|---|---|---|---|
| vite-react | React Router 8 (declarative) | controlled inputs; 422 fields beside them | hooks; the client injected by context | jest + testing-library + user-event | the built bundle in jsdom |
| vue | vue-router 4 (route props) | `v-model`; 422 fields beside them | a Pinia setup store; the client by provide/inject | vitest + @vue/test-utils, the real router | the built bundle in jsdom |
| angular | Angular router (`:id` bound as an input) | a reactive form; 422 fields beside them | signals; `ItemsService` over `HttpClient` | TestBed under jest (`RouterTestingHarness`, `HttpTestingController`) | the built bundle in jsdom |
| nextjs | App Router (`items/[id]`) | a server action via `useActionState`; 422 fields beside them | server components; `loading.tsx` | jest: server components and the action (server), the form (client) | server HTML |
| react-router | framework mode file routes (`items.$id`) | `<Form>` to the route action; 422 fields as action data | loaders and actions; `useNavigation`, `HydrateFallback` | jest: loaders and action with real Requests (server), `createRoutesStub` (client) | server HTML |
| astro | file pages (`items/[id].astro`) | a **React island** (`client:load`) through the `/api` proxy; 422 fields beside them | content-first: server-rendered views; the island's own state | jest: the loads and the proxy (server), the island and views (client) | server HTML |

The mobile clients' idioms (B270). They test against the same recorded contract fixture, synced into each path's
`contract/items.json`. A mobile app calls the service directly (no same-origin proxy). **No emulator, simulator or
device test runs anywhere in CI; none is claimed.**

| Path | Navigation | Forms | State | Tests (what runs, where) | Smoke |
|---|---|---|---|---|---|
| flutter | Navigator named routes (`/`, `/items`, `/items/<id>`) | `Form` + `TextFormField` validators (name required); 422 fields via `forceErrorText` | provider `ChangeNotifier` stores; the client by `Provider` | widget tests (`flutter test`, the VM) over an `http` `MockClient` | `flutter build web` |
| react-native | React Navigation native stack (`Item` takes an `id` param) | controlled `TextInput`s; 422 fields beside them | hooks; the client by context (the frontends' TypeScript client) | jest-expo + Testing Library | `expo export --platform web` |
| swift-tokamak | a hash route (`#/items/1`) in an `ObservableObject` router | `TextField`s on a form model (name required); 422 fields beside them | `ObservableObject` stores (OpenCombine), a callback transport over the browser's `fetch` | XCTest as wasm in Node (`carton test`); the screens rendered by Tokamak's static HTML renderer | `carton bundle` |
| swift-ios | `NavigationStack` with a typed path; deep links by `onOpenURL` | a form model (name required); 422 fields beside them | Observation `@Observable` models over a URLSession transport | XCTest on **Linux** over the Foundation-only `Items` module; the SwiftUI screens are **compile-only on macOS, and never compiled in the lab** (B168) | none (rides `test-swift`) |

## The integration tier: per language ecosystem, not per framework

Backends belong to the **language**, not the framework: every Python framework uses the same psycopg, so the
integration tier is ~10 ecosystems × 4 backends, not 38 paths × 4. Each ecosystem gets one shared integration
module (an `ItemStore` backed by Postgres, plus the cache, event and object adapters) that its frameworks reuse.

**Backends in scope (CI-reachable as hermetic sidecars, never the live lab stores):**

| Backend | Exercise | Why this one |
|---|---|---|
| **Postgres 17** | the `ItemStore` (create/get/list, a migration) | the estate's core store; every ecosystem has a mature client |
| **Valkey 8** | read-through cache for `GET /items/{id}` | the estate's cache (Feast online store, GlitchTip) |
| **Redpanda** (Kafka API) | publish an `item.created` event, read it back | the estate's event bus (DataHub, Flink) |
| **MinIO** (S3 API) | store an item attachment, read it back | the estate's object store (Iceberg, backups) |

**Out of scope, with the reason:** Trino, Neo4j and the Tier-2 stores (Cassandra, Mongo, Cockroach, MusicBrainz):
a service template rarely starts there, and their containers are heavy. Vector stores (Qdrant, Weaviate, pgvector):
Python-only in the estate; a later item if wanted. Keycloak/OIDC: a real Keycloak sidecar is heavy and a static
JWKS would be a mock; a later "auth tier" item. **Never mock a backend and count it as covered.**

| Ecosystem | Paths | Postgres | Valkey | Kafka API | S3 API |
|---|---|---|---|---|---|
| Python | 4 | psycopg 3 | redis-py | confluent-kafka | boto3 |
| Node | 3 | pg | ioredis | kafkajs | @aws-sdk/client-s3 |
| JVM (Java, Kotlin, Scala, Clojure) | 7 | pgjdbc (one shared Java module for all four languages: ADR-0021) | Lettuce | kafka-clients | AWS SDK v2 |
| Go | 4 | pgx (one shared Go module, synced as a nested module; clients compile only with `-tags backends`) | go-redis | franz-go | minio-go |
| Rust | 3 | sqlx (one shared crate, a workspace member of each path; clients only with `--features backends`) | redis-rs | rdkafka (librdkafka from C: g++ + make in the integration step only) | aws-sdk-s3 |
| .NET | 1 | Npgsql (a `Backends` project the app never references) | StackExchange.Redis | Confluent.Kafka | AWSSDK.S3 |
| Ruby | 2 | pg (one shared module; no ActiveRecord: owner, 2026-11-30) | redis | rdkafka (precompiled gem: no C build) | aws-sdk-s3 |
| PHP | 1 | PDO pgsql (the extension, built in the integration step only) | predis (require-dev) | rdkafka (PECL 6.0.5, built in the integration step only: owner, 2026-12-01) | aws-sdk-php (require-dev) |
| BEAM (Elixir, Erlang) | 3 | Postgrex / epgsql | Redix / eredis | brod (both; its `crc32cer` NIF needs cmake in the integration step only) | ExAws over a hackney-4 client of its own / erlcloud |
| Long tail (Swift, Dart, Haskell, Julia, Perl, R, Lua, Ada, C, C++) | 10 | **Postgres only** where a maintained client exists (PostgresNIO, postgres.dart, postgresql-simple, LibPQ.jl, Mojo::Pg, RPostgres, pgmoon, GNATCOLL.SQL, libpq, libpqxx) | skip | skip | skip — the long tail proves its language can reach the core store; the rest is matrix cost without lab value |

**Images:** the ones the lab already runs: `postgres:17-alpine`, `valkey/valkey:8-alpine`, Redpanda `v24.2.7`,
`alpine/minio:RELEASE.2025-10-15T17-29-55Z` (served from `/tmp/data`: its `/data` is not writable without a volume).

**CI shape:** one `integration-<ecosystem>` step per ecosystem, with the four backends as Woodpecker `services:`
sidecars, selected by changed paths (the B161 selector) so a run pays only for what changed. **Proven by B260 (CI #741):** `services:` sidecars work on the Kubernetes backend, reached by service name; start
them with `entrypoint:` (never `commands:`), so they shut down cleanly.

## The path set: 48, not 21

**Recommendation: all 48.** The 21 B153 paths were the set when B163 was filed; B160 and B164 have since made 48
first-class paths with the same lanes and smoke. Deepening only 21 leaves 27 scaffolds that inherit the stub, the
exact drift B163 exists to remove. The cost is bounded by the per-ecosystem integration tier (the long tail gets
Postgres only) and by sequencing. **Decided 2026-11-25: all 48** (owner: "Approve, all 48", approving this design and
the breakdown below).

## Sub-item breakdown (approved 2026-11-25; filed as B260-B270)

Sequenced reference-first, then per-ecosystem batches (the B153 cadence). Each is independently shippable, keeps
every path green, raises its lines in `tests/lang/coverage-baseline.tsv`, and tests the scaffold
(`new-service.sh` output), not only the template.

| # | Sub-item | Paths | Delivers |
|---|---|---|---|
| 1 | **Reference: Python/FastAPI + the harness** — B260 (EMA-363) | python/fastapi | deep contract v2 in FastAPI; the smoke Job's v2 assertions in `run-golden-path-jobs.sh` (shared by all paths after); the Python integration module; **proof of `services:` sidecars** (or the fallback); the scaffold test; CI cost measured |
| 2 | Python: the other three — B261 (EMA-364) | django, flask, litestar | v2 in each idiom; reuse the Python integration module |
| 3 | Node — B262 (EMA-365) | express, fastify, nestjs | v2 + Node integration module |
| 4 | JVM — B263 (EMA-366) | spring-boot, quarkus, micronaut, ktor, http4s, ring, compojure | v2 + JVM integration module (largest batch; may split Java / non-Java) |
| 5 | Go — B264 (EMA-367) | nethttp, gin, echo, fiber | v2 + Go integration module |
| 6 | Rust — B265 (EMA-368) | axum, actix, rocket | v2 + Rust integration module |
| 7 | .NET, Ruby, PHP — B266 (EMA-369) | aspnet, rails, sinatra, slim | v2 + three integration modules |
| 8 | BEAM — B267 (EMA-370) | phoenix, plug, cowboy | v2 + BEAM integration module |
| 9 | Long tail — B268 (EMA-371) | swift, dart, haskell, julia, perl, r, lua, ada, c, cpp | v2 + Postgres only |
| 10 | Frontends — B269 (EMA-372) | angular, astro, nextjs, react-router, vite-react, vue | adapted v2 (routing, forms, fetching, state, component tests) |
| 11 | Mobile — B270 (EMA-373) | flutter, react-native, swift-tokamak (swift-ios compile-only) | adapted v2 |

**Order rationale:** 1 sets the contract, harness and CI pattern everything else reuses; 2-8 follow the estate's
weight (Python first, the long tail last); the clients (10-11) come after the services they would call.

## Built so far

- **B260 (python/fastapi), 2026-11-25:** v2 C1-C11 in FastAPI (30 tests, 100% coverage); the v2 smoke sequence in the
  path's own `smoke.py` (each path's smoke runs in its image, so the sequence lives per path, not in
  `run-golden-path-jobs.sh`); `backends.py` with Postgres, Valkey, Redpanda and MinIO, proven locally against real
  containers (5 tests) and failing closed; `.woodpecker/golden-integration.yml` with the four as `services:`
  sidecars and `scripts/ci/golden-integration.sh` (bats-tested). **Sidecars proven on the k8s backend: CI #741
  (2026-11-25), 5/5 against real backends, `golden-integration` 45 s in parallel (adds no wall-clock; the run is bound
  by fixtures-haskell, 928 s).** Two lessons from #739/#740: a service started through `commands:` runs inside a
  wrapper shell that does not pass SIGTERM on (MinIO was killed at teardown, exit 137): use `entrypoint:`; and
  `trunk-upload.sh` reads only `<dir>/<source>/*.xml`. The integration module lives in the path for now;
  B261 (the second Python consumer) decides whether to extract it to a shared Python location.
- **B261 (django, flask, litestar), 2026-11-26:** all four Python paths on v2, 100% unit coverage each (33/32/34
  tests), image smoke OK, integration 6/6 each against real backends, scaffolds OK. The shared code moved to
  `golden-paths-shared/python/` with synced copies and a guard (owner: "One source, synced copies"; ADR-0020); each
  path keeps only its framework code. Idiom notes: Django and Flask have no native DI or OpenAPI (catalog skips);
  Litestar 2.23+ wants `NamedDependency`, `JSONBody`, `FromPath` and `litestar.plugins.opentelemetry` (the older forms
  are deprecated), and an injected Protocol must be typed `Any` (msgspec validates handler arguments).
- **B262 (express, fastify, nestjs), 2026-11-27:** all three Node paths on v2 (32/32/35 tests; statement coverage
  100/100/79.95, Nest's baseline raised from 78.31), image smoke OK, integration 6/6 each against real backends,
  scaffolds OK. The shared code is `golden-paths-shared/node/` (the async `ItemStore`, settings, the pg/ioredis/kafkajs/
  S3 adapters, tracing, the v2 smoke, the backend tests), synced into each path with `//` headers; the integration
  clients are devDependencies, never in an image. **kafkajs 2.2.4 (maintenance mode, last release 2023) talks to
  Redpanda v24.2.7**, so no replacement was needed. Idiom notes: Fastify's default Ajv `coerceTypes: 'array'` turns
  a scalar into an array (set to `true`); Fastify's `onReady` and Nest's `OnModuleInit` run before any request is
  accepted, so the store opens after `listen` to keep `/ready`'s 503 window; Nest needs `abortOnError: false` (or a
  config error is `process.exit(1)`), `bodyParser: false` with the request context ahead of the parser (or an
  unparseable request has no id and no log line, and Nest maps it to a bare 400), and no `enableShutdownHooks()` (its
  handler re-raises SIGTERM before tracing flushes). Tracing is proven end to end: jest's module sandbox hides the http
  instrumentation, so each path's tracing test runs the real bootstrap as a child process and receives its server span
  over OTLP/HTTP. Two gaps closed on the way: `select-fixtures.sh --plan` never selected an `integration-<ecosystem>`
  step, so a change to one golden path skipped its integration tier (now selected; an unmapped ecosystem runs the
  full matrix); and node's bare-`<testcase>` JUnit (Trunk counts 0, pipeline #592) is now wrapped in the integration
  tier too (`scripts/lib/junit.sh`, shared with the lang lanes).
- **B263, Java batch (spring-boot, quarkus, micronaut), 2026-11-29:** the three on v2 (31/31/30 tests; first committed
  coverage baselines 39.4/42.3/38.5: JaCoCo counts the shared adapters, which only the integration tier exercises), image
  smoke OK, integration 6/6 each against real backends (`integration-jvm`), scaffolds OK. One shared Java module for the
  whole JVM ecosystem (owner, 2026-11-28; ADR-0021), `golden-paths-shared/java/`, JDK plus the four clients only; each
  path's `mvn verify -Pintegration` runs its `*IT` tests. Frameworks bumped within their major (Boot 3.5.16, Quarkus
  3.40.1.2, Micronaut 4.10.24; owner-approved). Pitfalls met and fixed: Spring Boot's repackager bundles `provided`
  dependencies (57 client jars in the image until excluded; each Dockerfile now fails on a packaged client, proven to
  fire); JAX-RS turns an unconvertible query value into a bare 404 (Quarkus binds numeric parameters as validated
  strings for the 422); Quarkus REST's built-in mapper for Jackson's `MismatchedInputException` outranks a superclass
  mapper; `DriverManager` cannot see a driver another classloader registered (the shared store connects through
  `org.postgresql.Driver`); Micronaut 4 ignores `application.yml` without snakeyaml (not one key had applied, tracing
  included: moved to properties); the Micronaut BOM pins older AWS SDK modules (the SDK's own BOM aligns them);
  micronaut-openapi on test compilation writes a second document that shadows the real one. Idiom notes: Micronaut serde
  and Fastify's Ajv coerce a scalar into a string (`tags: [1]` binds as `"1"`); Micronaut serde does not name the
  property on a shape mismatch, so that 422 names `body`; on SIGTERM a JVM exits 143 after draining (Node and Python
  exit 0). Kotlin, Scala and Clojure follow as B263's second batch.
- **B263, batch 2 (ktor, http4s, ring, compojure), 2026-11-29:** all four on v2 (21/29/20/20 tests), image smoke OK,
  integration 6/6 each (`integration-kotlin`, `-scala`, `-clojure`: each build tool in its own image), on the same
  shared Java module (Gradle, sbt and Leiningen all compile `src/main/java`). Ktor 2 -> 3 and Kotlin 2.4 (owner-approved:
  Ktor 2 was unmaintained since 2024-11), with Micrometer 1.17 to match. `sync-golden-shared.sh` learned ecosystem
  targets (`java/` reaches the Kotlin, Scala and Clojure paths) and per-path skips (Scala and Clojure skip the JUnit
  test and cover it in munit / clojure.test). The two Clojure paths differ only in routing, so a shared Clojure layer
  (`golden-paths-shared/clojure/`: Ring middleware, handlers, clojure.spec, the tests) serves both. Idiom notes:
  http4s's `RequestId` middleware renders dashed UUIDs (a 4-line middleware keeps the 32-hex id); Compojure names a
  route `/items/:id` (normalised to `/items/{id}` for the metric); a handler that throws must still count under its
  route, so the router names the template on the request before handling; sbt and test2junit keep earlier runs'
  reports, so the runner clears each report directory first. Kotlin, Scala and Clojure had no coverage extractor in
  `coverage-ratchet.sh`, so these four had no coverage baseline. **Closed 2026-12-04 (B163 close-out, owner: "Close the
  JVM gap first"):** Ktor is measured by Gradle's built-in jacoco plugin (JaCoCo 0.8.16, from an init script, the build
  untouched), http4s by the JaCoCo agent on sbt's JVM over its Scala and shared-Java packages, both on JaCoCo's
  instruction counter as the Java paths are (Ktor 53.0, http4s 44.7, the shared integration module included); Ring and
  Compojure by lein-cloverage 1.2.4 (Clojure compiles at runtime, so JaCoCo cannot map it), lines under the `:default`
  selector (83.93, 84.02). Both packages owner-approved.
- **B264 (nethttp, gin, echo, fiber), 2026-11-29:** all four on v2 (36/36/36/38 tests: the shared harness's 31
  rows, the drain, the process-level run and its three startup refusals; Fiber adds its own serve and last-resort
  handler), coverage 94.2/94.1/91.7/92.6 (baselines raised from 86.7/92.3/91.7/91.7), image smoke OK, integration 7/7
  each against real backends (`integration-go`), scaffolds OK (tests, image and smoke). One shared Go module,
  `golden-paths-shared/go/shared/` (`weyland.lab/golden/shared`), synced into each path as a nested module that the
  path `replace`s, so the path's `go.sum` covers it; the contract tests are a shared harness (`contract.Run`) that
  drives any framework through a `Do(*http.Request) *http.Response`, which is how Fiber (`app.Test`) shares it. The
  clients (pgx 5.13, go-redis 9.23, franz-go 1.22, minio-go 7.4) compile only under the `backends` build tag, so the
  image binary cannot carry them; validator/v10 serves Gin, Echo and Fiber; OTel SDK 1.47 with a small span middleware
  per path (otelecho is deprecated and Echo-v4-only, otelfiber unreleased since 2025-05). All owner-approved 2026-11-29.
  Idiom notes: the stdlib mux sets `r.Pattern` on the request it routes, a copy once a middleware calls
  `WithContext`, so the innermost layer passes the template out; Echo v5 and Gin route before their middleware runs,
  Fiber and net/http only after, so their spans are renamed once the route is known; `json.Encoder` ends a body with a
  newline, so the smoke and the tests compare trimmed bodies. Gaps closed on the way: the lane would have discovered
  each synced `shared/` (a nested `go.mod`) as its own project (excluded, bats-tested); the sync header was `#` on a
  copied `go.mod`, which Go cannot parse (`//` now, bats-tested); and the `trunk-upload` gate in
  `golden-integration.yml` named only the Python and Node steps, so a run narrowed to a JVM or Go integration step
  uploaded no JUnit (all seven named now). **A real migration race, found by the tier:** `go test` runs the
  path's package and the shared package at once, and two `CREATE TABLE IF NOT EXISTS` on a fresh database collide
  (SQLSTATE 23505 on `pg_type`'s unique index), as two replicas starting together would. The Go store now migrates
  under `pg_advisory_xact_lock`, proven by eight concurrent opens on a database of their own (Red 3/3 before, Green
  5/5 after). The Python, Node and JVM adapters ran the same unguarded statement and failed the same test
  (Python 3/3 with `DuplicateTable`, Node and Java 2/3 with 23505); all four now migrate under one advisory-lock key
  (`0x676F6C64656E`, so stores in different languages on one database also queue), each Green 5/5 (owner: "yes, fix
  the race in the other three too"). Java adds a unit test of `migrate`'s commit/rollback decisions (the JaCoCo
  baselines rose to 40.5/43.3/39.6); Kotlin skips it in its marker (the java lane finds `*Test.java` by `pom.xml`).
  **CI #757 errored before any step ran:** widening the `trunk-upload` gate left an unclosed parenthesis in its
  `evaluate:` expression, which YAML lint and `woodpecker-cli lint` both pass (the server parses expressions only at
  pipeline creation). `scripts/check-woodpecker-expressions.py` (repo-guards, so `local-gates` runs it) now checks
  every expression's parentheses and string literals, and fails on the #757 file.
- **B265 (axum, actix, rocket), 2026-11-30:** all three on v2 (25 tests each through one shared harness: the
  `contract_tests!` / `run_tests!` macros generate every row with each framework's own test attribute and client:
  Axum `oneshot`, `actix_web::test`, Rocket's local `Client`), image smoke OK, integration 7/7 each against real
  backends (`integration-rust`, about 2 min with a warm cargo cache), scaffolds OK (tests, image and smoke). One shared
  crate, `golden-paths-shared/rust/shared/` (`golden-shared`), synced into each path as a workspace member so
  `cargo test -p golden-shared` runs from the path; the v2 smoke is `src/bin/v2smoke.rs` (std + serde_json), built
  with the server. Axum 0.7 -> 0.8 (owner-approved); the clients (sqlx 0.9.0 with runtime queries, so no offline
  mode; redis 1.8.2; rdkafka 0.39.0; aws-sdk-s3 1.159.0 configured by hand) compile only with the `backends`
  feature, and each Dockerfile fails if `cargo tree` finds one in the default build (proven to fire). rdkafka builds
  librdkafka from C, so the integration step installs g++ and make; the image never does. Coverage baselines are
  CI-measured (63.89 / 63.15 / 62.01): a local cargo-llvm-cov counted 64.62 on identical Axum code, and CI #761 failed
  on that difference. Bugs the harness caught: a dropped oneshot sender completed the "store failed" receiver, so
  every server shut down as it started; Actix middleware that cloned the request before routing made the router panic;
  `actix_web::test::call_service` panics on a service error (the adapter uses `try_call_service`). Idiom notes: Rocket
  0.5 does not report port 0 back (a free port is reserved first) and its shutdown grace makes a stop wait for idle
  connections; Rocket answers a wrong method with 404, not 405. Gaps closed on the way: the sync header is `//` in
  `.rs` files (bats-tested), the lane never discovers a path's synced crate as its own project (bats-tested), and
  `trunk-upload` names `integration-rust`.
- **B266, .NET (aspnet), 2026-11-30:** on v2 (35 tests through `WebApplicationFactory<Program>`, Kestrel for the
  drain and the start/stop), image smoke OK, integration 7/7 (`integration-dotnet`), scaffold OK. .NET 8 -> .NET 10
  (owner-approved: .NET 8 support ended 2026-11-10; .NET 10 is the LTS); C10 is native there
  (`Microsoft.AspNetCore.OpenApi`, `/openapi/v1.json`); C11 is OpenTelemetry's ASP.NET Core instrumentation, its span
  named by the route. The clients live in a `Backends` project the app never references, and the integration tests in
  a project outside `golden.sln`, so the unit lane never builds them; the Dockerfile fails if a client assembly is
  published (proven to fire: `Npgsql.dll`). The v2 smoke is a small console project (`Smoke/`), since the aspnet image
  has neither Python nor curl. Idiom notes: the sdk/aspnet images set `ASPNETCORE_HTTP_PORTS=8080`, which beats a
  test's ephemeral port unless `http_ports` is cleared; `WebApplicationFactory` disposes the clients it made, so a
  drain test's in-flight request needs its own `HttpClient`; `StoppedAsync` of an `IHostedLifecycleService` runs after
  the server drained, the place to close the store.
- **B266, Ruby (rails, sinatra), 2026-12-01:** both on v2 (24 tests each: the shared harness's rows in-process
  through `Rack::MockRequest`, and Puma for real for the start/stop, the refusals, the drain and tracing), image smoke OK,
  integration 7/7 each (`integration-ruby`), scaffolds OK, rubocop clean. One shared module (`golden-paths-shared/ruby/`:
  the runtime, the envelope and rules, a Rack middleware for C4/C5 and the span name, Prometheus metrics, OpenTelemetry,
  the pg/redis/rdkafka/aws-sdk-s3 backends, the shared Puma config, the harness and the v2 smoke). Rails uses the
  shared pg store, not ActiveRecord (owner-approved). The client gems sit in an optional Bundler group: the unit lane
  and the image never install them, and the Dockerfile fails if one is (proven to fire). Idiom notes: Puma 7's
  `after_stopped` fires as the graceful stop BEGINS (it is where the service stops being ready; the store closes in an
  `at_exit` after the drain), and `raise_exception_on_sigterm` (default true) makes a clean stop exit non-zero;
  OpenTelemetry Ruby's `c.use` installs nothing unless the instrumentation gem is required first, and the batch
  processor needs an explicit flush at exit; in an API-only Rails app the Rack tracing middleware must be inserted
  before initialization (ActionPack's Railtie loads too late from an initializer) and the route-named span comes from
  the shared middleware; Rails 8 keeps the matched route object in `action_dispatch.route` (the pattern string is
  computed on demand); Rails parses JSON bodies into params and raises on a malformed one inside its own parameter
  logging, before `rescue_from` can see it, so its JSON parser is removed and the controller parses the body. **Gap
  closed:** `run-lang-scan.sh` called a scanner "not installed" whenever its output contained "not found", and rubocop
  quotes the code it flags (`not_found("item ... not found")`): it now matches only the shell's own forms
  (`: not found`, `command not found`), bats-tested both ways.
- **B266, PHP (slim), 2026-12-01:** on v2 under FrankenPHP worker mode (owner-approved: `php -S` starts every request
  from nothing, so the in-memory store could not survive a POST), 25 tests (21 in-process, 4 under FrankenPHP for real:
  start/stop, both refusals, the drain, an exported span), image smoke OK, integration 7/7 (`integration-php`), scaffold
  OK, phpstan level 6 clean. One path, so no shared module. The clients are `require-dev` (in the committed lock, never
  in the `--no-dev` image; the Dockerfile fails if one is there, proven to fire); Postgres and Kafka are the
  `pdo_pgsql` and `rdkafka` extensions, built only in the integration step (this reverses the earlier "skip" for PHP
  Kafka). Idiom notes: PHPUnit 10+ collects only the class named after its file, so a second test class in one file is
  silently never run (found when 6 of 7 integration tests ran); Slim resolves the route on the request it passes inward,
  so the outer middleware gets the route pattern through a holder the request carries; FrankenPHP waits for an in-flight
  request beyond Caddy's `grace_period`, and a refused boot is retried about 6 times (about 4 s) before the process
  exits 1; the FrankenPHP image's 128M `memory_limit` crashed phpstan. **Gaps closed:** `run-lang-scan.sh` now fails
  a lane on exit 127 (a missing `vendor/bin` tool printed `No such file or directory`, which no pattern matched) and on
  a crashed scanner (phpstan exits 1 for a crash and for findings alike); `new-service.sh` no longer copies `vendor/`;
  SonarQube's coverage leaves `golden-paths-shared/**` out (owner, 2026-12-01), with a bats guard.
- **B267, BEAM (phoenix, plug, cowboy), 2026-12-01:** all three on v2. Phoenix and Plug share one Elixir module
  (`golden-paths-shared/elixir/`: runtime, envelope and rules, a request plug for C4/C5/C11, a JSON body plug, metrics,
  tracing, backends, the harness and the v2 smoke); Cowboy is Erlang on its own. Tests: 23 per Elixir path (19 rows
  in-process through `Plug.Test`, 4 under `mix run` for real), 22 for Cowboy (18 rows over a live listener, 4 in a BEAM
  of its own); every process test shown Red under a mutation. Image smoke OK for all three, integration 7/7 each (one
  `integration-beam` step, 21 cases), scaffolds OK, strict credo and xref clean. The clients are `only: :integration`
  (Mix) or the rebar3 `integration` profile, never in a release; each Dockerfile fails if one is (proven to fire).
  Idiom notes: TelemetryMetricsPrometheus.Core attaches its handlers in a message to itself after `start_link`
  returns, so events fired at once are lost (a synchronous call waits them in); Phoenix records only its router, not
  the route (`Phoenix.Router.route_info/4` answers it), while Plug.Router records `:plug_route`; Plug.Parsers raises a
  400 before any route can answer a malformed body, so a plug of our own decodes it (and fetches the query string);
  the OTel SDK reads its resource as `:opentelemetry` starts, before the app, so the service is named in
  `config/runtime.exs` (Elixir) and the release only LOADS the SDK and the app starts it (Erlang); the Erlang OTLP
  exporter needs `inets` and fails to initialise with only a warning without it; Ranch gives each connection 5 s when
  the listener stops, so a drain test must hold its request longer than that or it proves nothing; relx's `eval`
  needs a running node and a compiled escript needs `compiler` (absent from the release), so the Cowboy smoke is an
  interpreted escript; ex_aws 2.7.0's hackney adapter crashes on hackney 4's HEAD answer (no body); rebar3 locks only
  the default profile, so the integration profile pins its transitive packages. **Gaps closed:** Cowboy's
  `rebar.lock` was git-ignored (no pins at all): now committed; the Elixir paths had no `mix.lock`: now committed;
  Cowboy had no `.dockerignore`, so a local `_build` entered the image build; `new-service.sh` no longer copies
  `_build/` or `deps/`.
- **B266 reopened: the coverage ratchet for .NET, Ruby, PHP, Elixir and Erlang, 2026-12-01** (owner: "yes, reopen B266
  and add the coverage lanes"; B266 had closed with its "coverage lines raised" criterion unmet, and B267 makes the
  same promise). `coverage-ratchet.sh` now reads coverlet's Cobertura `line-rate` (.NET; the test project already
  carried coverlet.collector 6.0.2), SimpleCov's `coverage/.last_run.json` (Ruby; simplecov 1.3.2, started first in
  each `test_helper.rb`), PHPUnit's text summary over pcov 1.0.12 (PHP; built in test-php only; `phpunit.xml.dist`'s
  `<source>` names `src/` minus the backends), `mix test --cover`'s Total row (Elixir; threshold 0, since the
  ratchet is the gate, and the shared harness modules ignored) and `rebar3 cover`'s total (Erlang). Each format was
  observed from the real tool in its CI image, then pinned in `scripts/tests/coverage-ratchet.bats` through a new
  `measure <lang> <dir>` verb; a tool that writes no report is a broken lane (exit 2), never 0%. Baselines are CI's
  first measurement. Kotlin, Scala and Clojure still have no extractor.
- **B268, half 1 in progress: Perl (mojolicious), 2026-12-01:** on v2 (22 tests: 18 rows in-process through
  Test::Mojo, 4 with the script for real: start/stop, both refusals, the drain, an exported span; each process test
  shown Red under a mutation), image smoke OK through the long tail's shared POSIX-sh v2 smoke
  (`golden-paths-shared/longtail/`, synced into every long-tail path that opts in), integration 4/4 against a real
  Postgres (`integration-perl`; the long tail's tier is Postgres only), scaffold OK, perlcritic clean. CPAN has no
  lock file, so the cpanfile pins every distribution exactly, transitive ones too (61; Cpanel::JSON::XS held at 4.82
  for the 14-day rule). Idiom notes: Mojo::JSON escapes `/` as `\/`; Perl::Critic reads signatures as prototypes;
  the Perl OTel SDK exports OTLP as gzip-compressed JSON when no protobuf library is installed, and its shutdown
  returns a Future to wait on; a 48-bit hex literal is non-portable in Perl, so the lock key is decimal and the
  integration tier asserts it equals 0x676F6C64656E (a mistyped decimal was caught that way). **Gaps closed:** the
  integration runner waits only for the backends an ecosystem uses (the long tail: Postgres); `scripts/ci/tap2junit.pl`
  (core Perl's TAP::Parser) turns TAP into JUnit, failing closed on no tests, a short plan or a crash.
- **B268, half 1: Lua (openresty), 2026-12-01:** on v2 (21 tests: 18 rows in-process through `golden.app`, the
  handler nginx calls, under busted on OpenResty's LuaJIT; 3 with OpenResty for real: start and graceful stop, both
  refusals, the drain, the drain shown Red when the quit is SIGTERM), image smoke OK (shared POSIX-sh smoke), integration
  4/4 against a real Postgres (`integration-lua`, resty scripts as TAP through `tap2junit.pl`'s new `TAP_EXEC`; the race
  test shown Red without the lock: 3 of 3 runs hit `pg_class_relname_nsp_index`), scaffold OK, luacheck clean. The base
  is pinned to 1.27.1.2-13 (it floated on `alpine`), and the lanes moved from lua5.4 to that image's `-alpine-fat`
  variant. C11 is skipped: opentelemetry-lua is not published to a registry (owner). Metrics are hand-written, not
  nginx-lua-prometheus (it needs nginx shared memory, which the in-process specs do not have). Idiom notes: nginx
  clears the environment, so each variable is named with `env`; `ngx.now()` is cached until `ngx.update_time()`;
  SIGTERM is nginx's fast stop, so the image sets `STOPSIGNAL SIGQUIT`; pgmoon needs lua-resty-openssl for Postgres's
  SCRAM-SHA-256 login (owner-approved, integration step only) and decodes `json` columns itself; a cosocket resolves
  through nginx's resolver, which ignores search domains, so the store resolves its host through libc `getaddrinfo`
  (CI #774 failed on the sidecar's short name; reproduced locally only once the container had Kubernetes'
  `ndots:5`, because Docker's networks set `ndots:0` and never search). Coverage: luacov (Lua) and Devel::Cover
  (Perl, the statement figure) in the test lanes, ratcheted.
- **B268, half 1: Julia (oxygen), 2026-12-02:** on v2 (76 assertions: 57 in-process through `Oxygen.internalrequest`,
  the router and middleware the server runs; 19 with `main.jl` for real: start and graceful stop, both refusals, the
  drain, shown Red when the store closes before the server), image smoke OK (shared POSIX-sh smoke), integration 4/4
  against a real Postgres (`integration-julia`; the race test shown Red without the lock: 3 of 3 runs hit
  `pg_type_typname_nsp_index`), scaffold OK, JuliaFormatter clean, coverage 98.58% (Julia's own `--code-coverage`, the
  child servers' `.cov` files merged per line). C10 is native (Oxygen's document at `/openapi.json`); C11 is skipped
  (owner). Postgres is a package extension on a weak dependency (LibPQ 1.18.0), so the image never installs it; the
  integration environment keeps the main Manifest's versions and adds LibPQ's 31 packages, each checked against the
  14-day rule (TimeZones held at 1.22.4). The base is pinned to julia 1.11.9 (it floated on 1.11). Idiom notes:
  Julia's runtime exits on SIGTERM with no hook and turns SIGINT into an `InterruptException` inside whichever task is
  running (an in-flight request answered 500), so the drain is on SIGUSR2 through a libuv signal watcher and the
  image's `STOPSIGNAL` (its handle must be zeroed: Julia walks every handle at exit); a typed `id::Int` path parameter
  that fails to parse is Oxygen's own 500, so the id is validated by hand.
- **Rust coverage baselines re-measured, 2026-12-02 (owner):** test-rust ran on the floating `rust:1-slim`, and
  llvm-cov counts code regions differently per rustc, so the ratchet flipped with whichever toolchain a node had cached
  (rocket 62.01 / 61.43 in #769 and #778; the tests are deterministic: four runs per path under one toolchain gave one
  figure each). test-rust is pinned to `rust:1.99.1-slim` and prints `rustc --version`; the Rust rows were reset to the
  1.99.1 figures (axum 64.62, actix 65.04, rocket 61.45; rocket's is lower by a compiler recount, not lost tests). A
  Rust bump re-measures those rows in the same commit. **Follow-up, 2026-12-02 (CI #781):** rocket still fell to
  61.02 under the pinned rustc, because the step installed cargo-llvm-cov unpinned into a cached `CARGO_HOME` that
  keeps whatever version a node first installed; the tool's version moves the count as rustc's does. Pinned to 0.9.1
  (`cargo install --version` replaces any other cached version) with `cargo llvm-cov --version` printed; under it the
  three figures equal the committed baselines, so no baseline changed.
- **B268, half 1: R (plumber), 2026-12-02:** on v2 (83 assertions: in-process through `golden_call`, the router
  httpuv calls, and `run.sh` for real: start and stop, both refusals, the drain, an exported span; the drain shown Red
  when run.sh passes SIGTERM straight to R, the span Red when no span starts), image smoke OK (shared POSIX-sh smoke),
  integration 4/4 against a real Postgres (`integration-r`; the race test, eight forked openers, shown Red without the
  lock: 3 of 3 runs), scaffold OK, lintr clean (a `.lintr` for the repo's 120 columns), coverage 80.77% (covr; the child
  processes' lines are not followed). C10 is native (plumber's document); C11 is otel + otelsdk 0.3.0 (owner-approved),
  OTLP/HTTP protobuf. Pinned: R 4.6.2 and every package from one dated Posit snapshot (2026-11-15; rocker's repo is
  `latest`), so the tree is fixed and each version passes the 14-day rule. Idiom notes: R cannot drain on a signal
  (SIGTERM ends it; SIGINT interrupts the running request and httpuv swallows it when idle), so `run.sh` turns SIGTERM
  into a stop file the service loop checks between requests; plumber's hooks never see a handler's returned response
  (the serialize step is skipped), so C4/C5 wrap `pr$call`; plumber's JSON parser turns malformed JSON into a 500, so
  `POST /items` takes no parser; RPostgres does not expand a URI given as `dbname`; otelsdk links `libprotobuf32t64`.
- **B268, half 1: Dart (shelf), 2026-12-02:** on v2 (22 tests: in-process through `buildHandler`, the Pipeline the
  server runs, and the compiled server for real: start and stop, both refusals, the drain, an exported span; the drain
  shown Red without the wait for active connections, the span Red with tracing off or with the server calling exit()),
  image smoke OK, integration 4/4 against a real Postgres (`integration-dart`, plus the integration package's own
  `dart analyze`; the race test shown Red without the lock: 3 of 3 runs), scaffold OK, analyzer clean, coverage 75.60%
  (coverage 1.16.0, `test_with_coverage`). C10 is skipped (shelf has no native document); C11 is opentelemetry
  0.18.11+1 (owner-approved), OTLP/HTTP protobuf. Pinned: Dart 3.14.0 and `debian:trixie-20261104-slim`. Postgres is
  `integration/`, a package of its own that registers its store (Dart has no optional dependencies, so the image's
  build has no Postgres client at all). Idiom notes: `HttpServer.close()` returns before requests finish, so the stop
  waits on `connectionsInfo().active`; the OTel SDK's flush returns nothing to await, so the server ends when its event
  loop is empty rather than calling `exit()`; shelf_router has no 405. **Gaps closed:** the Dart scan ran `dart analyze`
  with no dependencies fetched, so every import failed and ~200 lines of resolution errors counted as findings (`rc=3`,
  green, since B160): it now runs `dart pub get` first and fails closed when that fails. The golden-path smoke runner
  now waits for buildkitd before building (CI #780: shard 2's first two builds hit "connection refused" while the
  service started) and no longer prints "No such file" for each path without a `.smoke-memory`.
- **B268, half 2: Swift (vapor-app), 2026-12-03:** on v2 (22 tests: 18 in-process through XCTVapor, 4 with the built
  `Run` binary for real: start and stop, both refusals, the drain, an exported span; the drain shown Red without the
  in-flight wait, the span Red with tracing off), image smoke OK, integration 4/4 against a real Postgres
  (`integration-swift`; the race test shown Red without the lock: 3 of 3 runs hit 23505 or 42P07), scaffold OK,
  swift-format clean (a `.swift-format` for 4-space indentation and 120 columns), coverage 97.03% over `Sources/`
  through llvm-cov (SwiftPM's own codecov JSON covers every dependency, 6.83%, and building it outgrew the 4Gi step:
  CI #784 exit 137 after every test passed; the extractor now merges the raw profiles itself, measured under a 4 GiB
  cap). C10 is skipped (Vapor's OpenAPI is a plugin, not in the
  approved set); C11 is swift-otel 1.6.0 (owner-approved), with grpc-swift-nio-transport 2.13.0 and swift-protobuf
  1.41.0 held for the 14-day rule and swift-service-context held at 1.5.1 (Vapor's 1.3 and swift-distributed-tracing
  1.7 both declare `ServiceContextModule`: a build error). Postgres is `integration/`, a package of its own whose
  manifest derives the path's identity from its directory (`Context.packageDirectory`), so a scaffold keeps working.
  Idiom notes: Vapor's `execute()` returns at once on SIGTERM and its shutdown runs lifecycle handlers before the
  request in flight finishes, so the store closes after an in-flight count reaches zero; Foundation's `JSONEncoder`
  on Linux varies key order per call (sorted keys); PostgresNIO's `query` returns before the statement completes (a
  `CREATE DATABASE` had not happened when the next connection looked), so every statement is drained, and a failed
  open must close its connection (PostgresNIO asserts on a dropped open one). Gap closed: the Swift ratchet also
  measures `golden-paths/mobile/swift-ios`, which had no baseline row.
- **B268, half 2: Haskell (scotty), 2026-12-03:** on v2 (22 tests: 18 in-process over the WAI application the server
  runs, 4 with the executable for real: start and stop, both refusals, the drain, an exported span; the drain shown Red
  when the store closes before the socket, the span Red with tracing off), image smoke OK, integration 4/4 against a
  real Postgres (`integration-haskell`; the race test shown Red without the lock in 2 of 3 runs, weaker than the other
  ecosystems' 3 of 3), scaffold OK, hlint clean, 0 GHC warnings, coverage 77.92% as CI measures it (hpc: the contract
  suite's expressions over the library; 77.96 locally). C10 is skipped (Scotty has no native document); C11 is hs-opentelemetry 1.0.0.0
  (owner-approved). Pinned: haskell 9.8.4, and `index-state` 2026-11-19 in `cabal.project`, so the solver only sees
  versions at least 14 days old (54 packages added with OpenTelemetry, none of the 139 pinned before moved).
  postgresql-libpq is held at 0.10.2.0: 0.11 needs libpq 14.12 and the image has libpq 13. Idiom notes: Scotty does
  not expose the matched route, so C5 labels from the same route table the routes follow; Warp's graceful shutdown
  (`setInstallShutdownHandler` + `setGracefulShutdownTimeout`) drains, and the store closes once `runSettings`
  returns; a test that runs Warp needs the threaded runtime (without it the receiver accepted connections and never
  answered, hiding the span). **Known issue:** haskell 9.8 images are Debian bullseye, past end of life (its security
  pool returns 404); the integration step reads libpq from Debian's archive, and a GHC on a supported Debian is the
  lasting fix.
- **B268, half 2: Ada (aws), 2026-12-03:** on v2 (14 tests: 11 in-process over AWS on a free port with AWS.Client,
  which is AWS's own test client since it has no mock request API; 3 with `bin/server` as a process: both refusals,
  SIGTERM stop, the drain; the drain shown Red without the in-flight wait, the stop Red without the SIGTERM handler),
  image smoke OK, integration 4/4 against a real Postgres (`integration-ada`, gnatcoll_postgres 25.0.0; the race test
  shown Red without the lock in 3 of 3 runs), scaffold OK, 0 GNAT warnings, coverage 97.47% (gcov over `src/*.adb`).
  C10 and C11 are skipped (owner-approved: no native document, no maintained OpenTelemetry SDK). Pinned: `alire.toml`
  to exact versions (aws 25.2.0, aunit 24.0.0, gnatcoll/xmlada/libgpr 25.0.0; it had none, so every build resolved
  the newest), and `ubuntu:noble-20261110` for the image and the lanes (it floated on 24.04). Idiom notes: the
  dispatcher (`AWS.Dispatchers.Handler`) is how the `Runtime` is injected; **AWS's `Shutdown` does not drain** (it shuts
  the socket of every slot not closed, a request mid-response included), so the stop waits for the in-flight count
  first; GNATCOLL.SQL.Exec records a failed statement instead of raising, so the store checks every one; GNAT 14.2
  crashes on `'Reduce` over a filtered aggregate (a loop instead).
- **B268, half 2: C (libmicrohttpd), 2026-12-03:** on v2 (83 checks: in-process over libmicrohttpd on a free port with
  a raw-socket client, so no libcurl, and the built server as a process: both refusals, SIGTERM stop, the drain; the
  drain shown Red without the in-flight wait, the stop Red with SIGTERM left to its default), image smoke OK,
  integration 4/4 against a real Postgres (`integration-c`, libpq; the race test shown Red without the lock in 3 of 3
  runs), scaffold OK, 0 GCC warnings (`-Wall -Wextra`), cppcheck clean, coverage 98.10% (gcov over `src/*.c`). C10 and
  C11 are skipped (owner-approved). cJSON 1.7.18 from Debian trixie parses bodies (owner-approved). Pinned: `gcc:14.3.0`
  (gcc:14 moved to 14.4 on 2026-11-25, inside the 14-day rule) and `debian:trixie-20261104-slim`; the old runtime
  installed `libmicrohttpd12`, which trixie no longer has (it is `libmicrohttpd12t64`). Idiom notes: SIGTERM is blocked
  in every thread and taken with `sigwait` in `main`, so nothing runs in a signal context; **`MHD_stop_daemon` does not
  drain**, so the stop quiesces, waits for the in-flight count, then stops; one thread per connection, so a slow
  request holds only its own.
- **B268, half 2: C++ (httplib), 2026-12-03:** on v2 (14 doctest cases, 119 assertions: in-process over
  `httplib::Server` on a free port with `httplib::Client`, and the built server as a process: both refusals, SIGTERM
  stop, the drain; the drain shown Red when the store closes before `stop()`, the stop Red with SIGTERM left to its
  default), image smoke OK, integration 4/4 against a real Postgres (`integration-cpp`, libpqxx 8.0.2, owner-approved;
  the race test shown Red without the lock in 3 of 3 runs), scaffold OK, 0 warnings (`-Wall -Wextra`), cppcheck clean,
  coverage 96.91% (gcov over `src/*.cpp`). C10 and C11 are skipped (owner-approved). nlohmann/json 3.11.3 from Debian
  trixie (owner-approved). Pinned: `gcc:14.3.0` and `debian:trixie-20261104-slim`. Idiom notes: the middleware is
  cpp-httplib's own hooks (pre-routing, exception, error handler, logger), the request's state thread-local since one
  pool thread serves it; **`Server::stop()` drains** (unlike AWS and libmicrohttpd: measured, the drain holds with no
  wait of ours); `ordered_json`, since plain `json` sorts keys; libpqxx 8 yields `row_ref` from results. A test-only
  trap: `bind_to_any_port` also listens, and `stop()` closes nothing on a server that never ran, so a "free port"
  probe kept listening and, under `SO_REUSEPORT`, took connections meant for the server under test.
- **B268: Rust rocket's coverage flake, 2026-12-03:** the figure read 61.45% (CI #782) and 61.02% (#788) on the same
  pinned rustc and cargo-llvm-cov. Diffing per-line coverage across five identical runs found the drain test's
  connect-retry branch, covered only when the first connect lost the race with liftoff. The test now waits on the
  server's readiness and connects once: 61.85% on five runs.
- **B269, first half: the three SPAs (vite-react, vue, angular), 2026-12-04:** on the adapted v2. Each has a list route
  with loading, empty and error states (the v2 envelope rendered with its code and request id), a detail route by `:id`,
  and a create form whose 422 field errors show beside their fields. Their component tests answer from the **recorded
  contract fixture** (eight real FastAPI answers; a re-record is byte-identical): Vite+React 17, Vue 16, Angular 18
  tests, 100% statements each, and in each path four mutations (no empty state, no field error, no loading state, an
  envelope without its request id) go Red. Each server proxies `/api` to `GOLDEN_API_URL`, answering the v2 envelope
  when the backend is missing or down. The smoke (owner: "jsdom render") serves the fixture as the backend and renders
  `/items` and `/items/1` from the built bundle in jsdom; jsdom runs no `<script type="module">`, so
  `smoke/render.mjs` evaluates the bundle's ES modules with Node's `vm.SourceTextModule` in jsdom's own context
  (shown Red on a build whose list hides the item names). Fixes it needed: Node's fetch rejects jsdom's `AbortSignal`
  (Angular always passes one); scripts resolve against `<base href>`. Packages owner-approved; vue-router is 4.6.5,
  not 5.5.1 (owner: 5.x wants Vite 7.3+). The runtime audit of all three images is clean. Shared:
  `golden-paths-shared/frontend/` (`contract/`, `server/api-proxy.mjs`, `smoke/`), with the sync script now carrying its
  generated mark in a JSON copy as a leading `"_generated"` key.
- **B269, second half: the three SSR frontends (nextjs, react-router, astro), 2026-12-04:** on the adapted v2, each in
  its framework's server idiom: Next.js server components plus a server action through `useActionState`, React Router
  loaders and an action (`<Form>`, `useNavigation`, `HydrateFallback`), and Astro server-rendered pages with one React
  island (`@astrojs/react`, owner-approved) posting through an `/api` endpoint. The issue's SSR edge case is met: each
  tests its SERVER path (server components, loaders, actions and the proxy called with the recorded contract fixture)
  and its CLIENT path (the client form, `createRoutesStub`, the island). Next.js 20, React Router 23, Astro 25 tests,
  100% statements each, four mutations Red in each path. The shared SSR smoke now requires the rendered item element
  (`data-testid="item-1"`), not just the names (Next's RSC payload and React Router's loader data carry them unrendered);
  shown Red on a build whose list renders no item elements. React Router's component tests run in a small jsdom
  environment with Node's Fetch classes (`test/jsdom-with-fetch.mjs`), since Jest 29's jsdom has none. Astro's test
  libraries (testing-library, jest-environment-jsdom) owner-approved, the same versions the React paths use. Astro has
  no client loading state for its server-rendered pages (a page load is the browser's own); its island's pending submit
  is its loading state.
  **Security, found on the way:** the React Router path ran react-router 8.5.0, with two HIGH runtime advisories on its
  SSR server (GHSA-2rq8-3rm6-2w8f, GHSA-qhgm-jj2j-75wj); re-locked at 8.5.2 (owner-approved) with
  `npm install --before`, since its packages pin each other exactly and neither `npm install` nor `npm update` could move
  the old lock. Runtime audit 4 high to 0; full audit 15 to 3, none high.
- **B270: the mobile clients (flutter, react-native, swift-tokamak; swift-ios compile-only), 2026-12-04:** on the
  adapted v2, each in its own idiom (the table above): list and detail screens, a create form with field errors (its
  own validation and the backend's 422), and loading, empty and error states with the envelope's code and request id,
  tested over the recorded contract fixture. Flutter 19 tests, React Native 16, swift-tokamak 21, swift-ios 24; four
  mutations Red in each. Coverage: Flutter and React Native 100% (new baseline rows; the ratchet now measures both,
  Flutter by `flutter test --coverage`); swift-ios 100% of its Linux-built code; swift-tokamak has no figure (`carton
  test` reports no coverage). **What is and is not verified:** widget and component level only; no emulator, simulator
  or device runs. swift-ios's SwiftUI screens (`NavigationStack`, the form, `.task` loading) are written but **never
  compiled in the lab** (no macOS, B168); only the Foundation-and-Observation `Items` module they bind to is built and
  tested, on Linux. Tokamak's static renderer draws no `Button`s, so its tests call the actions directly; its wasm tests
  read the fixture through Node's `fs` (WASI has no file access). The scaffolder now scaffolds mobile clients
  (`scripts/new-service.sh mobile/<framework> <name>`: no Dockerfile, the `golden-<framework>` token, a client README,
  no service onboarding), and each scaffold passes its lane in its CI image. Fixed on the way: a scaffolded frontend
  (B269) kept the "edit the source" marker in its JSON fixture copy. Packages owner-approved: provider 6.1.5+1 and http
  1.6.0 (Flutter, with a committed `pubspec.lock`; the lane image pinned to `ghcr.io/cirruslabs/flutter:3.44.0`, which
  `stable` already was, since CirrusLabs stopped publishing in May), React Navigation 7 with Expo 58's own
  react-native-screens and safe-area-context. JavaScriptKit is named in swift-tokamak's manifest at its already-pinned
  0.22.3. React Native's audit findings (cross-spawn, minimatch, ws, zod, in Expo's CLI tree) predate B270, and none is
  reachable from the four new packages.

## Risks

| Risk | Mitigation |
|---|---|
| Matrix explosion | the deep contract is uniform; integration is per ecosystem; the long tail is Postgres-only |
| CI wall clock | change-selected integration steps; each sub-item measures and records its CI minutes; integration runs in the parallel fixtures workflows (B200) |
| `services:` not working on the k8s backend | proven (or replaced) in sub-item 1 before anything depends on it |
| Template drift | each sub-item scaffolds a service with `new-service.sh` and runs its lanes, not only the template's |
| A long-tail framework cannot meet a row | the catalog's skip column records it with the reason; never faked |
