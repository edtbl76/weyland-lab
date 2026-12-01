# Golden path — Ruby / Sinatra 4

Blessed paved-road Sinatra 4 service on Puma. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B266.

```
bundle exec rake test                             # the contract (every v2 row), in-process and under Puma for real
bundle exec rake test:selfcheck                   # the deliberate failure (proves the lane propagates)
BUNDLE_WITH=integration bundle exec rake test:integration   # against real backends (the integration-ruby CI step)
bash scripts/run-lang-tests.sh ruby               # the CI lane runs this golden path
```

## Deep contract v2, in Sinatra 4's idiom

| Row | Here |
|---|---|
| C1 routing | `get "/items"`, `get "/items/:id"`, `post "/items"` |
| C2 validation | a dry-validation contract (`ItemContract`): a bad body, query, id or JSON is a 422 naming the field |
| C3 errors | `error Golden::ApiError`, `error` (anything else: the detail logged) and `not_found`, each writing the envelope |
| C5 metrics | by `env["sinatra.route"]` |
| C6 + C7 | config.ru builds `Golden.runtime` from the env (an empty `GOLDEN_GREETING` stops the process); the routes use its store, settings and metrics |
| C11 tracing | OpenTelemetry Sinatra + Rack instrumentation, the span named by the shared middleware |
| C4 middleware | `Golden::Middleware` (Rack, shared): `X-Request-ID` + one JSON access-log line |
| C8 lifecycle | `config/puma.rb`: the store opens after boot (`/ready` 503 until then); on SIGTERM the service stops being ready, Puma drains, then the store closes |
| C9 tests | `Rack::MockRequest` through the shared harness, and Puma for real |
| C10 OpenAPI | skipped: no native document |

**Image:** Puma with the gems minus the optional `integration` group (pg, redis, rdkafka, aws-sdk-s3); a configured
`GOLDEN_DATABASE_URL` stops startup instead of falling back to memory, and the Dockerfile fails if a client gem is
installed. `.smoke`: `ruby smoke/v2_smoke.rb bundle exec puma -C config/puma.rb config.ru`. The shared half is a synced
copy of [golden-paths-shared/ruby/](../../../golden-paths-shared/ruby/README.md). Scaffold:
`scripts/new-service.sh ruby/sinatra <your-service>`.
