# GENERATED from golden-paths-shared/ruby/test/support/thread_dump.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# Test-only diagnostic, preloaded into every server the process tests start (RUBYOPT -r, see with_server): on SIGPWR,
# print every thread's backtrace to the server's output, then keep running. exit_status sends it when a stop overruns,
# so the failure says what each thread was waiting on. Added 2026-12-22: the c11 tracing tests hung in CI 4 runs in 26
# at "Gracefully stopping", and the output could not say why. PWR because Puma traps none of it on Linux (TERM, INT,
# HUP, USR1, USR2 are Puma's). A trap context cannot take locks, so the dump runs on a thread of its own.
Signal.trap("PWR") do
  Thread.new do
    Thread.list.each do |t|
      next if t == Thread.current

      $stderr.puts "thread-dump: thread #{t.inspect}"
      (t.backtrace || ["(no backtrace)"]).each { |line| $stderr.puts "thread-dump:   #{line}" }
    end
    $stderr.puts "thread-dump: end"
    $stderr.flush
  end
end
