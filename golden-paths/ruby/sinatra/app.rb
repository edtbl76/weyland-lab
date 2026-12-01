# frozen_string_literal: true

# Golden path — Ruby / Sinatra 4 (B160; deep contract v2, B266). Runnable, ephemeral, extendable. Modular style (a
# Sinatra::Base subclass) so the tests drive the app in-process and config.ru mounts it.
#
# The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
# (docs/concepts/golden-path-capabilities.md), each row in Sinatra's idiom; the neutral half is lib/golden (synced):
#
#   C1 routing      GET /items?limit&offset, GET /items/:id, POST /items
#   C2 validation   a dry-validation contract (ItemContract): a bad body, query, id or JSON is a 422 naming the field
#   C3 errors       `error` blocks: Golden::ApiError and any other error become the envelope; `not_found` for routes
#   C4 middleware   Golden::Middleware (Rack): X-Request-ID + one JSON access-log line per request
#   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by env["sinatra.route"]
#   C6 config       Golden.settings_from at boot (config.ru): an empty GOLDEN_GREETING stops startup
#   C7 DI           Golden.runtime: the store, settings, metrics and log the routes use
#   C8 lifecycle    config/puma.rb: the store opens after boot, SIGTERM drains, then the store closes
#   C9 tests        Rack::MockRequest through the shared harness, and Puma for real
#   C10 OpenAPI     skipped: Sinatra produces no native document
#   C11 tracing     OpenTelemetry's Sinatra + Rack instrumentation over OTLP/HTTP, when the endpoint is set
#
# Scaffold FROM it: scripts/new-service.sh ruby/sinatra <your-service>.
require "sinatra/base"
require "json"
require "dry/validation"
require_relative "lib/golden"

# C2: the body's rules (name 1-64 characters, at most 5 tags, each a string), dry-validation's idiom.
class ItemContract < Dry::Validation::Contract
  json do
    required(:name).value(:string, min_size?: 1, max_size?: 64)
    optional(:tags).maybe(:array, max_size?: 5)
  end

  rule(:tags) do
    key.failure("must be a list of strings") if value.is_a?(Array) && !value.all?(String)
  end
end

class GoldenApp < Sinatra::Base
  # The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
  SERVICE_NAME = "golden-ruby-sinatra"
  ITEMS = ItemContract.new

  set :host_authorization, permitted_hosts: [] # LAN canary: accept any Host (the Job curls 127.0.0.1)
  set :show_exceptions, false
  set :raise_errors, false
  set :dump_errors, false
  use Golden::Middleware

  helpers do
    def runtime = Golden.runtime
    def rid = env[Golden::REQUEST_ID_ENV]

    def envelope(error)
      status error.status
      content_type :json
      Golden.envelope(error, rid).to_json
    end
  end

  before { content_type :json }

  error Golden::ApiError do
    envelope(env["sinatra.error"])
  end

  not_found do
    envelope(Golden::ApiError.not_found("no route for #{request.request_method} #{request.path_info}"))
  end

  error do
    runtime.log.call(Golden.error_line(rid, env["sinatra.error"].message)) # the detail goes to the log only
    envelope(Golden::ApiError.internal)
  end

  get "/health" do
    { status: "ok" }.to_json
  end

  get "/ready" do
    raise Golden::ApiError.not_ready unless runtime.ready?

    { status: "ready" }.to_json
  end

  get "/hello" do
    runtime.metrics.hello.increment
    { service: SERVICE_NAME, message: runtime.settings.greeting }.to_json
  end

  get "/metrics" do
    content_type "text/plain; version=0.0.4"
    runtime.metrics.render
  end

  get "/items" do
    limit = Golden.int_param("limit", params["limit"], 20, 1, 100)
    offset = Golden.int_param("offset", params["offset"], 0, 0, 2**31 - 1)
    Golden.page(runtime.store.list(limit, offset), limit, offset).to_json
  end

  get "/items/:id" do
    id = Golden.item_id(params["id"])
    item = runtime.store.get(id) or raise Golden::ApiError.not_found("item #{id} not found")
    item.to_json
  end

  post "/items" do
    body = Golden.json_body(request.body.read)
    raise Golden::ApiError.invalid({ field: "body", message: "must be a JSON object" }) unless body.is_a?(Hash)

    result = ITEMS.call(body)
    if result.failure?
      fields = result.errors.to_h.map do |field, messages|
        { field: field.to_s, message: Array(messages).flatten.first.to_s }
      end
      raise Golden::ApiError.invalid(*fields)
    end
    status 201
    runtime.store.create(result[:name], result[:tags] || []).to_json
  end

  if ENV["GOLDEN_TEST_ROUTES"] == "1" # the tests' routes: an unhandled error and an in-flight request
    get("/boom") { raise "secret detail" }

    get "/slow" do
      gate = ENV.fetch("GOLDEN_SLOW_GATE")
      File.write(File.join(gate, "entered"), "")
      sleep 0.05 until File.exist?(File.join(gate, "release"))
      { done: true }.to_json
    end
  end
end
