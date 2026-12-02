-- The worker's runtime: the settings, the store, the metrics, readiness and the log. golden.server builds it in
-- init_by_lua (a bad value stops nginx), opens it in init_worker_by_lua and closes it in exit_worker_by_lua (after a
-- graceful quit has drained); the tests build their own. B268.
local metrics = require("golden.metrics")
local settings = require("golden.settings")
local stores = require("golden.stores")

local M = {}
M.__index = M

function M.new(the_settings, store, log)
  return setmetatable({settings = the_settings, store = store, metrics = metrics.new(), ready = false,
    log = log or function(line) io.stdout:write(line, "\n"); io.stdout:flush() end}, M)
end

-- C6 + C7 from the env: refuses a bad configuration before anything serves.
function M.from_env(env) return M.new(settings.from_env(env), stores.from_env(env)) end

function M:write(line) self.log(line) end
function M:open() self.store:open(); self.ready = true; return self end   -- C8: the store opens, then ready
function M:draining() self.ready = false end                              -- C8: the stop has begun
function M:close() self.ready = false; self.store:close() end

return M
