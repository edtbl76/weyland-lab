# GENERATED from golden-paths-shared/elixir/lib/golden/item.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C7's item: the id the store assigned, a name, its tags. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Item do
  @moduledoc false
  @derive {Jason.Encoder, only: [:id, :name, :tags]}
  @enforce_keys [:id, :name, :tags]
  defstruct [:id, :name, :tags]
end
