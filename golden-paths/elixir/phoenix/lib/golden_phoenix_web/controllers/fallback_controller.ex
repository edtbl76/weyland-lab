defmodule GoldenPhoenixWeb.FallbackController do
  @moduledoc "C3 (B267): an action's {:error, %Golden.ApiError{}} as the one envelope."
  use GoldenPhoenixWeb, :controller

  def call(conn, {:error, %Golden.ApiError{} = error}), do: Golden.RequestPlug.send_error(conn, error)
end
