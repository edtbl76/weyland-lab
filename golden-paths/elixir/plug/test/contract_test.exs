defmodule GoldenPlug.ContractTest do
  # Deep contract v2 (B267): every row through the REAL router, in-process (the shared harness).
  use Golden.ContractTests, app: GoldenPlug.Router, service: "golden-elixir-plug"
end

defmodule GoldenPlug.ProcessTest do
  # Deep contract v2 (B267): the service for real (`mix run`): start/stop, refusals, the drain, an exported span.
  use Golden.ProcessTests, service: "golden-elixir-plug"
end
