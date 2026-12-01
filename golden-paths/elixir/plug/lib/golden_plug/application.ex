defmodule GoldenPlug.Application do
  @moduledoc """
  C6 + C8 (B267). Golden.Runtime.Server starts FIRST: it validates the settings and opens the store (a bad value stops
  the application, so the release exits non-zero), then Bandit serves. On SIGTERM the BEAM stops gracefully:
  prep_stop/1 marks the service not ready, Bandit stops accepting and drains in-flight requests (shutdown_timeout),
  and the runtime stops LAST, closing the store.
  """
  use Application
  alias Golden.Runtime.Server, as: RuntimeServer

  @impl true
  def start(_type, _args) do
    port = String.to_integer(System.get_env("PORT", "8080"))

    bandit =
      {Bandit, plug: GoldenPlug.Router, scheme: :http, port: port, thousand_island_options: [shutdown_timeout: 20_000]}
    # The test build serves only when asked (GOLDEN_SERVE=1: the process tests); its in-process tests need no port.
    serve? = Application.get_env(:golden_plug, :serve, true) or System.get_env("GOLDEN_SERVE") == "1"
    children = [{RuntimeServer, GoldenPlug.Router.service()}] ++ if(serve?, do: [bandit], else: [])

    Supervisor.start_link(children, strategy: :one_for_one, name: GoldenPlug.Supervisor)
  end

  @impl true
  def prep_stop(state) do
    RuntimeServer.draining()
    state
  end
end
