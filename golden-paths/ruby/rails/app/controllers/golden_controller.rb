# frozen_string_literal: true

# Golden path — Ruby / Rails 8 (B160; deep contract v2, B266): the minimal contract's routes and the catch-all.
#
#   C1 routing      config/routes.rb: GET /items?limit&offset, GET /items/:id, POST /items
#   C2 validation   ActiveModel validations (ItemForm): a bad body, query, id or JSON is a 422 naming the field
#   C3 errors       rescue_from (ApplicationController): one envelope; the catch-all route is the 404
#   C4 middleware   Golden::Middleware (Rack, first in the stack): X-Request-ID + one JSON access-log line
#   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the route's URI pattern
#   C6 config       Golden.settings_from in an initializer: an empty GOLDEN_GREETING stops startup
#   C7 DI           Golden.runtime: the store, settings, metrics and log the controllers use
#   C8 lifecycle    config/puma.rb: the store opens after boot, SIGTERM drains, then the store closes
#   C9 tests        Rack::MockRequest through the shared harness, and Puma for real
#   C10 OpenAPI     skipped: Rails produces no native document
#   C11 tracing     OpenTelemetry's Rails + Rack instrumentation over OTLP/HTTP, when the endpoint is set
#
# Scaffold FROM it: scripts/new-service.sh ruby/rails <your-service>.
class GoldenController < ApplicationController
  SERVICE_NAME = GoldenRails::SERVICE_NAME

  def health
    render json: { status: "ok" }
  end

  def ready
    raise Golden::ApiError.not_ready unless runtime.ready?

    render json: { status: "ready" }
  end

  def hello
    runtime.metrics.hello.increment
    render json: { service: SERVICE_NAME, message: runtime.settings.greeting }
  end

  def metrics
    render plain: runtime.metrics.render, content_type: "text/plain; version=0.0.4"
  end

  def not_found
    request.env.delete("action_dispatch.route") # an unknown route counts as "unmatched", not "/*path"
    raise Golden::ApiError.not_found("no route for #{request.request_method} #{request.path}")
  end

  def boom
    raise "secret detail"
  end

  def slow
    gate = ENV.fetch("GOLDEN_SLOW_GATE")
    File.write(File.join(gate, "entered"), "")
    sleep 0.05 until File.exist?(File.join(gate, "release"))
    render json: { done: true }
  end
end
