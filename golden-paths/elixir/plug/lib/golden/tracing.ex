# GENERATED from golden-paths-shared/elixir/lib/golden/tracing.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C11: OpenTelemetry. Each path's config/runtime.exs turns the exporter on (OTLP/HTTP, batch) only when
# OTEL_EXPORTER_OTLP_ENDPOINT is set, and names the service there (the SDK reads its resource as :opentelemetry starts,
# before the path's application); otherwise `traces_exporter: :none`. The server span is started and named by
# Golden.RequestPlug (no instrumentation package: the route template names it). The :opentelemetry application stops
# after the path's own application, and its batch processor exports what is left as it stops. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Tracing do
  @moduledoc false
  require OpenTelemetry.Tracer, as: Tracer

  def start_server_span(conn) do
    :otel_propagator_text_map.extract(conn.req_headers)
    Tracer.start_span(conn.method, %{kind: :server})
  end

  def end_server_span(span, method, route, status) do
    OpenTelemetry.Span.update_name(span, "#{method} #{route}")

    OpenTelemetry.Span.set_attributes(span, %{
      "http.request.method" => method,
      "http.route" => route,
      "http.response.status_code" => status
    })

    if status >= 500, do: OpenTelemetry.Span.set_status(span, OpenTelemetry.status(:error, ""))
    OpenTelemetry.Span.end_span(span)
  end
end
