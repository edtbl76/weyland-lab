# golden-paths-shared/elixir — the module the Elixir golden paths share (B267)

The SOURCE of the framework-neutral half of deep contract v2 for Phoenix and Plug, synced into each path holding a
`.golden-shared` marker (ADR-0020), copies headed `# GENERATED ...`. Edit here, then run
`bash /home/edwardmangini/IdeaProjects/weyland/scripts/sync-golden-shared.sh`; the `repo-guards` CI step runs it with
`--check` and fails on a drifted or orphaned copy. (Cowboy is Erlang, with its own modules.)

| File | What |
|---|---|
| `lib/golden/settings.ex`, `stores.ex` | settings validated at boot (C6); the store the env asks for, refused when the integration packages are missing (C7) |
| `lib/golden/item.ex`, `item_store.ex`, `in_memory_store.ex` | the item, the store behaviour (a `{module, ref}` pair) and the in-memory store |
| `lib/golden/api_error.ex`, `http.ex` | the envelope (C3), request id and access line (C4), query/id rules and a changeset's errors as fields (C2) |
| `lib/golden/request_plug.ex` | the first plug: request id, access line, metrics by route template (C5), the server span (C11) |
| `lib/golden/json_body.ex` | decodes the body (a malformed one is a 422, not Plug.Parsers' 400) and fetches the query string |
| `lib/golden/metrics.ex` | Telemetry.Metrics rendered by TelemetryMetricsPrometheus.Core, one reporter per runtime |
| `lib/golden/runtime.ex` | the runtime the routes read, and `Golden.Runtime.Server`: first child, opens the store, closes it last (C8) |
| `lib/golden/tracing.ex` | the server span; the exporter is configured in each path's `config/runtime.exs` |
| `lib/golden/v2_smoke.ex` | the image's v2 smoke: `bin/<app> eval 'Golden.V2Smoke.main([...])'` |
| `backends/golden/backends.ex` | Postgrex (advisory-lock migration), Redix, brod and ExAws stores; compiled only in `MIX_ENV=integration` |
| `test/support/golden_contract.ex` | the harness: every v2 row in-process, and `mix run` for real (start, refusals, drain, tracing) |
| `integration/` | the adapters against real backends (`MIX_ENV=integration mix test`) |

Design: `docs/concepts/golden-path-capabilities.md`.
