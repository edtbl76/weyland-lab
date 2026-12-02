-- The nginx glue (B268): the phases host golden.app. One worker (worker_processes 1), so one runtime.
--   init_by_lua         settings and the store from the env: a bad value raises, nginx exits non-zero, nothing serves
--   init_worker_by_lua  the store opens (a Postgres store over cosockets, so in a 0-delay timer), then ready
--   content_by_lua      every request: golden.app.handle
--   exit_worker_by_lua  after a graceful quit has drained the worker: the store closes
local app = require("golden.app")
local runtime = require("golden.runtime")

local M = {}
local rt   -- the master builds it in init_by_lua; the worker inherits it

local function env()
  local e = {}
  for _, k in ipairs({"GOLDEN_GREETING", "GOLDEN_DATABASE_URL"}) do e[k] = os.getenv(k) end
  return e
end

function M.init()
  local ok, built = pcall(runtime.from_env, env())
  if not ok then
    io.stderr:write(require("golden.http").encode({event = "startup_refused", error = tostring(built)}), "\n")
    error(built, 0)
  end
  rt = built
end

function M.init_worker()
  local function open()
    rt:open()
    rt:write(require("golden.http").encode({event = "started", service = app.service}))
  end
  if rt.store.needs_cosocket then ngx.timer.at(0, open) else open() end
end

function M.exit_worker()
  rt:close()
  rt:write(require("golden.http").encode({event = "store_closed"}))
end

function M.serve()
  ngx.req.read_body()
  local headers = ngx.req.get_headers()
  local resp = app.handle({method = ngx.req.get_method(), path = ngx.var.uri, query = ngx.req.get_uri_args(),
    body = ngx.req.get_body_data(), headers = {["x-request-id"] = headers["x-request-id"]},
    test_routes = os.getenv("GOLDEN_TEST_ROUTES") == "1"}, rt)
  ngx.status = resp.status
  for k, v in pairs(resp.headers) do ngx.header[k] = v end
  ngx.print(resp.body)
end

return M
