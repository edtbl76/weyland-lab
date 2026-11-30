# Golden path — Rust / Actix Web 4

Blessed paved-road Actix Web 4 service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B265.

```
cargo test                                  # the contract (every v2 row), the drain, the process-level run
cargo test -- --ignored                     # the deliberate failure (proves the lane propagates)
cargo test --workspace --features backends integration   # against real backends (the integration-rust CI step)
bash scripts/run-lang-tests.sh rust         # the CI lane runs this golden path
```

## Deep contract v2, in Actix Web 4's idiom

| Row | Here |
|---|---|
| C1 routing | app routes: `GET /items?limit&offset`, `GET /items/{id}`, `POST /items` |
| C2 validation | `web::Json<Value>` (its `JsonConfig` error handler is the 422) + `validator` rules |
| C3 errors | handlers return `Failure`, a `ResponseError`; one `from_fn` middleware reads it back off the response, writes the envelope and catches a panic; `default_service` is the 404 |
| C4 middleware | `middleware::from_fn`: `X-Request-ID` + one JSON access-log line (the request is never cloned before routing: the router needs it uniquely owned) |
| C5 metrics | by `match_pattern()`, read after routing |
| C8 lifecycle | `serve`: the store opens while listening, `ServerHandle::stop(true)` drains, then the store closes |
| C9 tests | `actix_web::test` (`try_call_service`) through the shared harness |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | a span started before routing, named once the pattern is known |
| C6 config + C7 DI | `shared::settings_from` (an empty `GOLDEN_GREETING` stops startup); an `AppState` with the store, settings, metrics and log, injected the framework's way |

`main()` wraps `run(env, out, err, stop)`, the whole service, so the tests start it for real on an ephemeral port
and stop it the way SIGTERM does.

**Image:** `server` and the std-only v2 smoke (`.smoke`: `./v2smoke ./server`), both from `cargo build --release`.
The backend clients compile only with `--features backends`; the default binary refuses `GOLDEN_DATABASE_URL`, and
the Dockerfile fails the build if `cargo tree` finds a client in the default build. The shared half is a synced copy of
[golden-paths-shared/rust/](../../../golden-paths-shared/rust/README.md) in `shared/` (a workspace member). Scaffold:
`scripts/new-service.sh rust/actix <your-service>`.
