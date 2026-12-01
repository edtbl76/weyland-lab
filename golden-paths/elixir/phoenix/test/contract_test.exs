defmodule GoldenPhoenix.ContractTest do
  # Deep contract v2 (B267): every row through the REAL endpoint, in-process (the shared harness).
  use Golden.ContractTests, app: GoldenPhoenixWeb.Endpoint, service: "golden-elixir-phoenix"
end

defmodule GoldenPhoenix.ProcessTest do
  # Deep contract v2 (B267): the service for real (`mix run`): start/stop, refusals, the drain, an exported span.
  use Golden.ProcessTests, service: "golden-elixir-phoenix"
end
