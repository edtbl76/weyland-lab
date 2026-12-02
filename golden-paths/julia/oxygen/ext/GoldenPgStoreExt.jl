# The ItemStore on Postgres (LibPQ.jl), the long tail's integration tier: Postgres only, by design (B268). A package
# extension: Julia loads it only when LibPQ is loaded, which only the integration environment provides, so the image
# carries no Postgres client. One connection per store, one query at a time on it (a lock), each query through
# async_execute so a waiting query yields instead of blocking the thread. Proven against a real Postgres
# (integration/, the integration-julia CI step), never a mock.
module GoldenPgStoreExt

using LibPQ
using JSON3
using OxygenGolden
import OxygenGolden: pg_store, create!, get_item, list_items, open!, close!

const ITEMS_TABLE = """
CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)"""
const COLUMNS = "id, name, array_to_json(tags)::text AS tags"

mutable struct PgStore <: OxygenGolden.AbstractStore
    url::String
    conn::Union{Nothing,LibPQ.Connection}
    lock::ReentrantLock
end

pg_store(url::String) = PgStore(url, nothing, ReentrantLock())

query(s::PgStore, sql, params = []) =
    lock(() -> fetch(LibPQ.async_execute(s.conn, sql, params)), s.lock)

items(result) = [
    OxygenGolden.Item(Int(r[1]), String(r[2]), String[t for t in JSON3.read(r[3])]) for
    r in zip(LibPQ.columntable(result)...)
]

# Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
# one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
function open!(s::PgStore)
    s.conn = LibPQ.Connection(s.url)
    try
        query(s, "BEGIN")
        query(s, "SET LOCAL client_min_messages TO warning")
        query(s, "SELECT pg_advisory_xact_lock(\$1)", [OxygenGolden.MIGRATION_LOCK])
        query(s, ITEMS_TABLE)
        query(s, "COMMIT")
    catch
        try
            query(s, "ROLLBACK")
        catch
        end
        rethrow()
    end
    return nothing
end

function close!(s::PgStore)
    s.conn === nothing || close(s.conn)
    s.conn = nothing
    return nothing
end

# tags travel as a JSON array (a text[] literal would need its own escaping)
create!(s::PgStore, name, tags) = only(
    items(
        query(
            s,
            "INSERT INTO items (name, tags) VALUES (\$1, ARRAY(SELECT json_array_elements_text(\$2::json))) RETURNING $COLUMNS",
            [name, JSON3.write(tags)],
        ),
    ),
)

function get_item(s::PgStore, id)
    found = items(query(s, "SELECT $COLUMNS FROM items WHERE id = \$1", [id]))
    return isempty(found) ? nothing : only(found)
end

list_items(s::PgStore, limit, offset) = items(
    query(
        s,
        "SELECT $COLUMNS FROM items ORDER BY id LIMIT \$1 OFFSET \$2",
        [limit, offset],
    ),
)

end # module
