# Golden path — R / plumber (B164; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal contract
# (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
# (docs/concepts/golden-path-capabilities.md), each row in plumber's idiom:
#
#   C1 routing      a programmatic router (pr$handle): GET /items?limit&offset, GET /items/<id>, POST /items  R/app.R
#   C2 validation   by hand over jsonlite (no validation library is idiomatic in R); a bad body, query, id or JSON is
#                   a 422 naming the field                                                                      R/http.R
#   C3 errors       a handler stops with a golden_api_error condition; plumber's error handler answers it, and
#                   anything else as a 500 whose detail goes to the log; its 404 (and the 405 it renders itself)
#                   become the envelope too                                                                     R/app.R
#   C4 middleware   plumber's hooks: X-Request-ID + one JSON access-log line                                    R/app.R
#   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds by the matched endpoint's
#                   template                                                                             R/metrics.R
#   C6 config       settings_from_env at startup: a bad value prints the reason and exits 1            R/settings.R
#   C7 DI           the runtime environment the router is built with: its store, settings and metrics      R/runtime.R
#   C8 lifecycle    the store opens before serving; run.sh turns SIGTERM into a stop file that R's own service loop
#                   checks between requests, so the request in flight finishes, then the store closes      R/server.R
#   C9 tests        testthat in-process through pr$call (the router httpuv calls), and run.sh for real        tests/
#   C10 OpenAPI     plumber's own document, GET /openapi.json
#   C11 tracing     OpenTelemetry (otel + otelsdk) over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set   R/tracing.R
#
# This file is the loader (and the lane's root marker): it sources R/*.R. R/pgstore.R (the integration tier, RPostgres)
# is sourced only when a database is configured. Scaffold FROM it: scripts/new-service.sh r/plumber <your-service>.
GOLDEN_DIR <- getwd()   # source("plumber.R", chdir = TRUE) makes this the path's directory
for (f in sort(list.files(file.path(GOLDEN_DIR, "R"), pattern = "\\.R$", full.names = TRUE))) {
  if (basename(f) != "pgstore.R") source(f)
}
