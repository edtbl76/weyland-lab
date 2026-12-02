-- Deep contract v2 (B268): the server for REAL: OpenResty with this path's nginx.conf (on a free port, its prefix
-- copied to a temp dir): start and stop, the startup refusals (C6) and the drain on a graceful quit (C8). nginx's own
-- signals: SIGQUIT is the graceful stop (in-flight requests finish; the image's STOPSIGNAL), SIGTERM the fast one.
-- C11 is a recorded skip for Lua (no registry-published OpenTelemetry SDK for OpenResty: owner, 2026-12-01).
local function sh(cmd)
  local f = assert(io.popen(cmd .. " 2>&1"))
  local out = f:read("*a")
  f:close()
  return out
end

-- a port the OS picked as free (perl ships in the OpenResty image: opm is written in it)
local function free_port()
  local port = tonumber(sh([[perl -MIO::Socket::INET -e ]]
    .. [['print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport']]))
  assert(port, "no free port")
  return port
end

local function slurp(path)
  local f = io.open(path)
  if not f then return "" end
  local s = f:read("*a")
  f:close()
  return s
end

-- starts openresty with env; returns {port, pid, dir, out}
local function start(env)
  local dir = sh("mktemp -d"):gsub("%s+$", "")
  local port = free_port()
  sh(("cp -r nginx.conf lua %s/ && mkdir -p %s/logs && sed -i -e 's/listen  *8080;/listen %d;/' "
    .. "-e 's|^pid .*|pid %s/nginx.pid;|' %s/nginx.conf"):format(dir, dir, port, dir, dir))
  local vars = ""
  for k, v in pairs(env or {}) do vars = vars .. ("%s='%s' "):format(k, v) end
  local out = dir .. "/out.log"
  sh(("cd %s && env %s openresty -p %s -c %s/nginx.conf -g 'daemon off;' > %s 2>&1 & echo $! > %s/launcher.pid")
    :format(dir, vars, dir, dir, out, dir))
  local pid = tonumber(slurp(dir .. "/launcher.pid"))
  return {port = port, pid = pid, dir = dir, out = out}
end

-- os.execute returns 0 under Lua 5.1 and true under 5.2 semantics (OpenResty's LuaJIT is built with the 5.2 compat)
local function alive(pid)
  local r = os.execute(("kill -0 %d 2>/dev/null"):format(pid))
  return r == 0 or r == true
end
local function get(port, path, timeout)
  local out = sh(("curl -s -m %d -o - -w '\\n%%{http_code}' http://127.0.0.1:%d%s"):format(timeout or 5, port, path))
  local body, status = out:match("^(.*)\n(%d+)$")
  return tonumber(status) or 0, body or ""
end
local function wait_ready(s)
  for _ = 1, 120 do
    if not alive(s.pid) then return false end
    if get(s.port, "/ready", 2) == 200 then return true end
    sh("sleep 0.25")
  end
  return false
end
local function wait_exit(s, seconds)
  for _ = 1, seconds * 10 do
    if not alive(s.pid) then return true end
    sh("sleep 0.1")
  end
  return false
end
local function stop(s) sh(("kill -KILL %d 2>/dev/null; rm -rf %s"):format(s.pid, s.dir)) end

describe("golden-lua-openresty for real", function()
  it("C8: serves until stopped (SIGQUIT), then closes the store", function()
    local s = start()
    finally(function() stop(s) end)
    assert.truthy(wait_ready(s), slurp(s.out))
    assert.truthy(slurp(s.out):find('"event":"started"', 1, true), slurp(s.out))
    sh(("kill -QUIT %d"):format(s.pid))
    assert.truthy(wait_exit(s, 40), "still running: " .. slurp(s.out))
    assert.truthy(slurp(s.out):find('"event":"store_closed"', 1, true), slurp(s.out))
  end)

  it("C6: startup refuses bad configuration and exits", function()
    for _, case in ipairs({{"GOLDEN_GREETING", " ", "GOLDEN_GREETING must not be empty"},
      {"GOLDEN_DATABASE_URL", "postgresql://x", "integration packages are not installed"}}) do
      local s = start({[case[1]] = case[2]})
      assert.truthy(wait_exit(s, 30), case[1] .. ": still running: " .. slurp(s.out))
      local out = slurp(s.out)
      stop(s)
      assert.truthy(out:find(case[3], 1, true), case[1] .. ": " .. out)
      assert.falsy(out:find('"event":"started"', 1, true), case[1] .. " served anyway: " .. out)
    end
  end)

  it("C8: a graceful quit drains an in-flight request before the store closes", function()
    local gate = sh("mktemp -d"):gsub("%s+$", "")
    sh("chmod 777 " .. gate)   -- run as root, nginx's worker is `nobody`: it must write the gate's files
    local s = start({GOLDEN_TEST_ROUTES = "1", GOLDEN_SLOW_GATE = gate})
    finally(function() stop(s); sh("rm -rf " .. gate) end)
    assert.truthy(wait_ready(s), slurp(s.out))
    sh(("(curl -s -m 60 -o %s/answer -w '%%{http_code}' http://127.0.0.1:%d/slow > %s/code) >/dev/null 2>&1 &")
      :format(gate, s.port, gate))
    local function entered() local f = io.open(gate .. "/entered"); if f then f:close() end; return f ~= nil end
    for _ = 1, 200 do if entered() then break end sh("sleep 0.05") end
    assert.truthy(entered(), "the slow request never reached its handler")
    sh(("kill -QUIT %d"):format(s.pid))
    sh("sleep 0.5")
    assert.falsy(slurp(s.out):find("store_closed", 1, true), "the store closed while a request was in flight")
    sh("touch " .. gate .. "/release")
    for _ = 1, 100 do if slurp(gate .. "/code") ~= "" then break end sh("sleep 0.1") end
    assert.are.same({"200", '{"done":true}'}, {slurp(gate .. "/code"), slurp(gate .. "/answer")})
    assert.truthy(wait_exit(s, 40), "still running: " .. slurp(s.out))
    assert.truthy(slurp(s.out):find("store_closed", 1, true), slurp(s.out))
  end)
end)
