# golden-paths-shared/ruby — the module every Ruby golden path shares (B266)

The SOURCE of the framework-neutral half of deep contract v2 for the two Ruby paths (Rails, Sinatra), synced into each
path holding a `.golden-shared` marker (ADR-0020), copies headed `# GENERATED ...`. Edit here, then run
`bash /home/edwardmangini/IdeaProjects/weyland/scripts/sync-golden-shared.sh`; the `repo-guards` CI step runs it with
`--check` and fails on a drifted or orphaned copy.

| File | What |
|---|---|
| `lib/golden.rb` | settings validated at boot (C6); `store_from_env`, which refuses a backend when the integration gems are missing |
| `lib/golden/store.rb` | `Item` and the in-memory store (C7) |
| `lib/golden/http.rb` | `ApiError` and the envelope (C3), the request id and access line (C4), the query/id rules and JSON body (C2), `template` |
| `lib/golden/middleware.rb` | the Rack middleware both frameworks mount: request id, access line, metrics (C5), the server span's name (C11) |
| `lib/golden/metrics.rb` | prometheus-client counters and histogram on a registry of the runtime's own |
| `lib/golden/runtime.rb` | the process's runtime: built from the env at boot, opened after Puma boots, closed after the drain (C8) |
| `lib/golden/tracing.rb` | OpenTelemetry over OTLP/HTTP when the endpoint is set, with the framework's instrumentation, flushed at exit for at most `TRACING_SHUTDOWN_SECONDS` (5 s), so a collector that never answers cannot hold up a stop |
| `lib/golden/backends.rb` | pg (migrates under `pg_advisory_xact_lock`), redis, rdkafka and aws-sdk-s3 adapters; the gems are the optional `integration` group |
| `config/puma.rb` | Puma single mode: open the store after boot, stop being ready when the graceful stop begins, close after the drain |
| `test/support/golden_contract.rb` | the harness: every v2 row through `Rack::MockRequest`, and Puma for real (start, refusals, drain, tracing) |
| `integration/items_backends_test.rb` | the adapters and the path's API against real backends (`rake test:integration`) |
| `smoke/v2_smoke.rb` | the v2 smoke each path's `.smoke` runs in its image; the standard library only |

Design: `docs/concepts/golden-path-capabilities.md`.
