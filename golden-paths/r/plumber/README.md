# Golden path — R / plumber

Blessed paved-road plumber service. **Runnable · ephemeral · extendable.** Meets the golden-path contract
([docs/design/golden-paths.md](../../../docs/design/golden-paths.md): `/health` `/ready` `/metrics` `/hello`) and deep
contract v2 ([docs/concepts/golden-path-capabilities.md](../../../docs/concepts/golden-path-capabilities.md)), B268.

```
Rscript -e 'testthat::test_dir("tests")'                  # in-process (test-contract.R) and run.sh for real (test-process.R)
GOLDEN_SELFCHECK=1 Rscript -e 'testthat::test_dir("tests")'   # the deliberate failure (proves the lane propagates)
Rscript integration/items_backends.R                     # Postgres (the integration-r CI step; needs RPostgres + DBI)
sh run.sh                                                # serve on $PORT (default 8080); SIGTERM drains and stops
```

## Deep contract v2, in plumber's idiom

`plumber.R` loads `R/*.R`; the router is built programmatically (`build_router`), and `golden_call` wraps it for every
request, the function httpuv calls and the tests call.

| Row | Here |
|---|---|
| C1 routing | `pr$handle`: `GET /items`, `GET /items/<id>`, `POST /items` (`R/app.R`) |
| C2 validation | by hand over jsonlite (no validation library is idiomatic); a bad body, query, id or JSON is a 422 naming the field. `POST /items` takes no parser, so malformed JSON reaches the validation instead of plumber's parser (a 500) |
| C3 errors | a handler stops with a `golden_api_error` condition; plumber's error handler answers it, and anything else as a 500 whose detail goes to the log; its 404 handler and the 405 plumber renders itself become the envelope too |
| C4 middleware | `golden_call`: `X-Request-ID` + one JSON access-log line. A wrapper, not plumber's hooks: a handler that returns the response object skips plumber's serialize step and the hooks around it |
| C5 metrics | Prometheus text written by hand (`R/metrics.R`), by the matched endpoint's template (`/items/{id}`) |
| C6 config | `settings_from_env` at startup: a bad value prints the reason and exits 1 |
| C7 DI | the runtime environment the router is built with: its store, settings and metrics |
| C8 lifecycle | the store opens before serving; `run.sh` (the image's CMD) turns SIGTERM into a stop file that R's own service loop checks between requests, so the request in flight finishes, then the store closes (`R/server.R`) |
| C9 tests | testthat in-process through `golden_call`, and `run.sh` for real |
| C10 OpenAPI | plumber's own document, `GET /openapi.json` |
| C11 tracing | OpenTelemetry (otel + otelsdk) over OTLP/HTTP when `OTEL_EXPORTER_OTLP_ENDPOINT` is set: one server span per request, named by the route |

**Why run.sh.** R's runtime cannot drain on a signal: SIGTERM ends the process, and SIGINT interrupts whatever R code
is running, so the request in flight is cut off (probed: a 500, or a dropped connection). R is single-threaded, so a
stop file checked between `httpuv::service()` calls always lets the request in flight finish first.

**Dependencies:** R 4.6.2 (`rocker/r-ver:4.6.2`) and every package from one dated Posit Package Manager snapshot
(2026-11-15), so the whole tree is fixed and each version is at least 14 days old; rocker's own repo setting is
`latest`. The integration tier's client (RPostgres 1.4.10 + DBI 1.3.0) never reaches the image: the Dockerfile fails if
it is there, and a configured `GOLDEN_DATABASE_URL` stops startup instead of falling back to memory. The long tail's
integration tier is Postgres only, by design.

**Coverage:** covr (3.6.5) over `R/` in the test lane, ratcheted; `R/pgstore.R` is `# nocov` (the integration tier
measures it). **Lint:** lintr with `.lintr` (120 columns, as the repo; the object-usage linter off, since lintr checks
each file alone and a multi-file non-package layout reads as undefined functions).

**Image:** `rocker/r-ver:4.6.2`, rootless (uid 10001), with `libprotobuf32t64` for otelsdk. `.smoke`:
`sh smoke/v2_smoke.sh sh run.sh` (the long tail's shared POSIX-sh smoke, a synced copy of
[golden-paths-shared/longtail/](../../../golden-paths-shared/longtail/)). Scaffold: `scripts/new-service.sh r/plumber
<your-service>`.
