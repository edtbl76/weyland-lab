defmodule GoldenPlug.MixProject do
  use Mix.Project

  # Golden path — Elixir / Plug (B160). The lean sibling of the Phoenix flagship: Plug.Router on
  # Bandit, no framework ceremony. Contract: /health /ready /metrics /hello.
  def project do
    [
      app: :golden_plug,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      test_paths: test_paths(Mix.env()),
      # B266/B267: `mix test --cover` measures for the coverage ratchet (scripts/coverage-ratchet.sh), which is the gate:
      # no fixed threshold here (the default 90% would fail the run), and the shared test harness is not the service.
      test_coverage: [
        summary: [threshold: 0],
        ignore_modules: [Golden.BrokenStore, Golden.ContractHelpers, Golden.ContractTests, Golden.ProcessTests,
                         Golden.BackendSettings, Golden.ApiPostgresTests, Golden.V2Smoke]
      ],
      deps: deps()
    ]
  end

  # B267: test/support holds the shared contract harness; backends/ (the real-backend adapters) compiles ONLY under
  # MIX_ENV=integration, with its clients, so neither the unit lane nor a release ever loads them.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(:integration), do: ["lib", "test/support", "backends"]
  defp elixirc_paths(_), do: ["lib"]

  defp test_paths(:integration), do: ["integration"]
  defp test_paths(_), do: ["test"]

  def application do
    [
      extra_applications: [:logger],
      mod: {GoldenPlug.Application, []}
    ]
  end

  defp deps do
    [
      {:plug, "1.20.3"},
      {:bandit, "1.14.1"},
      {:jason, "~> 1.4"},
      {:telemetry_metrics, "~> 1.0"},
      # B267 deep contract v2 (owner-approved 2026-12-01): validation, metrics, tracing.
      {:ecto, "3.14.3"},
      {:telemetry_metrics_prometheus_core, "1.2.1"},
      {:opentelemetry_api, "1.5.0"},
      {:opentelemetry, "1.7.0"},
      {:opentelemetry_exporter, "1.11.0"},
      # The integration tier's clients: compiled ONLY under MIX_ENV=integration, never in a release.
      {:postgrex, "0.22.4", only: :integration},
      {:redix, "1.10.0", only: :integration},
      {:brod, "4.7.0", only: :integration},
      {:ex_aws, "2.7.0", only: :integration},
      {:ex_aws_s3, "2.5.9", only: :integration},
      {:hackney, "4.12.1", only: :integration},
      {:sweet_xml, "0.7.5", only: :integration},
      # Transitive pins (B267): the newest release of each is under 14 days old, so the lab's age rule holds them back.
      {:db_connection, "2.10.2", only: :integration, override: true},
      {:h2, "0.18.0", only: :integration, override: true},
      {:quic, "3.1.0", only: :integration, override: true},
      {:webtransport, "0.5.11", only: :integration, override: true},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:junit_formatter, "3.4.0", only: [:test, :integration]}
    ]
  end
end
