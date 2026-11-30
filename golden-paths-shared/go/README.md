# golden-paths-shared/go — the module every Go golden path shares (B264)

The SOURCE of the framework-neutral half of deep contract v2 for the four Go paths (net/http, Gin, Echo, Fiber): one
Go module, `weyland.lab/golden/shared`, synced into each path holding a `.golden-shared` marker as `shared/`, each
copy headed `// GENERATED ...` (ADR-0020). A path requires the module and replaces it with its copy
(`replace weyland.lab/golden/shared => ./shared`), so its own `go.sum` covers the module's dependencies and the copy
needs none. Edit here, then run `bash /home/edwardmangini/IdeaProjects/weyland/scripts/sync-golden-shared.sh`; the
`repo-guards` CI step runs it with `--check` and fails on a drifted or orphaned copy.

| File (`shared/`) | What |
|---|---|
| `store.go` | the `Item`, the `ItemStore` interface and its in-memory default (C7); `Settings` (C6, `GOLDEN_GREETING` validated at startup) |
| `http.go` | the error envelope (C3), the request id and access-log line (C4), the per-route metrics on a registry of the app's own (C5), the query/id/body rules (C2), `Template` (`/items/:id` -> `/items/{id}`), `DecodeItem` (C2 by hand, for net/http) |
| `tracing.go` | the OTLP/HTTP tracer provider when `OTEL_EXPORTER_OTLP_ENDPOINT` is set, and the server span (C11) |
| `serve.go` | C8 for the net/http-compatible paths: open the store after listening, flip `/ready`, drain on SIGTERM, then close the store (Fiber has its own) |
| `backends.go` / `backends_off.go` | the pgx, go-redis, franz-go and minio-go adapters, composed from the env, **only with `-tags backends`**; the default build refuses `GOLDEN_DATABASE_URL` and names the tag |
| `backends_test.go` | the adapters against real backends; the `integration-go` CI step runs it |
| `bind/` | the validator/v10 body and its 422 mapping, for Gin, Echo and Fiber (net/http never imports it, so its binary stays stdlib-only) |
| `contract/` | the test harness: every v2 row as one test against any framework (`Run`), the process-level start/stop and startup refusals (`RunMain`), and the API-on-Postgres integration test (`RunPostgres`, tagged) |
| `v2smoke/` | the v2 smoke each path's `.smoke` runs in its image; stdlib only |

The clients never reach an image: the default build cannot compile them, and each Dockerfile fails if `go version -m`
finds one in the binary (proven to fire). A service that uses a backend builds with `-tags backends`. Design:
`docs/concepts/golden-path-capabilities.md`.
