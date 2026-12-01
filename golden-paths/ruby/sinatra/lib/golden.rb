# GENERATED from golden-paths-shared/ruby/lib/golden.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# Deep contract v2's framework-neutral half for the Ruby golden paths (B266): the item store (C7), validated settings
# (C6), the error envelope (C3), the request id and access-log line plus a Rack middleware (C4), per-route metrics (C5)
# and tracing (C11). Rails and Sinatra each do routing, validation and errors in their own idiom and share this.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
require "json"
require "securerandom"
require_relative "golden/store"
require_relative "golden/http"
require_relative "golden/metrics"
require_relative "golden/runtime"
require_relative "golden/middleware"
require_relative "golden/tracing"

module Golden
  DEFAULT_GREETING = "hello, weyland"
  EMPTY_GREETING = "GOLDEN_GREETING must not be empty"
  WITHOUT_BACKENDS = "GOLDEN_DATABASE_URL is set but the integration gems are not installed: " \
                     "bundle with BUNDLE_WITH=integration"

  Settings = Struct.new(:greeting, keyword_init: true)

  # C6: read and VALIDATED once, at startup, so a bad value stops the service before it serves.
  def self.settings_from(env)
    greeting = env.fetch("GOLDEN_GREETING", DEFAULT_GREETING)
    raise ArgumentError, EMPTY_GREETING if greeting.strip.empty?

    Settings.new(greeting: greeting)
  end

  # C7: the store the env asks for. Without the integration gems a configured backend is a startup failure, never a
  # silent fallback to memory.
  def self.store_from_env(env)
    return InMemoryItemStore.new if env.fetch("GOLDEN_DATABASE_URL", "").empty?

    begin
      require_relative "golden/backends"
    rescue LoadError
      raise ArgumentError, WITHOUT_BACKENDS
    end
    Backends.compose(env)
  end

  class << self
    # The process's runtime (the store, settings, metrics, readiness and log), built at boot; the tests replace it.
    attr_accessor :runtime
  end
end
