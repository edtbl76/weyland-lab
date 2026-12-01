# GENERATED from golden-paths-shared/elixir/lib/golden/settings.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Settings do
  @moduledoc false
  @default_greeting "hello, weyland"
  @empty_greeting "GOLDEN_GREETING must not be empty"
  defstruct greeting: @default_greeting

  def empty_greeting, do: @empty_greeting

  def from_env(env) do
    greeting = Map.get(env, "GOLDEN_GREETING", @default_greeting)
    if String.trim(greeting) == "", do: raise(ArgumentError, @empty_greeting)
    %__MODULE__{greeting: greeting}
  end
end
