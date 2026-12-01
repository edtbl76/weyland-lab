# frozen_string_literal: true

# C6 + C7 + C11 at boot: the runtime from the env (an invalid env stops the process here), then tracing when an
# OTLP endpoint is set. config/puma.rb opens the store once Puma has booted.
require_relative "app"

Golden.runtime = Golden::Runtime.from_env(ENV, GoldenApp::SERVICE_NAME)
Golden.tracing_from(ENV, GoldenApp::SERVICE_NAME, %w[OpenTelemetry::Instrumentation::Rack OpenTelemetry::Instrumentation::Sinatra])
run GoldenApp
