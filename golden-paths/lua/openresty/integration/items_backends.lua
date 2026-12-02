-- Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own handler
-- on it. Run by `resty -I lua` (OpenResty's CLI: cosockets, no server), printing TAP that scripts/ci/tap2junit.pl turns
-- into JUnit (the integration-lua CI step). A missing GOLDEN_DATABASE_URL FAILS: never "passed".
local cjson = require("cjson.safe")
local pgstore = require("golden.pgstore")

local n, failed = 0, 0
local function ok(cond, name, detail)
  n = n + 1
  if not cond then failed = failed + 1 end
  print((cond and "ok " or "not ok ") .. n .. " - " .. name)
  if not cond and detail then print("# " .. tostring(detail):gsub("\n", "\n# ")) end
end

local database = os.getenv("GOLDEN_DATABASE_URL") or ""
if database == "" then
  print("Bail out! integration tier: GOLDEN_DATABASE_URL is missing; "
    .. "refusing to run (an unchecked backend is never 'passed')")
  os.exit(1)
end

ok(pgstore.MIGRATION_LOCK == 0x676F6C64656E and ("%d"):format(pgstore.MIGRATION_LOCK) == "113728257549678",
  "the migration takes the same advisory lock as every other ecosystem")

do
  local store = pgstore.new(database)
  store:open()
  local made = store:create("pg-item", {"x"})
  local again = pgstore.new(database)
  again:open()
  local got = again:get(made.id)
  ok(got and got.name == "pg-item" and got.tags[1] == "x" and got.id == made.id,
    "Postgres stores items across a reopen", cjson.encode(got))
end

-- Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), with
-- eight light threads, each on its own connection. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07);
-- the advisory lock serialises them.
do
  local admin = pgstore.new(database)
  local opts = admin.opts
  local pgmoon = require("pgmoon")
  local pg = pgmoon.new(opts)
  assert(pg:connect())
  pg:query("SET client_min_messages TO warning")
  -- a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
  pg:query("DROP DATABASE IF EXISTS golden_race_lua WITH (FORCE)")
  assert(pg:query("CREATE DATABASE golden_race_lua"))
  local race = database:gsub("/[^/]*$", "/golden_race_lua")
  local threads = {}
  for i = 1, 8 do
    threads[i] = ngx.thread.spawn(function()
      return pcall(function() pgstore.new(race):open() end)
    end)
  end
  local errors = {}
  for i = 1, 8 do
    local _, opened, err = ngx.thread.wait(threads[i])
    if not opened then errors[#errors + 1] = tostring(err) end
  end
  ok(#errors == 0, "concurrent opens migrate the table once", table.concat(errors, "; "))
  pg:query("DROP DATABASE IF EXISTS golden_race_lua WITH (FORCE)")
  pg:disconnect()
end

-- This path's own handler on Postgres: an item created through it is read back through a NEW runtime on a NEW store, so
-- the handler is on the database, not on memory.
do
  local app = require("golden.app")
  local runtime = require("golden.runtime")
  local settings = require("golden.settings")
  local function rt() return runtime.new(settings.from_env({}), pgstore.new(database), function() end):open() end
  local first = rt()
  local made = app.handle({method = "POST", path = "/items", query = {}, body = '{"name":"api-postgres","tags":["it"]}',
    headers = {}}, first)
  local id = (cjson.decode(made.body) or {}).id
  local second = rt()
  local got = app.handle({method = "GET", path = "/items/" .. tostring(id), query = {}, headers = {}}, second)
  local item = cjson.decode(got.body) or {}
  ok(made.status == 201 and got.status == 200 and got.body == made.body and item.name == "api-postgres"
    and type(item.tags) == "table" and item.tags[1] == "it", "the handler on Postgres",
    made.status .. " " .. made.body .. " / " .. got.status .. " " .. got.body)
end

print("1.." .. n)
os.exit(failed == 0 and 0 or 1)
