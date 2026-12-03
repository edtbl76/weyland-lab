# Golden path — C / libmicrohttpd

A blessed paved-road C HTTP service on **GNU libmicrohttpd**. **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics`
`/hello`) and deep contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)),
B268.

```
cmake -S . -B build && cmake --build build --target unit_tests
./build/unit_tests                # in-process (libmicrohttpd on a free port) and the built server as a process
./build/unit_tests --selfcheck    # the deliberate failure (proves the lane propagates)
(cd integration && cmake -S . -B build && cmake --build build && ./build/items_backends)   # Postgres (needs libpq-dev)
./build/golden-c-libmicrohttpd    # serve on $PORT (default 8080); SIGTERM drains and stops
```

Build dependencies are Debian packages: `cmake pkg-config libmicrohttpd-dev libcjson-dev` (+ `libpq-dev` for
`integration/`).

## Deep contract v2, in C

`src/golden.h` declares everything but `main()`; `golden_core` (the static library) is the settings, the store, the
HTTP rules, the metrics and the handler. `golden_handle()` is free of libmicrohttpd; `src/app.c`'s glue collects the
body, calls it, and counts requests in flight.

| Row | Here |
|---|---|
| C1 routing | the route table in `route_request` (`src/app.c`): `GET /items`, `GET /items/{id}`, `POST /items` |
| C2 validation | cJSON parses the body, rules by hand (`golden_item_body`); a bad body, query, id or JSON is a 422 naming the field; names count characters, not bytes |
| C3 errors | a rule fills in a `golden_problem` and the handler answers it as the envelope; an internal error is a 500 whose detail goes to the log |
| C4 middleware | `golden_handle` wraps every route: `X-Request-ID` (echoed, or 32 hex from `/dev/urandom`) + one JSON access-log line |
| C5 metrics | Prometheus text by hand, under a mutex, by the route's template |
| C6 config | `golden_settings_from_env` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the `golden_runtime` the handler is given (its store, settings, metrics); the store is an interface (a table of functions), memory by default |
| C8 lifecycle | the store opens before serving; SIGTERM is blocked in every thread and taken in `main` with `sigwait`: not ready, `MHD_quiesce_daemon`, wait until no request is in flight, `MHD_stop_daemon`, then the store closes |
| C9 tests | a check harness (`CHECK`-style, not `assert()`, which `-DNDEBUG` compiles away): in-process over libmicrohttpd on a free port with a raw-socket client (`test/http_client.c`, so no libcurl), and the built server as a process |
| C10 OpenAPI | skipped: libmicrohttpd produces no document |
| C11 tracing | skipped (owner-approved): no maintained OpenTelemetry SDK for C |

**The drain:** `MHD_stop_daemon` does not drain: the drain test shows a request in flight cut without the wait. One
thread per connection, so a slow request holds only its own.

**Dependencies:** Debian trixie's own packages (libmicrohttpd 1.0.1, cJSON 1.7.18). The Postgres tier is
`integration/`, a CMake project of its own (the path's sources + a libpq store) that registers its store with
`golden_register_postgres_store`; the image's build never links libpq, and a configured `GOLDEN_DATABASE_URL` stops
startup instead. The long tail's integration tier is Postgres only, by design.

**Coverage:** gcov in the test lane, ratcheted: `-DGOLDEN_COVERAGE=ON` in a separate `build-cov/` tree, the figure is
the executed lines of `src/*.c`.

**Image:** the server alone, built on `gcc:14.3.0`, run on `debian:trixie-20261104-slim` (both trixie, so glibc
matches), rootless (uid 10001). `.smoke`: `sh smoke/v2_smoke.sh /app/app` (the long tail's shared POSIX-sh smoke, a
synced copy of [golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh` (reads
`.smoke`). Scaffold a real service: `scripts/new-service.sh c/libmicrohttpd <your-service>`.
