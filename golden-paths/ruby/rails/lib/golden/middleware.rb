# GENERATED from golden-paths-shared/ruby/lib/golden/middleware.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C4 + C5 as a Rack middleware both frameworks mount: the request id (echoed or generated, on every response), one JSON
# access-log line per request, and the per-route metrics. It also writes the envelope for an error that escaped the
# framework's own handling (the last resort: each framework handles its errors first, in its idiom).
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
module Golden
  class Middleware
    def initialize(app)
      @app = app
    end

    def call(env)
      runtime = Golden.runtime
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      rid = Golden.request_id(env["HTTP_X_REQUEST_ID"])
      env[REQUEST_ID_ENV] = rid
      status, headers, body = respond(env, runtime, rid)
      headers["x-request-id"] = rid # Rack 3: header names are lower case
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      route = Golden.template(route_of(env))
      runtime.metrics.observe(route, status, elapsed)
      name_span(env["REQUEST_METHOD"], route)
      runtime.log.call(Golden.access_line(env["REQUEST_METHOD"], env["PATH_INFO"], status, rid, elapsed))
      [status, headers, body]
    end

    private

    def respond(env, runtime, rid)
      @app.call(env)
    rescue StandardError => e
      runtime.log.call(Golden.error_line(rid, e.message)) # the detail goes to the log, never to the client
      error = e.is_a?(ApiError) ? e : ApiError.internal
      [error.status, { "content-type" => "application/json" }, [Golden.envelope(error, rid).to_json]]
    end

    # C11: the tracing middleware (outside this one in both stacks) owns the server span; name it by the route template,
    # as every ecosystem does (Rails's own renaming did not reach an API-only app's Rack span).
    def name_span(method, route)
      return if route.empty? || !defined?(OpenTelemetry::Trace)

      span = OpenTelemetry::Trace.current_span
      return unless span.recording?

      span.name = "#{method} #{route}"
      span.set_attribute("http.route", route)
    end

    # The matched route as the framework recorded it ("" when none matched): Sinatra writes "GET /items/:id"; Rails 8
    # keeps the route object (its pattern string is computed only on request.route_uri_pattern).
    def route_of(env)
      return env["sinatra.route"] if env["sinatra.route"]

      rails_route = env["action_dispatch.route"]
      rails_route.respond_to?(:path) ? rails_route.path.spec.to_s : ""
    end
  end
end
