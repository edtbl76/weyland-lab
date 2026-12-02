# Golden path — Julia / Oxygen.jl (B160-style; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal
# contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello on :8080. Deep contract v2
# (docs/concepts/golden-path-capabilities.md), each row in Oxygen's idiom:
#
#   C1 routing      Oxygen's @get/@post: GET /items?limit&offset, GET /items/{id}, POST /items         (app.jl)
#   C2 validation   by hand over JSON3 (Julia has no validation library in common use); a bad body, query, id or
#                   JSON is a 422 naming the field                                                      (app.jl, http.jl)
#   C3 errors       a route throws an ApiError; one middleware answers it, and anything else as a 500 whose
#                   detail goes to the log (catch_errors=false, so every exception reaches it)           (app.jl)
#   C4 middleware   that middleware: X-Request-ID + one JSON access-log line
#   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the template the router
#                   matched (req.context[:route])                                                       (metrics.jl)
#   C6 config       settings_from_env at startup: a bad value prints the reason and exits 1             (settings.jl)
#   C7 DI           the installed Runtime: its store, settings and metrics (no native DI)                (runtime.jl)
#   C8 lifecycle    the store opens before serving; SIGUSR2 (the image's STOPSIGNAL): not ready, a graceful close
#                   that waits for in-flight requests, then the store closes                              (server.jl)
#   C9 tests        in-process through Oxygen.internalrequest, and main.jl for real                    (test/runtests.jl)
#   C10 OpenAPI     Oxygen's own document, GET /openapi.json
#   C11 tracing     skipped: no maintained OpenTelemetry SDK for Julia (owner, 2026-12-01)
#
# Postgres (the integration tier) is the GoldenPgStoreExt package extension: LibPQ is a weak dependency, so the image
# never installs it. Scaffold FROM it: scripts/new-service.sh julia/oxygen <your-service>.
module OxygenGolden

using Oxygen
using HTTP
using JSON3

const SERVICE_NAME = "golden-julia-oxygen"

# The advisory-lock key the Postgres store's migration holds; the same constant in every ecosystem ("golden").
const MIGRATION_LOCK = 0x676F6C64656E

include("settings.jl")
include("store.jl")
include("stores.jl")
include("http.jl")
include("metrics.jl")
include("runtime.jl")
include("app.jl")
include("server.jl")

end # module
