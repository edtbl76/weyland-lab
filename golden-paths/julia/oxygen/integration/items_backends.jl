# Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own handler
# on it. Runs in the integration environment (integration/Project.toml: this path + LibPQ), printing TAP that
# scripts/ci/tap2junit.pl turns into JUnit (the integration-julia CI step). A missing GOLDEN_DATABASE_URL FAILS: never
# "passed".
using OxygenGolden
using HTTP
using JSON3
using LibPQ

const OG = OxygenGolden
n, failed = Ref(0), Ref(0)
function ok(cond, name, detail = "")
    n[] += 1
    cond || (failed[] += 1)
    println(cond ? "ok " : "not ok ", n[], " - ", name)
    cond || isempty(detail) || println("# ", replace(detail, "\n" => "\n# "))
end

database = get(ENV, "GOLDEN_DATABASE_URL", "")
if isempty(database)
    println(
        "Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is never 'passed')",
    )
    exit(1)
end

ok(
    OG.MIGRATION_LOCK == 0x676F6C64656E &&
        string(Int(OG.MIGRATION_LOCK)) == "113728257549678",
    "the migration takes the same advisory lock as every other ecosystem",
)

let store = OG.store_from_env(Dict("GOLDEN_DATABASE_URL" => database))
    OG.open!(store)
    made = OG.create!(store, "pg-item", ["x"])
    again = OG.store_from_env(Dict("GOLDEN_DATABASE_URL" => database))
    OG.open!(again)
    got = OG.get_item(again, made.id)
    ok(
        got !== nothing && got.name == "pg-item" && got.tags == ["x"] && got.id == made.id,
        "Postgres stores items across a reopen",
        repr(got),
    )
    OG.close!(store)
    OG.close!(again)
end

# Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), eight
# tasks, each on its own connection. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory
# lock serialises them.
let admin = LibPQ.Connection(database)
    execute(admin, "SET client_min_messages TO warning")
    # a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    execute(admin, "DROP DATABASE IF EXISTS golden_race_julia WITH (FORCE)")
    execute(admin, "CREATE DATABASE golden_race_julia")
    race = replace(database, r"/[^/]*$" => "/golden_race_julia")
    stores = [OG.store_from_env(Dict("GOLDEN_DATABASE_URL" => race)) for _ = 1:8]
    tasks = [Threads.@spawn(try
        OG.open!(s)
        nothing
    catch e
        sprint(showerror, e)
    end) for s in stores]
    errors = filter(!isnothing, fetch.(tasks))
    ok(isempty(errors), "concurrent opens migrate the table once", join(errors, "; "))
    foreach(OG.close!, stores)
    execute(admin, "DROP DATABASE IF EXISTS golden_race_julia WITH (FORCE)")
    close(admin)
end

# This path's own handler on Postgres: an item created through it is read back through a NEW runtime on a NEW store,
# so the handler is on the database, not on memory.
let
    function installed()
        rt = OG.Runtime(
            OG.settings_from_env(Dict{String,String}()),
            OG.store_from_env(Dict("GOLDEN_DATABASE_URL" => database));
            log = _ -> nothing,
        )
        OG.install!(rt)
        OG.open!(rt)
        return rt
    end
    first_rt = installed()
    made = OG.handle(
        HTTP.Request("POST", "/items", [], """{"name":"api-postgres","tags":["it"]}"""),
    )
    made_body = String(copy(made.body))
    id = JSON3.read(made_body).id
    OG.close!(first_rt)
    second_rt = installed()
    got = OG.handle(HTTP.Request("GET", "/items/$id"))
    got_body = String(copy(got.body))
    item = JSON3.read(got_body)
    ok(
        made.status == 201 &&
            got.status == 200 &&
            got_body == made_body &&
            item.name == "api-postgres" &&
            collect(item.tags) == ["it"],
        "the handler on Postgres",
        "$(made.status) $made_body / $(got.status) $got_body",
    )
    OG.close!(second_rt)
end

println("1..", n[])
exit(failed[] == 0 ? 0 : 1)
