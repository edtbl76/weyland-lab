# frozen_string_literal: true

# C6 + C7 + C11 at boot: the runtime from the env (an invalid env stops the process here), then tracing when an
# OTLP endpoint is set (an initializer: where Rails wants OpenTelemetry configured). config/puma.rb opens the store
# once Puma has booted.
Golden.runtime = Golden::Runtime.from_env(ENV, GoldenRails::SERVICE_NAME)
Golden.tracing_from(ENV, GoldenRails::SERVICE_NAME, %w[OpenTelemetry::Instrumentation::Rack OpenTelemetry::Instrumentation::Rails])

# C2: the items endpoint reads its JSON body itself (Golden.json_body), so a malformed body is the contract's 422.
# Left on, Rails parses JSON bodies into params and raises on a malformed one inside its own parameter logging,
# before any controller code (or rescue_from) runs.
ActionDispatch::Request.parameter_parsers = ActionDispatch::Request.parameter_parsers.except(:json)
