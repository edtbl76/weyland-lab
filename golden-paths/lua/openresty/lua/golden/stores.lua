-- C7: the store the env asks for. A configured backend without the integration package (pgmoon: installed only in the
-- integration step, never in the image) is a startup failure, never a silent fallback to memory. B268.
local store = require("golden.store")

local M = {}
M.WITHOUT_BACKENDS = "GOLDEN_DATABASE_URL is set but the integration packages are not installed"

-- What the backend needs and this install lacks.
function M.missing_backends()
  local missing = {}
  if not pcall(require, "pgmoon") then missing[#missing + 1] = "pgmoon" end
  return missing
end

function M.from_env(env)
  local url = env.GOLDEN_DATABASE_URL or ""
  if url == "" then return store.new() end
  local missing = M.missing_backends()
  if #missing > 0 then error(M.WITHOUT_BACKENDS .. " (missing: " .. table.concat(missing, ", ") .. ")", 0) end
  return require("golden.pgstore").new(url)
end

return M
