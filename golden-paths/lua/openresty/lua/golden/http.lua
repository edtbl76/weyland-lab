-- The HTTP-side rules: the error envelope (C3), the request id and access-log line (C4), the query and id rules (C2).
-- An API error is a table raised with error(): {api = true, status, code, message, fields}. B268.
local cjson = require("cjson.safe")

local M = {}

local function api(status, code, message, fields)
  return {api = true, status = status, code = code, message = message, fields = fields}
end
function M.invalid(fields) return api(422, "validation_failed", "the request is invalid", fields) end
function M.not_found(message) return api(404, "not_found", message) end
function M.not_ready() return api(503, "not_ready", "the service is starting") end
function M.method_not_allowed() return api(405, "method_not_allowed", "method not allowed") end
function M.internal() return api(500, "internal", "internal error") end

-- C3's one error shape: {"error": {code, message, request_id[, fields]}}.
function M.envelope(err, request_id)
  local body = {code = err.code, message = err.message, request_id = request_id}
  if err.fields and #err.fields > 0 then body.fields = err.fields end
  return M.encode({error = body})
end

-- cjson writes "/" as "\/" (valid JSON, but not what every ecosystem writes): undo it.
function M.encode(value) return (cjson.encode(value):gsub("\\/", "/")) end

-- The id to use: the one sent, or a new 32-hex one.
function M.request_id(sent)
  if sent and sent ~= "" then return sent end
  local f = assert(io.open("/dev/urandom", "rb"))
  local bytes = f:read(16)
  f:close()
  return (bytes:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

-- C4's JSON access-log line, in the order every ecosystem writes it (a table would not keep it).
function M.access_line(method, path, status, request_id, seconds)
  return ('{"method":%s,"path":%s,"status":%d,"request_id":%s,"duration_ms":%s}'):format(
    M.encode(method), M.encode(path), status, M.encode(request_id), ("%.3f"):format(seconds * 1000))
end

-- The log line for an unhandled error (its detail never reaches the client).
function M.error_line(request_id, err)
  return M.encode({event = "unhandled_error", request_id = request_id, error = tostring(err)})
end

-- C2's rule for a query parameter: the default when absent, else an int in [low, high] or a 422 naming it.
function M.int_param(name, raw, default, low, high)
  if raw == nil then return default end
  if not tostring(raw):match("^%-?%d+$") then error(M.invalid({{field = name, message = "must be an integer"}}), 0) end
  local value = tonumber(raw)
  if value < low or value > high then
    error(M.invalid({{field = name, message = ("must be between %d and %d"):format(low, high)}}), 0)
  end
  return value
end

-- C2's rule for the path id: a positive integer or a 422 naming it.
function M.item_id(raw)
  if not tostring(raw):match("^%d+$") or tonumber(raw) < 1 then
    error(M.invalid({{field = "id", message = "must be a positive integer"}}), 0)
  end
  return tonumber(raw)
end

return M
