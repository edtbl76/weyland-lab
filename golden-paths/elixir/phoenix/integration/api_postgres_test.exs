defmodule GoldenPhoenix.ApiPostgresTest do
  # Deep contract v2, integration tier (B267): this path's API on Postgres (the shared tier is items_backends_test.exs).
  use Golden.ApiPostgresTests, app: GoldenPhoenixWeb.Endpoint
end
