defmodule GoldenPlug.Router do
  @moduledoc """
  Golden path — Elixir / Plug (B160; deep contract v2, B267). Runnable, ephemeral, extendable. The minimal contract
  (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
  (docs/concepts/golden-path-capabilities.md), each row in Plug's idiom; the neutral half is lib/golden (synced):

    C1 routing      Plug.Router: GET /items?limit&offset, GET /items/:id, POST /items
    C2 validation   a schemaless Ecto changeset (GoldenPlug.ItemInput): a bad body, query, id or JSON is a 422
    C3 errors       an ApiError from a route is answered as the envelope (Golden.RequestPlug.answer/2); anything else
                    reaches Plug.ErrorHandler, which logs the detail and answers a 500 envelope
    C4 middleware   Golden.RequestPlug: X-Request-ID + one JSON access-log line per request
    C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the matched route
    C6 config       Golden.Settings at boot (Golden.Runtime.Server): an empty GOLDEN_GREETING stops startup
    C7 DI           the installed Golden.Runtime: its store, settings and metrics
    C8 lifecycle    GoldenPlug.Application: the store opens before Bandit serves; SIGTERM drains, then it closes
    C9 tests        Plug.Test through the shared harness, and `mix run` for real
    C10 OpenAPI     skipped: Plug produces no native document
    C11 tracing     OpenTelemetry over OTLP/HTTP, when the endpoint is set (config/runtime.exs)

  Scaffold FROM it: scripts/new-service.sh elixir/plug <your-service>.
  """
  use Plug.Router
  use Plug.ErrorHandler
  import Golden.RequestPlug, only: [answer: 2, send_json: 3]
  alias Golden.{ApiError, Http, ItemStore, Runtime}

  # The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
  @service "golden-elixir-plug"
  def service, do: @service

  plug(Golden.RequestPlug)
  plug(:match)
  plug(Golden.JsonBody)
  plug(:dispatch)

  get "/health" do
    send_json(conn, 200, %{status: "ok"})
  end

  get "/ready" do
    answer(conn, fn ->
      unless Runtime.ready?(Runtime.current()), do: raise(ApiError.not_ready())
      send_json(conn, 200, %{status: "ready"})
    end)
  end

  get "/hello" do
    runtime = Runtime.current()
    Golden.Metrics.hello(runtime.metrics)
    send_json(conn, 200, %{service: @service, message: runtime.settings.greeting})
  end

  get "/metrics" do
    conn
    |> put_resp_content_type("text/plain; version=0.0.4")
    |> send_resp(200, Golden.Metrics.render(Runtime.current().metrics))
  end

  get "/items" do
    conn = fetch_query_params(conn)

    answer(conn, fn ->
      limit = Http.int_param("limit", conn.query_params["limit"], 20, 1, 100)
      offset = Http.int_param("offset", conn.query_params["offset"], 0, 0, 2_147_483_647)
      send_json(conn, 200, Http.page(ItemStore.list(Runtime.current().store, limit, offset), limit, offset))
    end)
  end

  get "/items/:id" do
    answer(conn, fn ->
      id = Http.item_id(id)
      item = ItemStore.get(Runtime.current().store, id) || raise ApiError.not_found("item #{id} not found")
      send_json(conn, 200, item)
    end)
  end

  post "/items" do
    answer(conn, fn ->
      input = GoldenPlug.ItemInput.validate!(Golden.JsonBody.object!(conn))
      send_json(conn, 201, ItemStore.create(Runtime.current().store, input.name, input.tags))
    end)
  end

  # The tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request.
  get "/boom" do
    if test_routes?(), do: raise("secret detail"), else: not_found(conn)
  end

  get "/slow" do
    if test_routes?() do
      gate = System.fetch_env!("GOLDEN_SLOW_GATE")
      File.write!(Path.join(gate, "entered"), "")
      wait_for(Path.join(gate, "release"))
      send_json(conn, 200, %{done: true})
    else
      not_found(conn)
    end
  end

  match _ do
    not_found(conn)
  end

  defp not_found(conn) do
    Golden.RequestPlug.send_error(conn, ApiError.not_found("no route for #{conn.method} #{conn.request_path}"))
  end

  defp test_routes?, do: System.get_env("GOLDEN_TEST_ROUTES") == "1"

  defp wait_for(file) do
    unless File.exists?(file), do: (Process.sleep(50) && wait_for(file))
  end

  @impl Plug.ErrorHandler
  def handle_errors(conn, %{reason: reason}), do: Golden.RequestPlug.send_unhandled(conn, reason)
end
