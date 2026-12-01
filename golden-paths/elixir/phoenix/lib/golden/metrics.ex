# GENERATED from golden-paths-shared/elixir/lib/golden/metrics.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C5 plus the minimal contract's hello counter: Telemetry.Metrics definitions rendered by
# TelemetryMetricsPrometheus.Core. Each runtime gets its own reporter and its own event names (the reporter's name is
# part of them), so the tests' many runtimes never count each other's requests. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Metrics do
  @moduledoc false
  import Telemetry.Metrics

  @buckets [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0]

  @doc "Starts a reporter linked to the caller; returns its name."
  def start do
    name = :"golden_metrics_#{System.unique_integer([:positive])}"
    {:ok, _} = TelemetryMetricsPrometheus.Core.start_link(name: name, metrics: definitions(name))
    # The reporter attaches its handlers in a message to itself after start_link returns (observed: events fired
    # before that are lost); a synchronous call queues behind that message, so it returns once they are attached.
    :sys.get_state(name)
    name
  end

  defp definitions(name) do
    [
      counter("golden.hello.requests.total", event_name: [:golden, name, :hello], measurement: :count,
        description: "Calls to the demo /hello endpoint"),
      counter("http.requests.total", event_name: [:golden, name, :request], measurement: :duration,
        tags: [:route, :status], description: "HTTP requests by route template and status"),
      distribution("http.request.duration.seconds", event_name: [:golden, name, :request], measurement: :duration,
        tags: [:route], reporter_options: [buckets: @buckets], description: "HTTP request latency by route template")
    ]
  end

  def hello(name), do: :telemetry.execute([:golden, name, :hello], %{count: 1}, %{})

  @doc "One request under its route template (\"unmatched\" when no route matched)."
  def observe(name, route, status, seconds) do
    :telemetry.execute([:golden, name, :request], %{duration: seconds}, %{route: route, status: status})
  end

  def render(name), do: TelemetryMetricsPrometheus.Core.scrape(name)
end
