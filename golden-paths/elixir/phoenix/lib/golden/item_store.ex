# GENERATED from golden-paths-shared/elixir/lib/golden/item_store.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C7: the store the routes depend on, behind a behaviour. A store is a {module, ref} pair the runtime injects; the
# routes never construct one. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.ItemStore do
  @moduledoc false
  @type t :: {module(), term()}

  @callback open(term()) :: :ok
  @callback close(term()) :: :ok
  @callback create(term(), String.t(), [String.t()]) :: Golden.Item.t()
  @callback get(term(), pos_integer()) :: Golden.Item.t() | nil
  @callback list(term(), pos_integer(), non_neg_integer()) :: [Golden.Item.t()]

  def open({mod, ref}), do: mod.open(ref)
  def close({mod, ref}), do: mod.close(ref)
  def create({mod, ref}, name, tags), do: mod.create(ref, name, tags)
  def get({mod, ref}, id), do: mod.get(ref, id)
  def list({mod, ref}, limit, offset), do: mod.list(ref, limit, offset)
end
