# GENERATED from golden-paths-shared/elixir/lib/golden/api_error.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C3: an error the envelope carries as-is. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.ApiError do
  @moduledoc false
  defexception [:status, :code, :message, fields: []]

  def invalid(fields) do
    %__MODULE__{status: 422, code: "validation_failed", message: "the request is invalid", fields: fields}
  end
  def not_found(message), do: %__MODULE__{status: 404, code: "not_found", message: message}
  def not_ready, do: %__MODULE__{status: 503, code: "not_ready", message: "the service is starting"}
  def internal, do: %__MODULE__{status: 500, code: "internal", message: "internal error"}
  def malformed_json, do: invalid([%{field: "body", message: "malformed JSON"}])
end
