-- Golden path — Lua / OpenResty (B160-style; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal
-- contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
-- (docs/concepts/golden-path-capabilities.md), each row in OpenResty's idiom; this module is the request handler nginx
-- calls (golden.server is the glue), a plain function of a request table, so busted tests every row in-process:
--
--   C1 routing      a route table: GET /items?limit&offset, GET /items/{id}, POST /items
--   C2 validation   by hand (OpenResty has no validation library: the catalog's recorded skip); a bad body, query,
--                   id or JSON is a 422 naming the field
--   C3 errors       a handler raises an API error table and handle() answers the envelope; any other error is a 500
--                   envelope whose detail goes to the log
--   C4 middleware   handle() itself: X-Request-ID + one JSON access-log line per request (nginx's phases host it)
--   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the route template
--   C6 config       golden.settings in init_by_lua: an empty GOLDEN_GREETING stops nginx before it serves
--   C7 DI           the runtime passed in: its store, settings and metrics
--   C8 lifecycle    init_worker_by_lua opens the store; a graceful quit (SIGQUIT, the image's STOPSIGNAL) drains,
--                   then exit_worker_by_lua closes it
--   C9 tests        busted in-process (spec/contract_spec.lua), and OpenResty for real (spec/process_spec.lua)
--   C10 OpenAPI     skipped: OpenResty produces no native document
--   C11 tracing     skipped: no registry-published OpenTelemetry SDK for OpenResty (owner, 2026-12-01)
--
-- Scaffold FROM it: scripts/new-service.sh lua/openresty <your-service>.
local cjson = require("cjson.safe")
local http = require("golden.http")

cjson.decode_array_with_array_mt(true)   -- a decoded [] stays a list, so it encodes back as [] (not {})

local M = {}

-- The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
M.service = "golden-lua-openresty"

-- ngx.now() is nginx's cached time: refresh it, or every duration reads 0
local function now()
  if ngx then ngx.update_time(); return ngx.now() end
  return os.clock()
end
local function list(t) return setmetatable(t, cjson.array_mt) end
local function json(status, value) return {status = status, type = "application/json", body = http.encode(value)} end

local function is_list(v) return type(v) == "table" and getmetatable(v) == cjson.array_mt end
local function chars(s) return select(2, s:gsub("[^\128-\191]", "")) end   -- UTF-8 characters, not bytes

-- C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
local function item_body(raw)
  local body = cjson.decode(raw or "")
  if body == nil then error(http.invalid({{field = "body", message = "malformed JSON"}}), 0) end
  if type(body) ~= "table" or is_list(body) then
    error(http.invalid({{field = "body", message = "must be a JSON object"}}), 0)
  end
  local fields = {}
  local name, tags = body.name, body.tags
  if type(name) ~= "string" or chars(name) < 1 or chars(name) > 64 then
    fields[#fields + 1] = {field = "name", message = "must be a string of 1-64 characters"}
  end
  if tags == nil or tags == cjson.null then
    tags = list({})
  elseif not is_list(tags) or #tags > 5 then
    fields[#fields + 1] = {field = "tags", message = "must be a list of at most 5 strings"}
  else
    for _, t in ipairs(tags) do
      if type(t) ~= "string" then
        fields[#fields + 1] = {field = "tags", message = "must be a list of at most 5 strings"}
        break
      end
    end
  end
  if #fields > 0 then error(http.invalid(fields), 0) end
  return name, tags
end

local function item(i) return {id = i.id, name = i.name, tags = list(i.tags)} end

local routes = {
  {"/health", "/health", {GET = function() return json(200, {status = "ok"}) end}},
  {"/ready", "/ready", {GET = function(_, rt)
    if not rt.ready then error(http.not_ready(), 0) end
    return json(200, {status = "ready"})
  end}},
  {"/hello", "/hello", {GET = function(_, rt)
    rt.metrics:hit_hello()
    return json(200, {service = M.service, message = rt.settings.greeting})
  end}},
  {"/metrics", "/metrics", {GET = function(_, rt)
    return {status = 200, type = "text/plain; version=0.0.4; charset=utf-8", body = rt.metrics:render()}
  end}},
  {"/items", "/items", {
    GET = function(req, rt)
      local limit = http.int_param("limit", req.query.limit, 20, 1, 100)
      local offset = http.int_param("offset", req.query.offset, 0, 0, 2147483647)
      local page = {}
      for _, i in ipairs(rt.store:list(limit, offset)) do page[#page + 1] = item(i) end
      return json(200, {items = list(page), limit = limit, offset = offset})
    end,
    POST = function(req, rt)
      local name, tags = item_body(req.body)
      return json(201, item(rt.store:create(name, tags)))
    end}},
  {"^/items/([^/]+)$", "/items/{id}", {GET = function(_, rt, raw_id)
    local id = http.item_id(raw_id)
    local found = rt.store:get(id)
    if not found then error(http.not_found(("item %d not found"):format(id)), 0) end
    return json(200, item(found))
  end}},
  -- the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
  {"/boom", "/boom", {GET = function(req) if req.test_routes then error("secret detail", 0) end end}},
  {"/slow", "/slow", {GET = function(req)
    if not req.test_routes then return nil end
    local gate = os.getenv("GOLDEN_SLOW_GATE")
    assert(io.open(gate .. "/entered", "w")):close()
    while not io.open(gate .. "/release") do ngx.sleep(0.05) end
    return json(200, {done = true})
  end}},
}

local function match(path)
  for _, r in ipairs(routes) do
    if r[1]:sub(1, 1) == "^" then
      local capture = path:match(r[1])
      if capture then return r, capture end
    elseif r[1] == path then
      return r
    end
  end
end

-- One request: {method, path, query, body, headers, test_routes} -> {status, headers, body}. C3 + C4 + C5 here.
function M.handle(req, rt)
  local started = now()
  local rid = http.request_id(req.headers["x-request-id"])
  local route, capture = match(req.path)
  local template = route and route[2] or "unmatched"
  local ok, resp = pcall(function()
    local handler = route and route[3][req.method]
    if not route then error(http.not_found(("no route for %s %s"):format(req.method, req.path)), 0) end
    if not handler then error(http.method_not_allowed(), 0) end
    return handler(req, rt, capture) or error(http.not_found(("no route for %s %s"):format(req.method, req.path)), 0)
  end)
  if not ok then
    local err = resp
    if type(err) ~= "table" or not err.api then
      rt:write(http.error_line(rid, err))
      err = http.internal()
    end
    resp = {status = err.status, type = "application/json", body = http.envelope(err, rid)}
  end
  resp.headers = {["X-Request-ID"] = rid, ["Content-Type"] = resp.type}
  local took = now() - started
  rt.metrics:observe(template, resp.status, took)
  rt:write(http.access_line(req.method, req.path, resp.status, rid, took))
  return resp
end

return M
