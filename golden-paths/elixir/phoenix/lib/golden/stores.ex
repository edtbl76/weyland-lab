# GENERATED from golden-paths-shared/elixir/lib/golden/stores.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C7: the store the env asks for. A configured backend without the integration packages is a startup failure, never a
# silent fallback to memory. The clients (postgrex, redix, brod, ex_aws) are `only: :integration` deps and the backends
# compile only under MIX_ENV=integration, so a release never carries them. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Stores do
  @moduledoc false
  @without_backends "GOLDEN_DATABASE_URL is set but the integration packages are not installed"

  def without_backends, do: @without_backends

  @doc "What the backends need and this build lacks."
  def missing_backends do
    for mod <- [Golden.Backends, Postgrex, Redix, :brod, ExAws.S3], not Code.ensure_loaded?(mod), do: inspect(mod)
  end

  def from_env(env) do
    case Map.get(env, "GOLDEN_DATABASE_URL", "") do
      "" ->
        Golden.InMemoryStore.new()

      _ ->
        case missing_backends() do
          # apply/3: Golden.Backends compiles only under MIX_ENV=integration, so a direct call would not compile here.
          # credo:disable-for-next-line Credo.Check.Refactor.Apply
          [] -> apply(Golden.Backends, :compose, [env])
          missing -> raise ArgumentError, "#{@without_backends} (missing: #{Enum.join(missing, ", ")})"
        end
    end
  end
end
