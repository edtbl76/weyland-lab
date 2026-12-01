defmodule GoldenPhoenixWeb.GoldenController do
  @moduledoc "The minimal contract: /health /ready /hello /metrics (and the tests' /boom and /slow)."
  use GoldenPhoenixWeb, :controller
  alias Golden.{ApiError, Runtime}

  action_fallback(GoldenPhoenixWeb.FallbackController)

  def health(conn, _params), do: json(conn, %{status: "ok"})

  def ready(conn, _params) do
    if Runtime.ready?(Runtime.current()), do: json(conn, %{status: "ready"}), else: {:error, ApiError.not_ready()}
  end

  def hello(conn, _params) do
    runtime = Runtime.current()
    Golden.Metrics.hello(runtime.metrics)
    json(conn, %{service: GoldenPhoenix.service(), message: runtime.settings.greeting})
  end

  def metrics(conn, _params) do
    conn
    |> put_resp_content_type("text/plain; version=0.0.4")
    |> send_resp(200, Golden.Metrics.render(Runtime.current().metrics))
  end

  def boom(conn, _params) do
    if test_routes?(), do: raise("secret detail"), else: no_route(conn)
  end

  def slow(conn, _params) do
    if test_routes?() do
      gate = System.fetch_env!("GOLDEN_SLOW_GATE")
      File.write!(Path.join(gate, "entered"), "")
      wait_for(Path.join(gate, "release"))
      json(conn, %{done: true})
    else
      no_route(conn)
    end
  end

  defp no_route(conn), do: {:error, ApiError.not_found("no route for #{conn.method} #{conn.request_path}")}
  defp test_routes?, do: System.get_env("GOLDEN_TEST_ROUTES") == "1"

  defp wait_for(file) do
    unless File.exists?(file), do: Process.sleep(50) && wait_for(file)
  end
end
