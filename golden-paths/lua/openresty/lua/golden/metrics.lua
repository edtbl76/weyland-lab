-- C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand, per worker (the config
-- runs one). nginx-lua-prometheus keeps its counters in nginx shared memory, which the in-process tests do not have;
-- the format is a few lines. B268.
local M = {}
M.__index = M

local BUCKETS = {0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10}

function M.new() return setmetatable({hello = 0, requests = {}, latency = {}}, M) end

function M:hit_hello() self.hello = self.hello + 1 end

-- One request under its route template ("unmatched" when no route matched).
function M:observe(route, status, seconds)
  self.requests[route] = self.requests[route] or {}
  self.requests[route][status] = (self.requests[route][status] or 0) + 1
  local h = self.latency[route]
  if not h then
    h = {buckets = {}, sum = 0, count = 0}
    for i = 1, #BUCKETS do h.buckets[i] = 0 end
    self.latency[route] = h
  end
  for i, le in ipairs(BUCKETS) do if seconds <= le then h.buckets[i] = h.buckets[i] + 1 end end
  h.sum, h.count = h.sum + seconds, h.count + 1
end

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

function M:render()
  local out = {"# HELP golden_hello_requests_total Calls to the demo /hello endpoint",
    "# TYPE golden_hello_requests_total counter", "golden_hello_requests_total " .. self.hello,
    "# HELP http_requests_total HTTP requests by route template and status", "# TYPE http_requests_total counter"}
  for _, route in ipairs(sorted_keys(self.requests)) do
    for _, status in ipairs(sorted_keys(self.requests[route])) do
      out[#out + 1] = ('http_requests_total{route="%s",status="%s"} %d')
        :format(route, status, self.requests[route][status])
    end
  end
  out[#out + 1] = "# HELP http_request_duration_seconds HTTP request latency by route template"
  out[#out + 1] = "# TYPE http_request_duration_seconds histogram"
  for _, route in ipairs(sorted_keys(self.latency)) do
    local h = self.latency[route]
    for i, le in ipairs(BUCKETS) do
      out[#out + 1] = ('http_request_duration_seconds_bucket{route="%s",le="%s"} %d'):format(route, le, h.buckets[i])
    end
    out[#out + 1] = ('http_request_duration_seconds_bucket{route="%s",le="+Inf"} %d'):format(route, h.count)
    out[#out + 1] = ('http_request_duration_seconds_sum{route="%s"} %s'):format(route, h.sum)
    out[#out + 1] = ('http_request_duration_seconds_count{route="%s"} %d'):format(route, h.count)
  end
  return table.concat(out, "\n") .. "\n"
end

return M
