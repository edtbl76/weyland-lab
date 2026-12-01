# GENERATED from golden-paths-shared/ruby/lib/golden/runtime.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C6 + C7 + C8: the process's runtime. Built at boot from the env (settings validated, the store chosen), opened once
# Puma has booted (/ready is 503 until then) and closed after Puma's drain (config/puma.rb's hooks).
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
module Golden
  class Runtime
    attr_reader :settings, :store, :metrics, :log

    def initialize(settings:, store:, log: ->(line) { $stdout.puts(line) }, ready: false)
      @settings = settings
      @store = store
      @metrics = Metrics.new
      @log = log
      @ready = ready
    end

    # The runtime the env asks for; an invalid env stops the process before it serves (fail closed).
    def self.from_env(env, service)
      runtime = new(settings: Golden.settings_from(env), store: Golden.store_from_env(env))
      $stdout.sync = true
      runtime.log.call({ event: "started", service: service, addr: "0.0.0.0:#{env.fetch('PORT', '8080')}" }.to_json)
      runtime
    rescue ArgumentError => e
      warn "#{service} failed to start: #{e.message}"
      exit 1
    end

    def ready? = @ready

    attr_writer :ready

    # After the server listens: open the store, then become ready.
    def open!
      @store.open
      @ready = true
    end

    # On SIGTERM: stop being ready (Puma drains in-flight requests), then close the store.
    def draining!
      @ready = false
    end

    def close!
      @ready = false
      @store.close
      @log.call({ event: "store_closed" }.to_json)
    end
  end
end
