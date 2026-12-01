# GENERATED from golden-paths-shared/ruby/smoke/v2_smoke.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# The deep contract v2 smoke sequence (B266; the Ruby twin of v2_smoke.py): starts the server given as its arguments,
# waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope -> X-Request-ID echo.
# The standard library only. Exit 0 every step held, 1 with the first failing step, 2 usage.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
require "json"
require "net/http"

abort("usage: ruby smoke/v2_smoke.rb <server command...>") if ARGV.empty?
PORT = Integer(ENV.fetch("PORT", "8080"))

def call(method, path, body: nil, rid: nil)
  Net::HTTP.start("127.0.0.1", PORT, open_timeout: 2, read_timeout: 5) do |http|
    request = Net::HTTP.const_get(method.capitalize).new(path, "content-type" => "application/json")
    request["x-request-id"] = rid if rid
    request.body = body if body
    response = http.request(request)
    [response.code.to_i, response.body.to_s.strip, response["x-request-id"]]
  end
end

def code(text)
  JSON.parse(text).dig("error", "code")
rescue StandardError
  nil
end

def ready?
  call("GET", "/ready")[0] == 200
rescue StandardError
  false
end

def sequence
  status, text, = call("GET", "/hello")
  return "/hello returned #{status} #{text}" unless status == 200 && JSON.parse(text)["message"] == "hello, weyland"

  status, made, = call("POST", "/items", body: '{"name":"smoke","tags":["v2"]}')
  return "create returned #{status} #{made}" unless status == 201

  item = JSON.parse(made)
  status, got, = call("GET", "/items/#{item['id']}")
  return "get returned #{status} #{got}" unless status == 200 && JSON.parse(got) == item

  status, page, = call("GET", "/items?limit=100")
  return "list returned #{status} #{page}" unless status == 200 && JSON.parse(page)["items"].include?(item)

  status, text, = call("GET", "/items/999999999")
  return "unknown item returned #{status} #{text}" unless status == 404 && code(text) == "not_found"

  status, text, = call("POST", "/items", body: '{"name":""}')
  return "invalid body returned #{status} #{text}" unless status == 422 && code(text) == "validation_failed"

  _, _, rid = call("GET", "/health", rid: "smoke-rid")
  rid == "smoke-rid" ? nil : "X-Request-ID was not echoed (got #{rid.inspect})"
end

pid = Process.spawn(*ARGV)
problem = "/ready never became ready"
120.times do
  if Process.wait(pid, Process::WNOHANG)
    problem = "server exited during startup"
    break
  end
  if ready?
    problem = sequence
    break
  end
  sleep 0.5
end
begin
  Process.kill("TERM", pid)
  Process.wait(pid)
rescue StandardError
  nil
end
if problem
  warn "SMOKE FAIL: #{problem}"
  exit 1
end
puts "SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence"
