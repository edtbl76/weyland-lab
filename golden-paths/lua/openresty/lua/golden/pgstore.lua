-- The ItemStore on Postgres (pgmoon over nginx cosockets), the long tail's integration tier: Postgres only, by design
-- (B268). Loaded only when GOLDEN_DATABASE_URL is set and pgmoon is installed (the integration step only, never the
-- image). A cosocket cannot be shared by requests in flight, so each call connects and hands the connection back to
-- nginx's keepalive pool (OpenResty's own pattern). Proven against a real Postgres (integration/, the integration-lua
-- CI step), never a mock.
local cjson = require("cjson.safe")
local pgmoon = require("pgmoon")

local M = {needs_cosocket = true}
M.__index = M

-- The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden"):
-- 0x676F6C64656E, exact as a Lua number (it is under 2^53).
M.MIGRATION_LOCK = 0x676F6C64656E

local ITEMS_TABLE = [[
CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)]]

-- postgresql://user:password@host:port/database as pgmoon's options
function M.options(url)
  local user, password, host, port, database = url:match("^postgres[%a]*://([^:@/]*):?([^@/]*)@([^:/]+):?(%d*)/(.+)$")
  assert(host, "GOLDEN_DATABASE_URL is not a postgresql:// URL")
  return {host = host, port = tonumber(port) or 5432, user = user, password = password, database = database}
end

function M.new(url) return setmetatable({url = url, opts = M.options(url)}, M) end

local function connect(self)
  local pg = pgmoon.new(self.opts)
  local ok, err = pg:connect()
  if not ok then error("postgres: " .. tostring(err), 0) end
  return pg
end

local function query(self, sql)
  local pg = connect(self)
  local rows, err = pg:query(sql)
  if not rows then pg:disconnect(); error("postgres: " .. tostring(err), 0) end
  pg:keepalive()
  return rows
end

-- Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
-- one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
function M:open()
  local pg = connect(self)
  local ok, err = pg:query(("BEGIN; SET LOCAL client_min_messages TO warning; "
    .. "SELECT pg_advisory_xact_lock(%d); %s; COMMIT"):format(M.MIGRATION_LOCK, ITEMS_TABLE))
  if not ok then pg:query("ROLLBACK"); pg:disconnect(); error("postgres migration: " .. tostring(err), 0) end
  pg:keepalive()
  self.opened = true
  return true
end

function M:close() self.opened = false; return true end

-- pgmoon decodes a json column itself (observed: array_to_json(tags) arrives as a Lua table)
local function item(row)
  local tags = row.tags
  if type(tags) == "string" then tags = cjson.decode(tags) end
  return {id = tonumber(row.id), name = row.name, tags = type(tags) == "table" and tags or {}}
end

function M:create(name, tags)
  local pg = connect(self)
  local array = {}
  for i, t in ipairs(tags) do array[i] = pg:escape_literal(t) end
  local rows, err = pg:query(("INSERT INTO items (name, tags) VALUES (%s, ARRAY[%s]::text[]) "
    .. "RETURNING id, name, array_to_json(tags) AS tags"):format(pg:escape_literal(name), table.concat(array, ",")))
  if not rows then pg:disconnect(); error("postgres: " .. tostring(err), 0) end
  pg:keepalive()
  return item(rows[1])
end

function M:get(id)
  local rows = query(self, ("SELECT id, name, array_to_json(tags) AS tags FROM items WHERE id = %d"):format(id))
  return rows[1] and item(rows[1]) or nil
end

function M:list(limit, offset)
  local rows = query(self, ("SELECT id, name, array_to_json(tags) AS tags FROM items ORDER BY id LIMIT %d OFFSET %d")
    :format(limit, offset))
  local out = {}
  for i, r in ipairs(rows) do out[i] = item(r) end
  return out
end

return M
