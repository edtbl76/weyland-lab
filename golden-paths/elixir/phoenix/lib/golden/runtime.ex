# GENERATED from golden-paths-shared/elixir/lib/golden/runtime.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# The process's runtime: the settings, the store, the metrics reporter, readiness and the log. The routes read the
# installed one (a persistent term); the tests install their own. Golden.Runtime.Server builds it from the env when the
# application starts and closes it when the application stops. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Runtime do
  @moduledoc false
  defstruct [:settings, :store, :metrics, :log, :ready]

  def new(settings, store, log) do
    %__MODULE__{settings: settings, store: store, metrics: Golden.Metrics.start(), log: log, ready: :atomics.new(1, [])}
  end

  @doc "C6 + C7 from the env: refuses a bad configuration before anything serves."
  def from_env(env), do: new(Golden.Settings.from_env(env), Golden.Stores.from_env(env), &stdout/1)

  def stdout(line), do: IO.puts(line)

  def install(runtime), do: :persistent_term.put(__MODULE__, runtime)
  def current, do: :persistent_term.get(__MODULE__)

  def log(runtime, line), do: runtime.log.(line)
  def ready?(runtime), do: :atomics.get(runtime.ready, 1) == 1

  @doc "C8: the store opens, then the service is ready."
  def open(runtime) do
    Golden.ItemStore.open(runtime.store)
    :atomics.put(runtime.ready, 1, 1)
  end

  @doc "C8: the graceful stop has begun; the service is no longer ready."
  def draining(runtime), do: :atomics.put(runtime.ready, 1, 0)

  def close(runtime) do
    draining(runtime)
    Golden.ItemStore.close(runtime.store)
  end
end

defmodule Golden.Runtime.Server do
  @moduledoc """
  C6 + C8 in the supervision tree: the FIRST child, so the store is open before the web server (the next child)
  accepts a request, and the LAST to stop, so the store closes only after the web server has drained.
  """
  use GenServer

  def start_link(service), do: GenServer.start_link(__MODULE__, service, name: __MODULE__)

  @impl true
  def init(service) do
    Process.flag(:trap_exit, true)

    try do
      runtime = Golden.Runtime.from_env(System.get_env())
      Golden.Runtime.open(runtime)
      Golden.Runtime.install(runtime)
      Golden.Runtime.log(runtime, Jason.encode!(%{event: "started", service: service}))
      {:ok, runtime}
    rescue
      e ->
        IO.puts(Jason.encode!(%{event: "startup_refused", error: Exception.message(e)}))
        {:stop, {:shutdown, :startup_refused}}
    end
  end

  @doc "Application.prep_stop/1 calls this as the stop begins: no longer ready, while the web server drains."
  def draining, do: Golden.Runtime.draining(Golden.Runtime.current())

  @impl true
  def terminate(_reason, runtime) do
    Golden.Runtime.close(runtime)
    Golden.Runtime.log(runtime, Jason.encode!(%{event: "store_closed"}))
  end
end
