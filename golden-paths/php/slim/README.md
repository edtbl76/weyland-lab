# Golden path — PHP / Slim 4 on FrankenPHP

Blessed paved-road Slim 4 service, served by FrankenPHP in worker mode. **Runnable · ephemeral · extendable.** Meets
the golden-path contract ([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready`
`/metrics` `/hello`) and deep contract v2
([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B266.

```
composer install && vendor/bin/phpunit --exclude-group selfcheck   # the contract, in-process and under FrankenPHP for real
vendor/bin/phpunit --group selfcheck                               # the deliberate failure (proves the lane propagates)
vendor/bin/phpunit -c phpunit-integration.xml                      # real backends (the integration-php CI step)
frankenphp run --config Caddyfile                                  # serve on $PORT (default 8080)
bash scripts/run-lang-tests.sh php                                 # the CI lane runs this golden path
```

The process tests start `frankenphp`, so they need it on PATH (the test-php CI step runs in its image); without it
they fail, never skip.

## Why worker mode

Under `php -S` (or PHP-FPM) every request starts from nothing, so an in-memory store, the metrics and the tracer would
vanish between requests, and there is no startup to gate `/ready` on and no drain. FrankenPHP's worker boots the app
once (`public/index.php`) and then hands it request after request. The Caddyfile runs ONE worker: the default store
is in memory, and a second worker would hold a second, different store.

## Deep contract v2, in Slim's idiom

| Row | Here |
|---|---|
| C1 routing | `GET /items`, `GET /items/{id}`, `POST /items` (`src/App.php`) |
| C2 validation | respect/validation rules per field; a bad body, query, id or JSON is a 422 naming the field |
| C3 errors | Slim's error middleware with one handler (`ErrorRenderer`): every error leaves as the envelope |
| C4 middleware | `RequestMiddleware` (PSR-15): `X-Request-ID` + one JSON access-log line |
| C5 metrics | prometheus_client_php (in memory, alive as long as the worker), by the route pattern (`RouteHolder` carries it out of routing) |
| C6 config | `Settings::fromEnv` when the worker boots: a bad value logs `startup_refused`, and FrankenPHP exits 1 |
| C7 DI | PHP-DI through the Slim bridge: routes declare the `ItemStore`, `Settings` and `Metrics` they need |
| C8 lifecycle | the store opens before the worker serves; on SIGTERM Caddy stops accepting, FrankenPHP finishes in-flight requests, then the store closes |
| C9 tests | the app in-process (`tests/ContractTest.php`) and FrankenPHP for real (`tests/ProcessTest.php`) |
| C10 OpenAPI | skipped: Slim produces no native document |
| C11 tracing | OpenTelemetry SDK over OTLP/HTTP (Guzzle as the PSR-18 client) when the endpoint is set; the span is named by the route |

**Drain edge:** FrankenPHP waits for an in-flight request beyond Caddy's `grace_period`. A request that never finishes
holds the shutdown for about 30 s, after which the process exits 0 without closing the store (observed with a 3 s
grace). In Kubernetes the pod's termination grace (30 s by default) sends SIGKILL at about the same point.

**Image:** `dunglas/frankenphp`, rootless (uid 10001), `composer install --no-dev`. The integration clients (predis,
aws-sdk-php) are `require-dev` and the Postgres and Kafka clients are the `pdo_pgsql` and `rdkafka` extensions, which
only the integration-php step builds; the Dockerfile fails if a dev package reaches the image, and a configured
`GOLDEN_DATABASE_URL` stops startup instead of falling back to memory. `.smoke`:
`php smoke/v2_smoke.php frankenphp run --config Caddyfile`. Scaffold: `scripts/new-service.sh php/slim <your-service>`.
