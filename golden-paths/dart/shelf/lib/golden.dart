// Golden path — server-side Dart / shelf (B160; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal
// contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in shelf's idiom:
//
//   C1 routing      shelf_router: GET /items?limit&offset, GET /items/<id>, POST /items                  src/app.dart
//   C2 validation   by hand over dart:convert (no validation library is idiomatic); a bad body, query, id or JSON
//                   is a 422 naming the field                                                            src/http.dart
//   C3 errors       a handler throws an ApiError; the middleware answers it, and anything else as a 500 whose
//                   detail goes to the log; the router's not-found handler answers the envelope too        src/app.dart
//   C4 middleware   a shelf Middleware in the Pipeline: X-Request-ID + one JSON access-log line
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds by the template each route
//                   records in its response context                                                   src/metrics.dart
//   C6 config       settingsFromEnv at startup: a bad value prints the reason and exits 1             src/settings.dart
//   C7 DI           the Runtime the handler is built with: its store, settings and metrics            src/runtime.dart
//   C8 lifecycle    the store opens before serving; SIGTERM: not ready, the server stops accepting, the server waits
//                   until no connection is active, then the store closes                               src/server.dart
//   C9 tests        package:test in-process through buildHandler, and the compiled server for real         test/
//   C10 OpenAPI     skipped: shelf produces no native document
//   C11 tracing     OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set               src/tracing.dart
//
// Postgres (the integration tier) is integration/, a package of its own (this one + postgres) that registers its
// store: Dart has no optional dependencies, so the image's build carries no Postgres client at all.
// Scaffold FROM it: scripts/new-service.sh dart/shelf <your-service>.
library;

export 'src/app.dart';
export 'src/http.dart';
export 'src/metrics.dart';
export 'src/runtime.dart';
export 'src/server.dart';
export 'src/settings.dart';
export 'src/store.dart';
export 'src/stores.dart';
export 'src/tracing.dart';
