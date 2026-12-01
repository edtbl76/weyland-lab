# GENERATED from golden-paths-shared/elixir/lib/golden/request_plug.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C4 + C5 + C11 as one plug, the first in the pipeline: the request id (echoed or generated, on the response), one
# JSON access-log line, the per-route metrics and the server span named by the route template. It finishes in a
# before_send callback, which sees the conn as it is sent: routed, with its status, after an error too. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.RequestPlug do
  @moduledoc false
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    started = System.monotonic_time()
    rid = conn |> get_req_header("x-request-id") |> List.first() |> Golden.Http.request_id()
    span = Golden.Tracing.start_server_span(conn)

    conn
    |> put_private(:golden_request_id, rid)
    |> put_resp_header("x-request-id", rid)
    |> register_before_send(&finish(&1, started, rid, span))
  end

  defp finish(conn, started, rid, span) do
    seconds = System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond) / 1_000_000
    route = conn |> route_pattern() |> Golden.Http.template()
    runtime = Golden.Runtime.current()
    Golden.Metrics.observe(runtime.metrics, route, conn.status, seconds)
    Golden.Runtime.log(runtime, Golden.Http.access_line(conn.method, conn.request_path, conn.status, rid, seconds))
    Golden.Tracing.end_server_span(span, conn.method, route, conn.status)
    conn
  end

  # Plug.Router records the matched route in :plug_route (a catch-all `match _` is no route). Phoenix records only
  # its router; Phoenix.Router.route_info/4 answers the pattern (apply/3: the Plug path has no Phoenix to compile with).
  defp route_pattern(%{private: %{phoenix_router: router}} = conn) do
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    case apply(Phoenix.Router, :route_info, [router, conn.method, conn.path_info, conn.host]) do
      %{route: pattern} -> pattern
      _ -> nil
    end
  end

  defp route_pattern(conn) do
    case conn.private[:plug_route] do
      {pattern, _} -> if String.contains?(pattern, "*"), do: nil, else: pattern
      _ -> nil
    end
  end

  @doc "The request id this plug assigned."
  def request_id(conn), do: conn.private[:golden_request_id] || ""

  @doc "C3: sends an ApiError as the envelope."
  def send_error(conn, %Golden.ApiError{} = error) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(error.status, Golden.Http.envelope(error, request_id(conn)))
  end

  @doc "Sends data as JSON with a status."
  def send_json(conn, status, data) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(data))
  end

  @doc "Runs a route's body; an ApiError it raises (C2's 422, C3's 404/503) is answered as the envelope."
  def answer(conn, fun) do
    fun.()
  rescue
    error in Golden.ApiError -> send_error(conn, error)
  end

  @doc "C3: an unhandled error: its detail to the log, the client a 500 envelope."
  def send_unhandled(conn, error) do
    Golden.Runtime.log(Golden.Runtime.current(), Golden.Http.error_line(request_id(conn), error))
    send_error(conn, Golden.ApiError.internal())
  end
end
