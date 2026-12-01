import Config

# The test build does not serve unless GOLDEN_SERVE=1 (lib/golden_plug/application.ex).
if config_env() == :test, do: config(:golden_plug, serve: false)

# C11 (B267): OpenTelemetry exports over OTLP/HTTP (batch) only when OTEL_EXPORTER_OTLP_ENDPOINT is set; otherwise no
# exporter (the SDK would otherwise try localhost:4318 and log every failure). The service is named here because the
# SDK reads its resource as :opentelemetry starts, before this application does.
case System.get_env("OTEL_EXPORTER_OTLP_ENDPOINT", "") do
  "" ->
    config :opentelemetry, traces_exporter: :none

  endpoint ->
    config :opentelemetry,
      span_processor: :batch,
      traces_exporter: :otlp,
      resource: [service: [name: System.get_env("OTEL_SERVICE_NAME", "golden-elixir-plug")]]

    config :opentelemetry_exporter, otlp_protocol: :http_protobuf, otlp_endpoint: endpoint
end
