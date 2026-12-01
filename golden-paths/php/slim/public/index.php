<?php
// The FrankenPHP worker (B266): booted once, then it serves request after request in the same process, so the store,
// the metrics and the tracer live as long as the worker. C6 + C8:
//   boot     settings and the store from the env (a bad value: log the reason, exit 1; FrankenPHP retries, then exits 1),
//            the tracer, then the store opens; the worker serves only after that, so /ready is never 200 before it.
//   serve    frankenphp_handle_request() hands each request to Slim.
//   stop     on SIGTERM Caddy stops accepting and drains in-flight requests (grace_period, Caddyfile); the loop then
//            returns false, and the store closes and the tracer flushes, AFTER the drain.
declare(strict_types=1);

use Golden\App;
use Golden\Runtime;
use Golden\Tracing;

require __DIR__ . '/../vendor/autoload.php';

ignore_user_abort(true);
$env = getenv();
try {
    $runtime = Runtime::fromEnv($env);
    Tracing::init(App::SERVICE_NAME, $env);
    $runtime->open();
} catch (\Throwable $e) {
    Runtime::stderr(json_encode(['event' => 'startup_refused', 'error' => $e->getMessage()], JSON_UNESCAPED_SLASHES));
    exit(1);
}
$runtime->log(json_encode(['event' => 'started', 'service' => App::SERVICE_NAME], JSON_UNESCAPED_SLASHES));
$app = App::create($runtime, testRoutes: ($env['GOLDEN_TEST_ROUTES'] ?? '') === '1');

$handle = static function () use ($app): void {
    $app->run();
};
while (frankenphp_handle_request($handle)) {
    gc_collect_cycles();
}

$runtime->draining();
$runtime->close();
$runtime->log(json_encode(['event' => 'store_closed'], JSON_UNESCAPED_SLASHES));
Tracing::shutdown();
