# Golden path — Ruby / Rails 8 (API only)

Blessed paved-road Rails 8 (API only) service on Puma. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B266.

```
bundle exec rake test                             # the contract (every v2 row), in-process and under Puma for real
bundle exec rake test:selfcheck                   # the deliberate failure (proves the lane propagates)
BUNDLE_WITH=integration bundle exec rake test:integration   # against real backends (the integration-ruby CI step)
bash scripts/run-lang-tests.sh ruby               # the CI lane runs this golden path
```

## Deep contract v2, in Rails 8 (API only)'s idiom

| Row | Here |
|---|---|
| C1 routing | `config/routes.rb`: `GET /items`, `GET /items/:id`, `POST /items`, a catch-all for the 404 |
| C2 validation | ActiveModel validations (`ItemForm`); the controller parses the JSON body itself (Rails's JSON parameter parser is off, or a malformed body raises before `rescue_from`) |
| C3 errors | `rescue_from` in `ApplicationController`: `Golden::ApiError` and any other error become the envelope |
| C5 metrics | by the matched route (`action_dispatch.route`) |
| C6 + C7 | an initializer builds `Golden.runtime` from the env (an empty `GOLDEN_GREETING` stops the process); the controllers use its store, settings and metrics |
| C11 tracing | OpenTelemetry Rails + Rack instrumentation (the Rack middleware inserted in `config/application.rb`), the span named by the shared middleware |
| C4 middleware | `Golden::Middleware` (Rack, shared): `X-Request-ID` + one JSON access-log line |
| C8 lifecycle | `config/puma.rb`: the store opens after boot (`/ready` 503 until then); on SIGTERM the service stops being ready, Puma drains, then the store closes |
| C9 tests | `Rack::MockRequest` through the shared harness, and Puma for real |
| C10 OpenAPI | skipped: no native document |

**Image:** Puma with the gems minus the optional `integration` group (pg, redis, rdkafka, aws-sdk-s3); a configured
`GOLDEN_DATABASE_URL` stops startup instead of falling back to memory, and the Dockerfile fails if a client gem is
installed. `.smoke`: `ruby smoke/v2_smoke.rb bundle exec puma -C config/puma.rb config.ru`. The shared half is a synced
copy of [golden-paths-shared/ruby/](../../../golden-paths-shared/ruby/README.md). Scaffold:
`scripts/new-service.sh ruby/rails <your-service>`.
