# GENERATED from golden-paths-shared/ruby/lib/golden/metrics.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C5 plus the minimal contract's hello counter, on a registry of the runtime's own (the tests build many runtimes).
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
require "prometheus/client"
require "prometheus/client/formats/text"

module Golden
  class Metrics
    attr_reader :registry, :hello

    def initialize
      @registry = Prometheus::Client::Registry.new
      @hello = @registry.counter(:golden_hello_requests_total, docstring: "Calls to the demo /hello endpoint")
      @requests = @registry.counter(:http_requests_total, docstring: "HTTP requests by route template and status",
                                                          labels: %i[route status])
      @latency = @registry.histogram(:http_request_duration_seconds,
                                     docstring: "HTTP request latency by route template", labels: %i[route])
    end

    # One request under its route template ("unmatched" when no route matched).
    def observe(route, status, seconds)
      route = "unmatched" if route.nil? || route.empty?
      @requests.increment(labels: { route: route, status: status.to_s })
      @latency.observe(seconds, labels: { route: route })
    end

    def render
      Prometheus::Client::Formats::Text.marshal(@registry)
    end
  end
end
