# The ItemStore (C7). Every store implements create!/get_item/list_items/open!/close!. The in-memory one is the
# default; the Postgres one is the GoldenPgStoreExt package extension, loaded only when LibPQ is (the integration tier).
abstract type AbstractStore end

struct Item
    id::Int
    name::String
    tags::Vector{String}
end

function create! end
function get_item end      # -> Item or nothing
function list_items end    # (limit, offset) -> Vector{Item}
open!(::AbstractStore) = nothing
close!(::AbstractStore) = nothing

mutable struct MemoryStore <: AbstractStore
    items::Vector{Item}
    closed::Bool
    lock::ReentrantLock
end
MemoryStore() = MemoryStore(Item[], false, ReentrantLock())

open!(s::MemoryStore) = (s.closed = false; nothing)
close!(s::MemoryStore) = (s.closed = true; nothing)
create!(s::MemoryStore, name, tags) =
    lock(s.lock) do
        item = Item(length(s.items) + 1, name, collect(String, tags))
        push!(s.items, item)
        item
    end
get_item(s::MemoryStore, id) = lock(() -> get(s.items, id, nothing), s.lock)
list_items(s::MemoryStore, limit, offset) =
    lock(s.lock) do
        s.items[min(offset + 1, end + 1):min(offset + limit, end)]
    end
