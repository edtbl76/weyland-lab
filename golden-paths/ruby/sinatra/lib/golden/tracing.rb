# GENERATED from golden-paths-shared/ruby/lib/golden/tracing.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C11: OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; nothing otherwise. OpenTelemetry Ruby is
# process-global: configure once, at boot, with the framework's instrumentation (Rack plus Rails or Sinatra), whose
# server span is named by the route.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
module Golden
  # The longest the stop may spend flushing spans. Without a limit the SDK's shutdown joins its export thread with no
  # timeout, and that thread's own export allows itself 30 s: a collector that never answers held a SIGTERM'd service
  # past a 30 s grace period (B273 follow-on, 2026-12-21).
  TRACING_SHUTDOWN_SECONDS = 5

  def self.tracing_from(env, service, instrumentation)
    endpoint = env.fetch("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip
    return nil if endpoint.empty?

    require "opentelemetry/sdk"
    require "opentelemetry/exporter/otlp"
    # `c.use` only installs an instrumentation whose gem is loaded: OpenTelemetry::Instrumentation::Sinatra lives in
    # opentelemetry/instrumentation/sinatra (unrequired, it logs "not found" and traces nothing)
    instrumentation.each { |name| require "opentelemetry/instrumentation/#{name.split('::').last.downcase}" }
    exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(endpoint: "#{endpoint.chomp('/')}/v1/traces")
    OpenTelemetry::SDK.configure do |c|
      c.service_name = service
      c.add_span_processor(OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter))
      instrumentation.each { |name| c.use(name) }
    end
    # the batch processor exports on a timer: flush on exit, or a stop right after a request loses its span
    at_exit { OpenTelemetry.tracer_provider.shutdown(timeout: TRACING_SHUTDOWN_SECONDS) }
    OpenTelemetry.tracer_provider
  end
end
