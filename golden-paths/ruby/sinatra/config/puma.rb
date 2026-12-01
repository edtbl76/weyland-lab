# GENERATED from golden-paths-shared/ruby/config/puma.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C8 for the Ruby golden paths (B266): Puma in single mode. The rackup (config.ru) builds Golden.runtime at boot (an
# invalid env stops the process there); once Puma has booted (it listens; /ready is 503 until now) the store opens.
# On SIGTERM the service stops being ready, Puma drains in-flight requests (drain_on_shutdown, at most
# force_shutdown_after seconds), and only then does the store close.
#
# Puma 7's hook names mislead: `after_stopped` fires as the graceful stop BEGINS (Launcher#do_graceful_stop fires it,
# then drains), so it is where the service stops being ready; the store closes in an at_exit, which runs once Puma has
# returned from the drain. raise_exception_on_sigterm false: a clean stop exits 0, not with a re-raised SIGTERM.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
bind "tcp://0.0.0.0:#{ENV.fetch('PORT', '8080')}"
workers 0
threads 1, 5
drain_on_shutdown
force_shutdown_after 20
raise_exception_on_sigterm false
log_requests false

after_booted do
  begin
    Golden.runtime.open!
  rescue StandardError => e
    warn "store failed to open: #{e.message}"
    exit!(1) # a store that cannot open fails startup
  end
  at_exit { Golden.runtime.close! } # after Puma's drain
end

after_stopped do
  Golden.runtime.draining! # the graceful stop begins: stop being ready, then Puma drains
end
