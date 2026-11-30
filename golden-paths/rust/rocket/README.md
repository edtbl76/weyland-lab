# Golden path — Rust / Rocket 0.5

Blessed paved-road Rocket 0.5 service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B265.

```
cargo test                                  # the contract (every v2 row), the drain, the process-level run
cargo test -- --ignored                     # the deliberate failure (proves the lane propagates)
cargo test --workspace --features backends integration   # against real backends (the integration-rust CI step)
bash scripts/run-lang-tests.sh rust         # the CI lane runs this golden path
```

## Deep contract v2, in Rocket 0.5's idiom

| Row | Here |
|---|---|
| C1 routing | routes: `GET /items?<limit>&<offset>`, `GET /items/<id>`, `POST /items` |
| C2 validation | the `Json<Value>` data guard taken as a `Result` (its error is the 422) + `validator` rules |
| C3 errors | handlers return `Failure`, a `Responder` that records itself and forwards its status to the default catcher, which writes the envelope; a 500 with no failure recorded is a panic Rocket caught. A wrong method is a 404 (Rocket has no 405) |
| C4 middleware | a fairing (`on_request` / `on_response`): `X-Request-ID` + one JSON access-log line |
| C5 metrics | by the matched route's URI, read in `on_response` |
| C8 lifecycle | `serve`: the store opens while listening, `Shutdown` drains within its grace, then the store closes (port 0 is reserved first: Rocket 0.5 does not report it back) |
| C9 tests | `rocket::local::asynchronous::Client` through the shared harness |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | a span started in `on_request`, named in `on_response` |
| C6 config + C7 DI | `shared::settings_from` (an empty `GOLDEN_GREETING` stops startup); an `AppState` with the store, settings, metrics and log, injected the framework's way |

`main()` wraps `run(env, out, err, stop)`, the whole service, so the tests start it for real on an ephemeral port
and stop it the way SIGTERM does.

**Image:** `server` and the std-only v2 smoke (`.smoke`: `./v2smoke ./server`), both from `cargo build --release`.
The backend clients compile only with `--features backends`; the default binary refuses `GOLDEN_DATABASE_URL`, and
the Dockerfile fails the build if `cargo tree` finds a client in the default build. The shared half is a synced copy of
[golden-paths-shared/rust/](../../../golden-paths-shared/rust/README.md) in `shared/` (a workspace member). Scaffold:
`scripts/new-service.sh rust/rocket <your-service>`.
