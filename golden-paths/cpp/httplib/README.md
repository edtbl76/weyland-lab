# Golden path — C++ / cpp-httplib

A blessed paved-road C++ HTTP service on **cpp-httplib** (single-header, fetched at a pinned tag). **Runnable · ephemeral
· extendable.** Meets the golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md):
`/health` `/ready` `/metrics` `/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
cmake -S . -B build && cmake --build build --target unit_tests
./build/unit_tests --test-suite-exclude=selfcheck   # in-process (httplib::Server + httplib::Client) and the server as a process
./build/unit_tests --test-suite=selfcheck           # the deliberate failure (proves the lane propagates)
(cd integration && cmake -S . -B build && cmake --build build && ./build/items_backends)   # Postgres (needs libpq-dev)
./build/golden-cpp-httplib                          # serve on $PORT (default 8080); SIGTERM drains and stops
```

Build dependencies: `cmake git nlohmann-json3-dev` (Debian); cpp-httplib v0.18.3 and doctest v2.4.11 are fetched by
CMake; `integration/` adds libpqxx 8.0.2 (fetched) over `libpq-dev`. C++20.

## Deep contract v2, on cpp-httplib's hooks

`src/golden.hpp` declares everything but `main()`; `golden_core` (the static library) is the settings, the store, the
HTTP rules, the metrics, and `install()`, which wires them into an `httplib::Server`.

| Row | Here |
|---|---|
| C1 routing | `server.Get/Post` routes, each recording its template (`/items/{id}` matched by regex) |
| C2 validation | nlohmann/json parses the body, rules by hand (`item_body`); a bad body, query, id or JSON is a 422 naming the field; names count characters, not bytes |
| C3 errors | a route throws an `ApiError`; the exception handler answers it as the envelope, anything else as a 500 whose detail goes to the log; the error handler answers an unmatched route |
| C4 middleware | the pre-routing handler sets `X-Request-ID` (echoed, or 32 hex from `/dev/urandom`) and starts the clock; the logger writes one JSON access line |
| C5 metrics | Prometheus text by hand, under a mutex, by the route's template (written by the logger) |
| C6 config | `settings_from_env` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the `Runtime` the server is installed with (its store, settings, metrics); `ItemStore` is an abstract class, memory by default |
| C8 lifecycle | the store opens before serving; SIGTERM is blocked in every thread and taken in `main` with `sigwait`: not ready, `Server::stop()`, then the store closes |
| C9 tests | doctest: in-process over `httplib::Server` on a free port with `httplib::Client`, and the built server as a process |
| C10 OpenAPI | skipped: cpp-httplib produces no document |
| C11 tracing | skipped (owner-approved) |

**The drain:** unlike libmicrohttpd and AWS, `Server::stop()` drains: it closes the listening socket and its thread pool
joins each worker after the request it is serving. Measured, not assumed: the drain test holds with no wait of ours,
and fails when the store closes before `stop()`.

**JSON output** uses `nlohmann::ordered_json`: plain `json` sorts keys, which would reorder the error envelope.

**Dependencies:** pinned: cpp-httplib v0.18.3 and doctest v2.4.11 (tags), Debian trixie's nlohmann-json3-dev 3.11.3
(owner-approved). The Postgres tier is `integration/`, a CMake project of its own (the path's sources + a libpqxx 8.0.2
store) that registers its store with `golden::register_postgres_store`; the image's build never links libpq, and a
configured `GOLDEN_DATABASE_URL` stops startup instead. The long tail's integration tier is Postgres only, by design.

**Coverage:** gcov in the test lane, ratcheted: `-DGOLDEN_COVERAGE=ON` in a separate `build-cov/` tree, the figure is the
executed lines of `src/*.cpp`.

**Image:** the server alone (libstdc++/libgcc linked statically), built on `gcc:14.3.0`, run on
`debian:trixie-20261104-slim` (both trixie, so glibc matches), rootless (uid 10001). `.smoke`: `sh smoke/v2_smoke.sh
/app/app` (the long tail's shared POSIX-sh smoke, a synced copy of
[golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)).

**Ephemeral Job + scaffolding + the onboarding declaration** work as the Python FastAPI reference — see
[../../python/fastapi/README.md](../../python/fastapi/README.md) and `scripts/run-golden-path-jobs.sh` (reads `.smoke`).
Scaffold a real service: `scripts/new-service.sh cpp/httplib <your-service>`.
