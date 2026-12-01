# Golden path — Elixir / Phoenix (API only)

Blessed paved-road Phoenix (API only) service on Bandit, shipped as a release. **Runnable · ephemeral · extendable.** Meets the
golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready`
`/metrics` `/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B267.

```
mix test                                  # the contract in-process, and the service run for real (`mix run`)
mix test --only selfcheck                 # the deliberate failure (proves the lane propagates)
MIX_ENV=integration mix test              # real backends (the integration-beam CI step; needs cmake for brod's NIF)
bash scripts/run-lang-tests.sh elixir     # the CI lane runs this golden path
```

## Deep contract v2, in Phoenix (API only)'s idiom

| Row | Here |
|---|---|
| C1 routing | the router: `GET /items`, `GET /items/:id`, `POST /items` (`ItemController`) |
| C2 validation | an Ecto embedded schema and changeset (`GoldenPhoenix.ItemInput`) |
| C3 errors | actions return `{:error, %Golden.ApiError{}}` to the `FallbackController`; no route and exceptions reach `ErrorJSON` |
| C4 middleware | `Golden.RequestPlug`, first in the pipeline: `X-Request-ID` + one JSON access-log line |
| C5 metrics | Telemetry.Metrics + TelemetryMetricsPrometheus.Core, by the matched route |
| C6 config | `Golden.Settings` at boot: an empty `GOLDEN_GREETING` stops the application (the release exits 1) |
| C7 DI | the installed `Golden.Runtime`: its store, settings and metrics |
| C8 lifecycle | `Golden.Runtime.Server` is the first child (store open before Bandit serves) and the last to stop; `prep_stop/1` marks it not ready while Bandit drains (`shutdown_timeout` 20 s) |
| C9 tests | `Plug.Test` through the shared harness, and `mix run` for real |
| C10 OpenAPI | skipped: no native document |
| C11 tracing | OpenTelemetry over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set (`config/runtime.exs`) |

**Image:** a release on debian-slim, rootless. The integration clients (postgrex, redix, brod, ex_aws) are
`only: :integration` and the backends compile only there, so the release never carries them (the Dockerfile fails if
one is there); a configured `GOLDEN_DATABASE_URL` stops startup instead of falling back to memory. `.smoke`:
`bin/golden_phoenix eval 'Golden.V2Smoke.main([...])'`. The shared half is a synced copy of
[golden-paths-shared/elixir/](../../../golden-paths-shared/elixir/README.md). Scaffold:
`scripts/new-service.sh elixir/phoenix <your-service>`.
