# GENERATED from golden-paths-shared/elixir/lib/golden/http.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# The HTTP-side rules every Elixir path shares: the error envelope (C3), the request id and access-log line (C4), the
# query and id rules (C2), a changeset's errors as the envelope's fields, and a route's template. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Http do
  @moduledoc false
  alias Golden.ApiError

  @doc "C3's one error shape: {\"error\": {code, message, request_id[, fields]}}, encoded."
  def envelope(%ApiError{} = error, request_id) do
    body = %{code: error.code, message: error.message, request_id: request_id}
    body = if error.fields == [], do: body, else: Map.put(body, :fields, error.fields)
    Jason.encode!(%{error: body})
  end

  @doc "The id to use: the one sent, or a new 32-hex one."
  def request_id(nil), do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
  def request_id(""), do: request_id(nil)
  def request_id(sent), do: sent

  @doc "C4's JSON access-log line, in the order every ecosystem writes it (Jason.OrderedObject keeps it)."
  def access_line(method, path, status, request_id, seconds) do
    Jason.encode!(
      Jason.OrderedObject.new(
        method: method,
        path: path,
        status: status,
        request_id: request_id,
        duration_ms: Float.round(seconds * 1000, 3)
      )
    )
  end

  @doc "The log line for an unhandled error (its detail never reaches the client)."
  def error_line(request_id, error) do
    detail = if is_exception(error), do: Exception.message(error), else: inspect(error)
    Jason.encode!(%{event: "unhandled_error", request_id: request_id, error: detail})
  end

  @doc "C2's rule for a query parameter: the default when absent, else an int in [low, high] or a 422 naming it."
  def int_param(_name, nil, default, _low, _high), do: default

  def int_param(name, raw, _default, low, high) do
    case Integer.parse(raw) do
      {value, ""} when value >= low and value <= high -> value
      {_, ""} -> raise ApiError.invalid([%{field: name, message: "must be between #{low} and #{high}"}])
      _ -> raise ApiError.invalid([%{field: name, message: "must be an integer"}])
    end
  end

  @doc "C2's rule for the path id: a positive integer or a 422 naming it."
  def item_id(raw) do
    case Integer.parse(raw) do
      {id, ""} when id >= 1 -> id
      _ -> raise ApiError.invalid([%{field: "id", message: "must be a positive integer"}])
    end
  end

  @doc "GET /items' answer."
  def page(items, limit, offset), do: %{items: items, limit: limit, offset: offset}

  @doc "An invalid changeset's errors as the envelope's fields, one per field."
  def changeset_fields(changeset) do
    for {field, {message, opts}} <- changeset.errors, uniq: true do
      text =
        Enum.reduce(opts, message, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", to_string(inspect_value(v))) end)
      %{field: to_string(field), message: text}
    end
    |> Enum.uniq_by(& &1.field)
  end

  defp inspect_value(v) when is_binary(v) or is_number(v) or is_atom(v), do: v
  defp inspect_value(v), do: inspect(v)

  @doc ~s(A router's pattern in the contract's form: "/items/:id" -> "/items/{id}"; no route is "unmatched".)
  def template(nil), do: "unmatched"
  def template(pattern), do: Regex.replace(~r/:(\w+)/, pattern, "{\\1}")
end
