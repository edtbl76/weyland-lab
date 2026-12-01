# frozen_string_literal: true

require_relative "boot"

require "rails"
require "active_model/railtie"
require "action_controller/railtie"
require_relative "../lib/golden"
# C11: the Rack tracing middleware has to be in the stack before the app initializes. ActionPack's Railtie would put it
# there, but only if its file is loaded before boot, and it loads only when the instrumentation installs (in the
# initializer: too late). So the stack gets it here; until the SDK is configured it traces into a no-op proxy.
require "opentelemetry/common" # the Rack middleware uses it, and loads before the SDK would require it
require "opentelemetry/instrumentation/rack"
require "opentelemetry/instrumentation/rails"

# Golden path — Ruby / Rails 8, API only (B160; deep contract v2, B266). No Active Record: the store is the shared
# Golden store (owner decision 2026-11-30: one adapter for both Ruby paths).
module GoldenRails
  # The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token); defined here so the
  # initializers, which run before the controllers load, can name the service.
  SERVICE_NAME = "golden-ruby-rails"

  class Application < Rails::Application
    config.load_defaults 8.0
    config.api_only = true
    config.eager_load = false
    config.logger = ActiveSupport::Logger.new($stdout)
    config.log_level = :warn # the access log is Golden's one JSON line per request
    config.secret_key_base = "golden-rails-lab-canary-not-a-secret"
    config.hosts.clear
    # C4 + C5: the request id, access line and metrics wrap the whole stack, so they see every final status
    config.middleware.insert_before 0, Golden::Middleware
    OpenTelemetry::Instrumentation::Rack::Instrumentation.instance.install({})
    config.middleware.insert_before 0, *OpenTelemetry::Instrumentation::Rack::Instrumentation.instance.middleware_args
  end
end
