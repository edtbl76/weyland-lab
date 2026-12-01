defmodule GoldenPhoenix do
  @moduledoc """
  Golden path — Elixir / Phoenix, API only (B160; deep contract v2, B267). Runnable, ephemeral, extendable. The minimal
  contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
  (docs/concepts/golden-path-capabilities.md), each row in Phoenix's idiom; the neutral half is lib/golden (synced):

    C1 routing      the router: GET /items?limit&offset, GET /items/:id, POST /items (ItemController)
    C2 validation   an Ecto embedded schema (GoldenPhoenix.ItemInput): a bad body, query, id or JSON is a 422
    C3 errors       actions return {:error, %Golden.ApiError{}} to the FallbackController; an exception or no route
                    reaches ErrorJSON (render_errors), which answers the envelope and logs a 500's detail
    C4 middleware   Golden.RequestPlug, first in the endpoint: X-Request-ID + one JSON access-log line per request
    C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the matched route
    C6 config       Golden.Settings at boot (Golden.Runtime.Server): an empty GOLDEN_GREETING stops startup
    C7 DI           the installed Golden.Runtime: its store, settings and metrics
    C8 lifecycle    GoldenPhoenix.Application: the store opens before the endpoint serves; SIGTERM drains, then it closes
    C9 tests        Plug.Test through the shared harness, and `mix run` for real
    C10 OpenAPI     skipped: Phoenix produces no native document
    C11 tracing     OpenTelemetry over OTLP/HTTP, when the endpoint is set (config/runtime.exs)

  Scaffold FROM it: scripts/new-service.sh elixir/phoenix <your-service>.
  """

  # The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
  def service, do: "golden-elixir-phoenix"
end
