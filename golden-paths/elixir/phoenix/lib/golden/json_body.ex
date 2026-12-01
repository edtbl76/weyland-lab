# GENERATED from golden-paths-shared/elixir/lib/golden/json_body.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C2: the request body decoded by this plug instead of Plug.Parsers, whose ParseError is a 400 raised before any
# route can answer; here a malformed body is the contract's 422, named. Like Plug.Parsers it also fetches the query
# string into params (Phoenix's router merges its path params into them). B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.JsonBody do
  @moduledoc false
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = fetch_query_params(conn)
    conn = %{conn | params: conn.query_params}

    if conn.method in ["POST", "PUT", "PATCH"] do
      {:ok, raw, conn} = read_body(conn, length: 1_000_000)
      put_private(conn, :golden_json, Jason.decode(raw))
    else
      conn
    end
  end

  @doc "The decoded JSON object, or the 422 to answer with."
  def object!(conn) do
    case conn.private[:golden_json] do
      {:ok, %{} = object} -> object
      {:ok, _} -> raise Golden.ApiError.invalid([%{field: "body", message: "must be a JSON object"}])
      _ -> raise Golden.ApiError.malformed_json()
    end
  end
end
