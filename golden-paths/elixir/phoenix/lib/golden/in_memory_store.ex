# GENERATED from golden-paths-shared/elixir/lib/golden/in_memory_store.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# C7's default store: in memory, an Agent the runtime owns. B267.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.InMemoryStore do
  @moduledoc false
  @behaviour Golden.ItemStore

  @doc "A new, empty store (its Agent is not linked: the runtime that owns it closes it)."
  def new do
    {:ok, pid} = Agent.start(fn -> %{items: %{}, closed: false} end)
    {__MODULE__, pid}
  end

  def closed?({__MODULE__, pid}), do: Agent.get(pid, & &1.closed)

  @impl true
  def open(pid), do: Agent.update(pid, &%{&1 | closed: false})
  @impl true
  def close(pid), do: Agent.update(pid, &%{&1 | closed: true})

  @impl true
  def create(pid, name, tags) do
    Agent.get_and_update(pid, fn state ->
      item = %Golden.Item{id: map_size(state.items) + 1, name: name, tags: tags}
      {item, put_in(state.items[item.id], item)}
    end)
  end

  @impl true
  def get(pid, id), do: Agent.get(pid, &Map.get(&1.items, id))

  @impl true
  def list(pid, limit, offset) do
    Agent.get(pid, fn state ->
      state.items |> Enum.sort_by(&elem(&1, 0)) |> Enum.drop(offset) |> Enum.take(limit) |> Enum.map(&elem(&1, 1))
    end)
  end
end
