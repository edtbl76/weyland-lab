defmodule GoldenPhoenix.Application do
  @moduledoc """
  C6 + C8 (B267). Golden.Runtime.Server starts FIRST: it validates the settings and opens the store (a bad value stops
  the application, so the release exits non-zero), then the endpoint serves. On SIGTERM the BEAM stops gracefully:
  prep_stop/1 marks the service not ready, the endpoint (Bandit) stops accepting and drains in-flight requests
  (shutdown_timeout, config/config.exs), and the runtime stops LAST, closing the store.
  """
  use Application
  alias Golden.Runtime.Server, as: RuntimeServer

  @impl true
  def start(_type, _args) do
    children = [
      {RuntimeServer, GoldenPhoenix.service()},
      GoldenPhoenixWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:golden_phoenix, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: GoldenPhoenix.PubSub},
      GoldenPhoenixWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: GoldenPhoenix.Supervisor)
  end

  @impl true
  def prep_stop(state) do
    RuntimeServer.draining()
    state
  end

  @impl true
  def config_change(changed, _new, removed) do
    GoldenPhoenixWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
