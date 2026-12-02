-- Deep contract v2 (B268): the minimal contract and C1-C8, one test per row, through the REAL request handler
-- (golden.app) in-process: the same function nginx calls for every request (golden.server is only the glue). busted
-- runs on OpenResty's LuaJIT, so cjson is the real one. Each test builds a fresh runtime (store, settings, metrics, log
-- capture). The rows and expected values are every other ecosystem's (docs/concepts/golden-path-capabilities.md); the
-- server run for real is spec/process_spec.lua.
local cjson = require("cjson.safe")
local app = require("golden.app")
local runtime_mod = require("golden.runtime")
local settings_mod = require("golden.settings")
local store_mod = require("golden.store")
local stores = require("golden.stores")

local function fresh(opts)
  opts = opts or {}
  local lines = {}
  local rt = runtime_mod.new(settings_mod.from_env(opts.env or {}), opts.store or store_mod.new(),
    function(line) lines[#lines + 1] = line end)
  rt:open()
  return rt, lines
end

-- one request through the handler: status, decoded body (or the raw text), the response headers, the raw body
local function call(rt, method, path, body, rid)
  local query = {}
  local bare, qs = path:match("^([^?]*)%??(.*)$")
  for k, v in qs:gmatch("([^&=]+)=([^&]*)") do query[k] = v end
  local resp = app.handle({method = method, path = bare, query = query, body = body,
    headers = {["x-request-id"] = rid}, test_routes = true}, rt)
  return resp.status, cjson.decode(resp.body) or resp.body, resp.headers, resp.body
end

local function code(body) return type(body) == "table" and body.error and body.error.code end
local function names(body, field)
  for _, f in ipairs(type(body) == "table" and body.error and body.error.fields or {}) do
    if f.field == field then return true end
  end
  return false
end

describe("golden-lua-openresty deep contract v2", function()
  it("the minimal contract: /health, /hello and /metrics", function()
    local rt = fresh()
    local s, b = call(rt, "GET", "/health")
    assert.are.same({200, {status = "ok"}}, {s, b})
    b = select(2, call(rt, "GET", "/hello"))
    assert.are.same({service = "golden-lua-openresty", message = "hello, weyland"}, b)
    assert.are.equal("golden-lua-openresty", app.service)
    local _, _, _, raw = call(rt, "GET", "/metrics")
    assert.truthy(raw:find("\ngolden_hello_requests_total 1\n", 1, true))
  end)

  it("C1: create, get and list", function()
    local rt = fresh()
    local s, made = call(rt, "POST", "/items", '{"name":"widget","tags":["a"]}')
    assert.are.same({201, {id = 1, name = "widget", tags = {"a"}}}, {s, made})
    assert.are.same(made, select(2, call(rt, "GET", "/items/1")))
    assert.are.same({items = {made}, limit = 20, offset = 0}, select(2, call(rt, "GET", "/items")))
  end)

  it("C1: limit and offset page the list", function()
    local rt = fresh()
    for _, n in ipairs({"a", "b", "c"}) do call(rt, "POST", "/items", cjson.encode({name = n})) end
    local _, page = call(rt, "GET", "/items?limit=1&offset=1")
    assert.are.equal(2, page.items[1].id)
    assert.are.equal("b", page.items[1].name)
    assert.are.equal(1, #page.items)
    assert.are.same({1, 1}, {page.limit, page.offset})
    local _, _, _, raw = call(rt, "GET", "/items?limit=1&offset=1")
    assert.truthy(raw:find('"tags":[]', 1, true), "empty tags encode as a list, not an object: " .. raw)
  end)

  it("C2: an invalid body is a 422 naming the field", function()
    local rt = fresh()
    for _, case in ipairs({{'{"name":""}', "name"}, {cjson.encode({name = string.rep("x", 65)}), "name"},
      {'{"tags":[]}', "name"}, {'{"name":"ok","tags":["1","2","3","4","5","6"]}', "tags"},
      {'{"name":"ok","tags":[1]}', "tags"}, {'{"name":"ok","tags":"not-a-list"}', "tags"}, {'{"name":1}', "name"}}) do
      local s, b = call(rt, "POST", "/items", case[1])
      assert(s == 422 and code(b) == "validation_failed" and names(b, case[2]),
        case[1] .. " -> " .. s .. " " .. tostring(cjson.encode(b)) .. " (want 422 naming " .. case[2] .. ")")
    end
  end)

  it("C2: an invalid query or id is a 422 naming it", function()
    local rt = fresh()
    for _, case in ipairs({{"/items?limit=0", "limit"}, {"/items?limit=101", "limit"}, {"/items?offset=-1", "offset"},
      {"/items?limit=x", "limit"}, {"/items/abc", "id"}}) do
      local s, b = call(rt, "GET", case[1])
      assert(s == 422 and names(b, case[2]), case[1] .. " -> " .. s .. " " .. tostring(cjson.encode(b)))
    end
  end)

  it("C2: malformed JSON is a 422", function()
    local rt = fresh()
    local s, b = call(rt, "POST", "/items", '{"name":')
    assert.are.same({422, "validation_failed"}, {s, code(b)})
  end)

  it("C3: an unknown id is a 404 envelope with the request id", function()
    local rt = fresh()
    local s, b = call(rt, "GET", "/items/999", nil, "rid-404")
    local envelope = {error = {code = "not_found", message = "item 999 not found", request_id = "rid-404"}}
    assert.are.same({404, envelope}, {s, b})
  end)

  it("C3: an unknown route is a 404 envelope", function()
    local rt = fresh()
    local s, b = call(rt, "GET", "/nope", nil, "rid-nope")
    assert.are.same({404, "not_found", "rid-nope"}, {s, code(b), b.error.request_id})
  end)

  it("C3: a method the route does not take is an envelope", function()
    local rt = fresh()
    local s, b = call(rt, "DELETE", "/health", nil, "rid-method")
    assert.truthy(s == 404 or s == 405)
    assert.are.equal("rid-method", b.error.request_id)
  end)

  it("C3: an unhandled error is a 500 that hides the detail", function()
    local rt, lines = fresh()
    local s, b, _, raw = call(rt, "GET", "/boom", nil, "rid-boom")
    assert.are.same({500, "internal", "rid-boom"}, {s, code(b), b.error.request_id})
    assert.falsy(raw:find("secret detail", 1, true))
    assert.truthy(table.concat(lines, "\n"):find("secret detail", 1, true))
    assert.are.equal(200, (call(rt, "GET", "/health")), "still serving")
  end)

  it("C3: a store failure is a 500 on every items route", function()
    local broken = setmetatable({}, {__index = function(_, k)
      if k == "open" or k == "close" then return function() return true end end
      return function() error("store detail: connection reset") end
    end})
    local rt, lines = fresh({store = broken})
    for _, r in ipairs({{"POST", "/items", '{"name":"x"}'}, {"GET", "/items/1"}, {"GET", "/items"}}) do
      local s, b, _, raw = call(rt, r[1], r[2], r[3])
      assert(s == 500 and code(b) == "internal" and not raw:find("store detail", 1, true), r[2] .. " -> " .. s)
    end
    local _, n = table.concat(lines, "\n"):gsub("store detail", "")
    assert.are.equal(3, n)
  end)

  it("C4: the request id is echoed or generated", function()
    local rt = fresh()
    assert.are.equal("abc-123", select(3, call(rt, "GET", "/health", nil, "abc-123"))["X-Request-ID"])
    assert.truthy(select(3, call(rt, "GET", "/health"))["X-Request-ID"]:match("^%x+$"))
    assert.are.equal(32, #select(3, call(rt, "GET", "/health"))["X-Request-ID"])
  end)

  it("C4: one JSON access-log line per request", function()
    local rt, lines = fresh()
    call(rt, "GET", "/items/42", nil, "log-rid")
    local mine = {}
    for _, l in ipairs(lines) do if l:find('"path":"/items/42"', 1, true) then mine[#mine + 1] = l end end
    assert.are.equal(1, #mine)
    local line = '^{"method":"GET","path":"/items/42","status":404,"request_id":"log%-rid","duration_ms":[%d.]+}$'
    assert.truthy(mine[1]:match(line), mine[1])
  end)

  it("C5: per-route counter and histogram by template", function()
    local rt = fresh()
    call(rt, "GET", "/items/12345")
    local _, _, _, raw = call(rt, "GET", "/metrics")
    assert.truthy(raw:find('\nhttp_requests_total{route="/items/{id}",status="404"} 1\n', 1, true), raw)
    assert.truthy(raw:find("\nhttp_request_duration_seconds_bucket{", 1, true))
    assert.falsy(raw:find('route="/items/12345"', 1, true))
  end)

  it("C6: the greeting shapes /hello, and an empty one is refused", function()
    local rt = fresh({env = {GOLDEN_GREETING = "hi there"}})
    assert.are.equal("hi there", select(2, call(rt, "GET", "/hello")).message)
    local ok, err = pcall(settings_mod.from_env, {GOLDEN_GREETING = " "})
    assert.falsy(ok)
    assert.truthy(tostring(err):find(settings_mod.EMPTY_GREETING, 1, true))
  end)

  it("C6: a backend without the integration packages is refused", function()
    assert.truthy(#stores.missing_backends() > 0,
      "the unit lane must run WITHOUT the integration packages (they never reach the image)")
    local ok, err = pcall(stores.from_env, {GOLDEN_DATABASE_URL = "postgresql://x"})
    assert.falsy(ok)
    assert.truthy(tostring(err):find(stores.WITHOUT_BACKENDS, 1, true))
  end)

  it("C7: the injected store serves the routes", function()
    local store = store_mod.new()
    store:create("pre-seeded", {"di"})
    local rt = fresh({store = store})
    assert.are.equal("pre-seeded", select(2, call(rt, "GET", "/items/1")).name)
  end)

  it("C8: /ready is 503 once draining, and closing closes the store", function()
    local store = store_mod.new()
    local rt = fresh({store = store})
    assert.are.equal(200, (call(rt, "GET", "/ready")))
    rt:draining()
    local s, b = call(rt, "GET", "/ready")
    assert.are.same({503, "not_ready"}, {s, code(b)})
    rt:close()
    assert.truthy(store.closed)
  end)
end)
