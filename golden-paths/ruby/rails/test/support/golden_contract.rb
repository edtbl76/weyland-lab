# GENERATED from golden-paths-shared/ruby/test/support/golden_contract.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# Deep contract v2's test harness for the Ruby golden paths (B266): the minimal contract and C1-C8, one minitest test
# per row, against any Rack app. A path's test class defines `golden_app` (its Rack app) and `service_name`, and
# includes Golden::ContractTests; Golden::ProcessTests runs the service for real under Puma (start, refusals, drain,
# tracing). The app reads Golden.runtime, which each test replaces, so every test gets a fresh store and log.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
require "rack/mock"
require "socket"
require "tmpdir"
require "net/http"

module Golden
  # The contract's paths and the harness's fixed values, named once (Sonar ruby:S1192).
  module ContractPaths
    HEALTH = "/health"
    HELLO = "/hello"
    READY = "/ready"
    ITEMS = "/items"
    FIRST_ITEM = "/items/1"
    LOOPBACK = "127.0.0.1"
    STORE_FAILURE = "store detail: connection reset"
    # test/support/thread_dump.rb, preloaded into every server under test; its last line once a dump is complete
    THREAD_DUMP = File.expand_path("thread_dump.rb", __dir__)
    THREAD_DUMP_END = "thread-dump: end"
  end

  # A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash).
  class BrokenStore
    def open = nil
    def close = nil
    def create(*) = raise(ContractPaths::STORE_FAILURE)
    def get(*) = raise(ContractPaths::STORE_FAILURE)
    def list(*) = raise(ContractPaths::STORE_FAILURE)
  end

  # The request helpers: a fresh runtime (store, settings, log capture) and one call through the Rack app.
  module ContractHelpers
    include ContractPaths

    def fresh(store: InMemoryItemStore.new, greeting: nil)
      @lines = []
      settings = Golden.settings_from(greeting ? { "GOLDEN_GREETING" => greeting } : {})
      Golden.runtime = Runtime.new(settings: settings, store: store, log: ->(line) { @lines << line }, ready: true)
      store.open
      @app = golden_app
    end

    def call(method, path, body: nil, rid: nil)
      env = Rack::MockRequest.env_for(path, method: method, input: body || "")
      env["CONTENT_TYPE"] = "application/json" if body
      env["HTTP_X_REQUEST_ID"] = rid if rid
      status, headers, chunks = @app.call(env)
      text = +""
      chunks.each { |c| text << c }
      chunks.close if chunks.respond_to?(:close)
      [status, text.strip, headers["x-request-id"] || headers["X-Request-ID"]]
    end

    def json(text) = JSON.parse(text)
    def code(text) = json(text).dig("error", "code")
    def names_field?(text, field) = (json(text).dig("error", "fields") || []).any? { |f| f["field"] == field }
  end

  module ContractTests
    include ContractHelpers

    def test_health_is_ok
      fresh
      assert_equal([200, { "status" => "ok" }], call("GET", HEALTH).then { |s, b, _| [s, json(b)] })
    end

    def test_hello_returns_the_known_payload
      fresh
      assert_equal({ "message" => "hello, weyland", "service" => service_name }, json(call("GET", HELLO)[1]))
    end

    def test_metrics_exposes_prometheus
      fresh
      call("GET", HELLO)
      assert_includes call("GET", "/metrics")[1], "golden_hello_requests_total 1.0"
    end

    def test_c1_create_get_and_list
      fresh
      status, made, = call("POST", ITEMS, body: '{"name":"widget","tags":["a"]}')
      assert_equal [201, { "id" => 1, "name" => "widget", "tags" => ["a"] }], [status, json(made)]
      assert_equal json(made), json(call("GET", FIRST_ITEM)[1])
      assert_equal({ "items" => [json(made)], "limit" => 20, "offset" => 0 }, json(call("GET", ITEMS)[1]))
    end

    def test_c1_limit_and_offset_page_the_list
      fresh
      %w[a b c].each { |n| call("POST", ITEMS, body: { name: n }.to_json) }
      page = json(call("GET", "/items?limit=1&offset=1")[1])
      assert_equal({ "items" => [{ "id" => 2, "name" => "b", "tags" => [] }], "limit" => 1, "offset" => 1 }, page)
    end

    def test_c2_an_invalid_body_is_a_422_naming_the_field
      fresh
      [['{"name":""}', "name"], [{ name: "x" * 65 }.to_json, "name"], ['{"tags":[]}', "name"],
       ['{"name":"ok","tags":["1","2","3","4","5","6"]}', "tags"], ['{"name":"ok","tags":[1]}', "tags"],
       ['{"name":"ok","tags":"not-a-list"}', "tags"], ['{"name":1}', "name"]].each do |body, field|
        status, text, = call("POST", ITEMS, body: body)
        assert status == 422 && code(text) == "validation_failed" && names_field?(text, field),
               "#{body} -> #{status} #{text} (want 422 naming #{field})"
      end
    end

    def test_c2_an_invalid_query_or_id_is_a_422_naming_it
      fresh
      [["/items?limit=0", "limit"], ["/items?limit=101", "limit"], ["/items?offset=-1", "offset"],
       ["/items?limit=x", "limit"], ["/items/abc", "id"]].each do |path, field|
        status, text, = call("GET", path)
        assert status == 422 && names_field?(text, field), "#{path} -> #{status} #{text}"
      end
    end

    def test_c2_malformed_json_is_a_422
      fresh
      status, text, = call("POST", ITEMS, body: '{"name":')
      assert status == 422 && code(text) == "validation_failed", "#{status} #{text}"
    end

    def test_c3_an_unknown_id_is_a_404_envelope_with_the_request_id
      fresh
      status, text, = call("GET", "/items/999", rid: "rid-404")
      envelope = { "error" => { "code" => "not_found", "message" => "item 999 not found", "request_id" => "rid-404" } }
      assert_equal [404, envelope],
                   [status, json(text)]
    end

    def test_c3_an_unknown_route_is_a_404_envelope
      fresh
      status, text, = call("GET", "/nope", rid: "rid-nope")
      assert status == 404 && code(text) == "not_found" && text.include?("rid-nope"), "#{status} #{text}"
    end

    def test_c3_a_method_the_route_does_not_take_is_an_envelope
      fresh
      status, text, = call("DELETE", HEALTH, rid: "rid-method")
      assert [404, 405].include?(status) && text.include?('"request_id":"rid-method"'), "#{status} #{text}"
    end

    def test_c3_an_unhandled_error_is_a_500_that_hides_the_detail
      fresh
      status, text, = call("GET", "/boom", rid: "rid-boom")
      assert status == 500 && code(text) == "internal" && !text.include?("secret detail") && text.include?("rid-boom"),
             "#{status} #{text}"
      assert_includes @lines.join("\n"), "secret detail"
      assert_equal 200, call("GET", HEALTH)[0], "still serving"
    end

    def test_c3_a_store_failure_is_a_500_on_every_items_route
      fresh(store: BrokenStore.new)
      [["POST", ITEMS, '{"name":"x"}'], ["GET", FIRST_ITEM, nil],
       ["GET", ITEMS, nil]].each do |method, path, body|
        status, text, = call(method, path, body: body)
        assert status == 500 && code(text) == "internal" && !text.include?("store detail"),
               "#{method} #{path} -> #{status} #{text}"
      end
      assert_equal 3, @lines.join("\n").scan("store detail").size
    end

    def test_c4_the_request_id_is_echoed_or_generated
      fresh
      assert_equal "abc-123", call("GET", HEALTH, rid: "abc-123")[2]
      assert_match(/\A[0-9a-f]{32}\z/, call("GET", HEALTH)[2])
    end

    def test_c4_one_json_access_log_line_per_request
      fresh
      call("GET", "/items/42", rid: "log-rid")
      mine = @lines.select { |l| l.include?('"path":"/items/42"') }
      assert_equal 1, mine.size, mine.inspect
      assert_match(
        %r{\A\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}\z},
        mine.first
      )
    end

    def test_c5_per_route_counter_and_histogram_by_template
      fresh
      call("GET", "/items/12345")
      text = call("GET", "/metrics")[1]
      assert_includes text, 'http_requests_total{route="/items/{id}",status="404"} 1.0'
      assert_includes text, "http_request_duration_seconds_bucket{"
      refute_includes text, 'route="/items/12345"'
    end

    def test_c6_the_greeting_shapes_hello
      fresh(greeting: "hi there")
      assert_includes call("GET", HELLO)[1], "hi there"
    end

    def test_c6_an_empty_greeting_is_refused
      error = assert_raises(ArgumentError) { Golden.settings_from({ "GOLDEN_GREETING" => " " }) }
      assert_equal Golden::EMPTY_GREETING, error.message
    end

    def test_c7_the_injected_store_serves_the_routes
      store = InMemoryItemStore.new
      store.create("pre-seeded", ["di"])
      fresh(store: store)
      assert_includes call("GET", FIRST_ITEM)[1], '"name":"pre-seeded"'
    end

    def test_c8_ready_is_503_until_ready_and_closing_closes_the_store
      store = InMemoryItemStore.new
      fresh(store: store)
      assert_equal 200, call("GET", READY)[0]
      Golden.runtime.ready = false
      status, text, = call("GET", READY)
      assert status == 503 && code(text) == "not_ready", "#{status} #{text}"
      Golden.runtime.close!
      assert store.closed?
    end
  end

  # The service for real, under Puma (config/puma.rb), on a free port.
  module ProcessTests
    include ContractPaths

    def free_port
      server = TCPServer.new(LOOPBACK, 0)
      server.addr[1]
    ensure
      server&.close
    end

    # Starts Puma with env; yields the port, the pid and the output file, then makes sure the process is gone.
    def with_server(env)
      port = free_port
      out = File.join(Dir.mktmpdir, "out.log")
      command = %w[bundle exec puma -C config/puma.rb config.ru]
      preload = "#{ENV.fetch('RUBYOPT', '')} -r#{THREAD_DUMP}".strip # the hang diagnostic, test-only
      pid = Process.spawn({ "PORT" => port.to_s, "RUBYOPT" => preload }.merge(env), *command,
                          out: out, err: %i[child out], chdir: Dir.pwd)
      yield port, pid, out
    ensure
      begin
        Process.kill("KILL", pid)
        Process.wait(pid)
      rescue StandardError
        nil
      end
    end

    def get(port, path)
      Net::HTTP.start(LOOPBACK, port, open_timeout: 2, read_timeout: 30) { |h| h.get(path) }
    end

    def wait_ready(port, pid)
      120.times do
        raise "the server exited during startup" if Process.wait(pid, Process::WNOHANG)
        return true if begin
          get(port, READY).code == "200"
        rescue StandardError
          false
        end

        sleep 0.25
      end
      false
    end

    # The server's own output rides on a timeout: a stop that hangs says what it was waiting on (four CI timeouts in
    # test_c11 said nothing, 2026-12-21).
    # Ask the overrunning server for its threads' backtraces (test/support/thread_dump.rb) and return its output.
    def dump_threads(pid, out)
      Process.kill("PWR", pid)
      deadline = Time.now + 5
      sleep 0.1 until File.read(out).include?(THREAD_DUMP_END) || Time.now > deadline
      File.read(out)
    rescue Errno::ESRCH
      File.read(out)
    end

    def exit_status(pid, seconds, out)
      deadline = Time.now + seconds
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status.exitstatus if status
        raise "the server did not exit within #{seconds}s; its output:\n#{dump_threads(pid, out)}" if Time.now > deadline

        sleep 0.1
      end
    end

    # The diagnostic behind exit_status: a server under test prints every thread's backtrace on SIGPWR and keeps
    # serving, so a stop that hangs in CI names what it waits on (the c11 tests hung 4 runs in 26, 2026-12-22).
    def test_a_server_under_test_dumps_its_threads_on_sigpwr_and_keeps_serving
      with_server({}) do |port, pid, out|
        assert wait_ready(port, pid), File.read(out)
        Process.kill("PWR", pid)
        deadline = Time.now + 10
        sleep 0.1 until File.read(out).include?(THREAD_DUMP_END) || Time.now > deadline
        dump = File.read(out)
        assert_includes dump, THREAD_DUMP_END, dump
        assert_match(/thread-dump: thread .*puma/i, dump)
        assert_equal "200", get(port, READY).code, dump
      end
    end

    def test_c8_the_service_serves_until_sigterm_then_exits_0
      with_server({}) do |port, pid, out|
        assert wait_ready(port, pid), File.read(out)
        assert_includes File.read(out), '"event":"started"'
        Process.kill("TERM", pid)
        assert_equal 0, exit_status(pid, 30, out), File.read(out)
        assert_includes File.read(out), '"event":"store_closed"'
      end
    end

    def test_c6_startup_refuses_bad_configuration_and_exits_1
      [["GOLDEN_GREETING", " ", Golden::EMPTY_GREETING],
       ["GOLDEN_DATABASE_URL", "postgresql://x", "integration gems are not installed"]].each do |key, value, says|
        with_server({ key => value }) do |_port, pid, out|
          assert_equal 1, exit_status(pid, 60, out), "#{key}=#{value.inspect}: #{File.read(out)}"
          assert_includes File.read(out), says
        end
      end
    end

    def test_c8_sigterm_drains_an_in_flight_request_before_the_store_closes
      gate = Dir.mktmpdir
      with_server({ "GOLDEN_TEST_ROUTES" => "1", "GOLDEN_SLOW_GATE" => gate }) do |port, pid, out|
        assert wait_ready(port, pid), File.read(out)
        in_flight = Thread.new { get(port, "/slow") }
        200.times { File.exist?(File.join(gate, "entered")) ? break : sleep(0.05) }
        assert File.exist?(File.join(gate, "entered")), "the slow request never reached its handler"
        Process.kill("TERM", pid)
        sleep 0.5
        refute_includes File.read(out), "store_closed", "the store closed while a request was in flight"
        File.write(File.join(gate, "release"), "")
        response = in_flight.value
        assert_equal ["200", '{"done":true}'], [response.code, response.body.strip]
        assert_equal 0, exit_status(pid, 30, out), File.read(out)
        assert_includes File.read(out), "store_closed"
      end
    end

    def test_c11_a_request_exports_a_server_span_over_otlp_http
      received = Queue.new
      listener = TCPServer.new(LOOPBACK, 0)
      receiver = Thread.new do
        loop do
          client = listener.accept
          head = +""
          head << client.readpartial(65_536) until head.include?("\r\n\r\n")
          header, body = head.split("\r\n\r\n", 2)
          length = header[/content-length:\s*(\d+)/i, 1].to_i
          body << client.readpartial(65_536) while body.bytesize < length
          client.write("HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n")
          client.close
          received << body if header.include?("/v1/traces")
        end
      end
      endpoint = "http://127.0.0.1:#{listener.addr[1]}"
      with_server({ "OTEL_EXPORTER_OTLP_ENDPOINT" => endpoint }) do |port, pid, out|
        assert wait_ready(port, pid), File.read(out)
        assert_equal "200", get(port, HEALTH).code
        Process.kill("TERM", pid) # shutting down flushes the span
        assert_equal 0, exit_status(pid, 30, out), File.read(out)
        body = Timeout.timeout(20) { received.pop }
        assert_includes body, service_name
        assert_match(%r{GET /health}, body)
      end
    ensure
      receiver&.kill
      listener&.close
    end

    # A collector that accepts the connection and never answers must not hold up the stop: the trace flush on exit is
    # bounded (Golden::TRACING_SHUTDOWN_SECONDS), so the service still exits 0 well inside a Kubernetes grace period.
    def test_c11_a_collector_that_never_answers_does_not_hold_up_shutdown
      listener = TCPServer.new(LOOPBACK, 0)
      held = Queue.new
      acceptor = Thread.new { loop { held << listener.accept } } # accepts, reads nothing, never answers
      endpoint = "http://127.0.0.1:#{listener.addr[1]}"
      with_server({ "OTEL_EXPORTER_OTLP_ENDPOINT" => endpoint }) do |port, pid, out|
        assert wait_ready(port, pid), File.read(out)
        assert_equal "200", get(port, HEALTH).code
        stopped_at = Time.now
        Process.kill("TERM", pid)
        assert_equal 0, exit_status(pid, 30, out), File.read(out)
        waited = Time.now - stopped_at
        assert_operator waited, :<, 8, "the stop waited #{waited.round(1)}s on a collector that never answers"
      end
    ensure
      acceptor&.kill
      held.size.times { held.pop.close }
      listener&.close
    end
  end
end
