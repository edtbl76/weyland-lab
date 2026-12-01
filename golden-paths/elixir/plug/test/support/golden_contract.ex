# GENERATED from golden-paths-shared/elixir/test/support/golden_contract.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# Deep contract v2's test harness for the Elixir golden paths (B267): the minimal contract and C1-C8, one ExUnit test
# per row, against the path's REAL plug in-process, and Golden.ProcessTests for the service run for real (`mix run`):
# start and SIGTERM, the startup refusals, the drain and an exported span. A path's test module does
#
#     use Golden.ContractTests, app: GoldenPlug.Router, service: "golden-elixir-plug"
#
# Each test installs a fresh runtime (store, settings, metrics, log capture), so the rows never share state.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
#
# The two `quote` blocks are long by design: each GENERATES a path's whole contract (one test per row).
# credo:disable-for-this-file Credo.Check.Refactor.LongQuoteBlocks
defmodule Golden.BrokenStore do
  @moduledoc "A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash)."
  @behaviour Golden.ItemStore
  @failure "store detail: connection reset"
  @impl true
  def open(_), do: :ok
  @impl true
  def close(_), do: :ok
  @impl true
  def create(_, _, _), do: raise(@failure)
  @impl true
  def get(_, _), do: raise(@failure)
  @impl true
  def list(_, _, _), do: raise(@failure)
end

defmodule Golden.ContractHelpers do
  @moduledoc "One call through the app in-process, and a fresh runtime per test."
  import Plug.Test
  import Plug.Conn

  @doc "Installs a fresh runtime whose log lines go to the calling test's process; returns it."
  def fresh(opts \\ []) do
    me = self()
    env = Keyword.get(opts, :env, %{})
    store = Keyword.get_lazy(opts, :store, fn -> Golden.InMemoryStore.new() end)
    runtime = Golden.Runtime.new(Golden.Settings.from_env(env), store, fn line -> send(me, {:golden_log, line}) end)
    Golden.Runtime.open(runtime)
    Golden.Runtime.install(runtime)
    runtime
  end

  @doc "The log lines the runtime has written so far."
  def lines, do: collect([])

  defp collect(acc) do
    receive do
      {:golden_log, line} -> collect([line | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc "{status, body, x-request-id} for one request through the app (an error the app re-raises after sending too)."
  def call(app, method, path, opts \\ []) do
    conn =
      conn(method, path, Keyword.get(opts, :body))
      |> then(fn c -> if opts[:body], do: put_req_header(c, "content-type", "application/json"), else: c end)
      |> then(fn c -> if opts[:rid], do: put_req_header(c, "x-request-id", opts[:rid]), else: c end)

    try do
      done = app.call(conn, app.init([]))
      {done.status, String.trim(done.resp_body), done |> get_resp_header("x-request-id") |> List.first()}
    rescue
      _ ->
        # Plug.ErrorHandler and Phoenix's render_errors send the response, then re-raise: read what was sent.
        {status, headers, body} = sent_resp(conn)
        rid = Enum.find_value(headers, fn {k, v} -> if k == "x-request-id", do: v end)
        {status, String.trim(body), rid}
    end
  end

  def json(text), do: Jason.decode!(text)
  def code(text), do: get_in(Jason.decode!(text), ["error", "code"])

  def names_field?(text, field) do
    text |> Jason.decode!() |> get_in(["error", "fields"]) |> List.wrap() |> Enum.any?(&(&1["field"] == field))
  end
end

defmodule Golden.ContractTests do
  @moduledoc false
  defmacro __using__(opts) do
    quote bind_quoted: [app: opts[:app], service: opts[:service]] do
      use ExUnit.Case, async: false
      import Golden.ContractHelpers

      @app app
      @service service
      defp req(method, path, opts \\ []), do: call(@app, method, path, opts)

      test "the minimal contract: /health, /hello and /metrics" do
        fresh()
        assert {200, ~s({"status":"ok"}), _} = req(:get, "/health")
        assert json(elem(req(:get, "/hello"), 1)) == %{"service" => @service, "message" => "hello, weyland"}
        assert elem(req(:get, "/metrics"), 1) =~ "golden_hello_requests_total 1"
      end

      test "C1: create, get and list" do
        fresh()
        {status, made, _} = req(:post, "/items", body: ~s({"name":"widget","tags":["a"]}))
        assert {status, json(made)} == {201, %{"id" => 1, "name" => "widget", "tags" => ["a"]}}
        assert json(elem(req(:get, "/items/1"), 1)) == json(made)
        assert json(elem(req(:get, "/items"), 1)) == %{"items" => [json(made)], "limit" => 20, "offset" => 0}
      end

      test "C1: limit and offset page the list" do
        fresh()
        for name <- ~w(a b c), do: req(:post, "/items", body: Jason.encode!(%{name: name}))

        assert json(elem(req(:get, "/items?limit=1&offset=1"), 1)) ==
                 %{"items" => [%{"id" => 2, "name" => "b", "tags" => []}], "limit" => 1, "offset" => 1}
      end

      test "C2: an invalid body is a 422 naming the field" do
        fresh()

        for {body, field} <- [
              {~s({"name":""}), "name"},
              {Jason.encode!(%{name: String.duplicate("x", 65)}), "name"},
              {~s({"tags":[]}), "name"},
              {~s({"name":"ok","tags":["1","2","3","4","5","6"]}), "tags"},
              {~s({"name":"ok","tags":[1]}), "tags"},
              {~s({"name":"ok","tags":"not-a-list"}), "tags"},
              {~s({"name":1}), "name"}
            ] do
          {status, text, _} = req(:post, "/items", body: body)

          assert status == 422 and code(text) == "validation_failed" and names_field?(text, field),
                 "#{body} -> #{status} #{text} (want 422 naming #{field})"
        end
      end

      test "C2: an invalid query or id is a 422 naming it" do
        fresh()

        for {path, field} <- [
              {"/items?limit=0", "limit"},
              {"/items?limit=101", "limit"},
              {"/items?offset=-1", "offset"},
              {"/items?limit=x", "limit"},
              {"/items/abc", "id"}
            ] do
          {status, text, _} = req(:get, path)
          assert status == 422 and names_field?(text, field), "#{path} -> #{status} #{text}"
        end
      end

      test "C2: malformed JSON is a 422" do
        fresh()
        {status, text, _} = req(:post, "/items", body: ~s({"name":))
        assert status == 422 and code(text) == "validation_failed", "#{status} #{text}"
      end

      test "C3: an unknown id is a 404 envelope with the request id" do
        fresh()
        {status, text, _} = req(:get, "/items/999", rid: "rid-404")

        assert {status, json(text)} ==
                 {404,
                  %{"error" => %{"code" => "not_found", "message" => "item 999 not found", "request_id" => "rid-404"}}}
      end

      test "C3: an unknown route is a 404 envelope" do
        fresh()
        {status, text, _} = req(:get, "/nope", rid: "rid-nope")
        assert status == 404 and code(text) == "not_found" and text =~ "rid-nope", "#{status} #{text}"
      end

      test "C3: a method the route does not take is an envelope" do
        fresh()
        {status, text, _} = req(:delete, "/health", rid: "rid-method")
        assert status in [404, 405] and text =~ ~s("request_id":"rid-method"), "#{status} #{text}"
      end

      test "C3: an unhandled error is a 500 that hides the detail" do
        fresh()
        {status, text, _} = req(:get, "/boom", rid: "rid-boom")

        assert status == 500 and code(text) == "internal" and not (text =~ "secret detail") and text =~ "rid-boom",
               "#{status} #{text}"

        assert Enum.join(lines(), "\n") =~ "secret detail"
        assert elem(req(:get, "/health"), 0) == 200, "still serving"
      end

      test "C3: a store failure is a 500 on every items route" do
        fresh(store: {Golden.BrokenStore, nil})

        routes = [{:post, "/items", ~s({"name":"x"})}, {:get, "/items/1", nil}, {:get, "/items", nil}]

        for {method, path, body} <- routes do
          {status, text, _} = req(method, path, body: body)

          assert status == 500 and code(text) == "internal" and not (text =~ "store detail"),
                 "#{method} #{path} -> #{status} #{text}"
        end

        assert lines() |> Enum.join("\n") |> String.split("store detail") |> length() == 4
      end

      test "C4: the request id is echoed or generated" do
        fresh()
        assert elem(req(:get, "/health", rid: "abc-123"), 2) == "abc-123"
        assert elem(req(:get, "/health"), 2) =~ ~r/\A[0-9a-f]{32}\z/
      end

      test "C4: one JSON access-log line per request" do
        fresh()
        req(:get, "/items/42", rid: "log-rid")
        mine = Enum.filter(lines(), &(&1 =~ ~s("path":"/items/42")))
        assert length(mine) == 1, inspect(mine)

        assert hd(mine) =~
                 ~r/\A\{"method":"GET","path":"\/items\/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}\z/
      end

      test "C5: per-route counter and histogram by template" do
        fresh()
        req(:get, "/items/12345")
        text = elem(req(:get, "/metrics"), 1)
        assert text =~ ~s(http_requests_total{route="/items/{id}",status="404"} 1)
        assert text =~ "http_request_duration_seconds_bucket{"
        refute text =~ ~s(route="/items/12345")
      end

      test "C6: the greeting shapes /hello, and an empty one is refused" do
        fresh(env: %{"GOLDEN_GREETING" => "hi there"})
        assert elem(req(:get, "/hello"), 1) =~ "hi there"

        assert_raise ArgumentError, Golden.Settings.empty_greeting(), fn ->
          Golden.Settings.from_env(%{"GOLDEN_GREETING" => " "})
        end
      end

      test "C6: a backend without the integration packages is refused" do
        if Golden.Stores.missing_backends() == [] do
          flunk("the unit lane must run WITHOUT the integration packages (they never reach a release)")
        end

        assert_raise ArgumentError, ~r/#{Golden.Stores.without_backends()}/, fn ->
          Golden.Stores.from_env(%{"GOLDEN_DATABASE_URL" => "postgresql://x"})
        end
      end

      test "C7: the injected store serves the routes" do
        store = Golden.InMemoryStore.new()
        Golden.ItemStore.create(store, "pre-seeded", ["di"])
        fresh(store: store)
        assert elem(req(:get, "/items/1"), 1) =~ ~s("name":"pre-seeded")
      end

      test "C8: /ready is 503 once draining, and closing closes the store" do
        store = Golden.InMemoryStore.new()
        runtime = fresh(store: store)
        assert elem(req(:get, "/ready"), 0) == 200
        Golden.Runtime.draining(runtime)
        {status, text, _} = req(:get, "/ready")
        assert status == 503 and code(text) == "not_ready", "#{status} #{text}"
        Golden.Runtime.close(runtime)
        assert Golden.InMemoryStore.closed?(store)
      end
    end
  end
end

defmodule Golden.ProcessTests do
  @moduledoc false
  # The service for real: `mix run --no-halt` in the path (the test build, no compile), a free port, and the switch that
  # makes the test build serve (PHX_SERVER for Phoenix, GOLDEN_SERVE for Plug). The BEAM takes SIGTERM as a graceful
  # stop (init:stop/0), so these are the release's own semantics.
  defmacro __using__(opts) do
    quote bind_quoted: [service: opts[:service]] do
      use ExUnit.Case, async: false
      @service service

      defp free_port do
        {:ok, socket} = :gen_tcp.listen(0, [])
        {:ok, port} = :inet.port(socket)
        :gen_tcp.close(socket)
        port
      end

      # Starts the service; yields {port, os_pid, out_file}; makes sure the process is gone afterwards.
      defp with_server(env, fun) do
        port = free_port()
        out = Path.join(System.tmp_dir!(), "golden-#{System.unique_integer([:positive])}.log")
        mix = System.find_executable("mix")
        serve = [{"PHX_SERVER", "true"}, {"GOLDEN_SERVE", "1"}, {"MIX_ENV", "test"}]
        vars = [{"PORT", "#{port}"} | serve] ++ Enum.to_list(env)
        # Erlang's {:spawn, cmd} runs `exec cmd` itself, so the BEAM it starts is the pid that gets the signals.
        cmd = "#{mix} run --no-halt --no-compile --no-deps-check > #{out} 2>&1"
        p = Port.open({:spawn, cmd}, [:exit_status, env: Enum.map(vars, fn {k, v} -> {~c"#{k}", ~c"#{v}"} end)])
        {:os_pid, os_pid} = Port.info(p, :os_pid)

        try do
          fun.(port, {p, os_pid}, out)
        after
          System.cmd("kill", ["-KILL", "#{os_pid}"], stderr_to_stdout: true)
        end
      end

      defp get(port, path) do
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 2_000)
        :ok = :gen_tcp.send(socket, "GET #{path} HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n")
        answer = read_all(socket, "")
        :gen_tcp.close(socket)
        [head, body] = String.split(answer, "\r\n\r\n", parts: 2)
        [_, status | _] = String.split(head, " ", parts: 3)
        {String.to_integer(status), String.trim(body)}
      rescue
        _ -> {0, ""}
      catch
        _, _ -> {0, ""}
      end

      defp read_all(socket, acc) do
        case :gen_tcp.recv(socket, 0, 60_000) do
          {:ok, data} -> read_all(socket, acc <> data)
          {:error, :closed} -> acc
        end
      end

      defp wait_ready(port, {p, _}) do
        Enum.reduce_while(1..240, false, fn _, _ ->
          receive do
            {^p, {:exit_status, s}} -> raise "the server exited during startup (#{s})"
          after
            0 -> :ok
          end

          if elem(get(port, "/ready"), 0) == 200, do: {:halt, true}, else: (Process.sleep(250) && {:cont, false})
        end)
      end

      defp exit_status({p, _}, seconds) do
        receive do
          {^p, {:exit_status, s}} -> s
        after
          seconds * 1000 -> raise "the server did not exit within #{seconds}s"
        end
      end

      defp term({_, os_pid}), do: System.cmd("kill", ["-TERM", "#{os_pid}"])

      @tag timeout: 120_000
      test "C8: the service serves until SIGTERM, then exits 0" do
        with_server(%{}, fn port, proc, out ->
          assert wait_ready(port, proc), File.read!(out)
          assert File.read!(out) =~ ~s("event":"started")
          term(proc)
          assert exit_status(proc, 40) == 0, File.read!(out)
          assert File.read!(out) =~ ~s("event":"store_closed")
        end)
      end

      @tag timeout: 180_000
      test "C6: startup refuses bad configuration and exits non-zero" do
        for {key, value, says} <- [
              {"GOLDEN_GREETING", " ", Golden.Settings.empty_greeting()},
              {"GOLDEN_DATABASE_URL", "postgresql://x", Golden.Stores.without_backends()}
            ] do
          with_server(%{key => value}, fn _port, proc, out ->
            assert exit_status(proc, 60) != 0, "#{key}=#{inspect(value)}: #{File.read!(out)}"
            assert File.read!(out) =~ says
          end)
        end
      end

      @tag timeout: 120_000
      test "C8: SIGTERM drains an in-flight request before the store closes" do
        gate = Path.join(System.tmp_dir!(), "gate-#{System.unique_integer([:positive])}")
        File.mkdir_p!(gate)

        with_server(%{"GOLDEN_TEST_ROUTES" => "1", "GOLDEN_SLOW_GATE" => gate}, fn port, proc, out ->
          assert wait_ready(port, proc), File.read!(out)
          in_flight = Task.async(fn -> get(port, "/slow") end)
          assert wait_file(Path.join(gate, "entered"), 200), "the slow request never reached its handler"
          term(proc)
          Process.sleep(500)
          refute File.read!(out) =~ "store_closed", "the store closed while a request was in flight"
          File.write!(Path.join(gate, "release"), "")
          assert Task.await(in_flight, 30_000) == {200, ~s({"done":true})}
          assert exit_status(proc, 40) == 0, File.read!(out)
          assert File.read!(out) =~ "store_closed"
        end)
      end

      @tag timeout: 120_000
      test "C11: a request exports a server span over OTLP/HTTP" do
        me = self()
        {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
        {:ok, receiver_port} = :inet.port(listen)
        receiver = spawn_link(fn -> receive_spans(listen, me) end)

        with_server(%{"OTEL_EXPORTER_OTLP_ENDPOINT" => "http://127.0.0.1:#{receiver_port}"}, fn port, proc, out ->
          assert wait_ready(port, proc), File.read!(out)
          assert elem(get(port, "/health"), 0) == 200
          term(proc)
          assert exit_status(proc, 40) == 0, File.read!(out)
          body = receive_until(&(&1 =~ "GET /health"), 20_000)
          assert body =~ @service, File.read!(out)
          assert body =~ "GET /health"
        end)

        Process.unlink(receiver)
        Process.exit(receiver, :kill)
      end

      defp wait_file(_file, 0), do: false

      defp wait_file(file, tries) do
        File.exists?(file) or (Process.sleep(50) && wait_file(file, tries - 1))
      end

      defp receive_until(pred, ms, acc \\ "") do
        receive do
          {:span_body, b} -> if pred.(acc <> b), do: acc <> b, else: receive_until(pred, ms, acc <> b)
        after
          ms -> acc
        end
      end

      defp receive_spans(listen, owner) do
        {:ok, client} = :gen_tcp.accept(listen)
        {head, body} = read_request(client, "")
        :gen_tcp.send(client, "HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n")
        :gen_tcp.close(client)
        if head =~ "/v1/traces", do: send(owner, {:span_body, body})
        receive_spans(listen, owner)
      end

      defp read_request(client, acc) do
        case String.split(acc, "\r\n\r\n", parts: 2) do
          [head, body] ->
            length = case Regex.run(~r/content-length:\s*(\d+)/i, head) do
              [_, n] -> String.to_integer(n)
              _ -> 0
            end
            read_body(client, head, body, length)

          _ ->
            {:ok, data} = :gen_tcp.recv(client, 0, 10_000)
            read_request(client, acc <> data)
        end
      end

      defp read_body(_client, head, body, length) when byte_size(body) >= length, do: {head, body}

      defp read_body(client, head, body, length) do
        {:ok, data} = :gen_tcp.recv(client, 0, 10_000)
        read_body(client, head, body <> data, length)
      end
    end
  end
end

defmodule Golden.BackendSettings do
  @moduledoc "The integration tier's settings: a missing one FAILS the test, never passes it (B267)."
  @required ~w(GOLDEN_DATABASE_URL GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT GOLDEN_S3_ACCESS_KEY
               GOLDEN_S3_SECRET_KEY)

  def setting(key) do
    missing = Enum.filter(@required, &(System.get_env(&1, "") == ""))

    if missing != [] do
      ExUnit.Assertions.flunk(
        "integration tier: backend settings missing #{Enum.join(missing, ", ")}; " <>
          "refusing to run (an unchecked backend is never 'passed')"
      )
    end

    System.fetch_env!(key)
  end

  def database, do: setting("GOLDEN_DATABASE_URL")
end

defmodule Golden.ApiPostgresTests do
  @moduledoc """
  The path's own API on Postgres (B267): an item created through the API is read back through a NEW runtime on a NEW
  connection, so the API is on the database, not on memory. A path does `use Golden.ApiPostgresTests, app: ...`.
  """
  defmacro __using__(opts) do
    quote bind_quoted: [app: opts[:app]] do
      use ExUnit.Case, async: false
      import Golden.ContractHelpers
      import Golden.BackendSettings
      alias Golden.Backends.PostgresStore

      @app app

      test "the API on Postgres" do
        first = fresh(store: PostgresStore.new(database()))
        {status, made, _} = call(@app, :post, "/items", body: ~s({"name":"api-postgres","tags":["it"]}))
        assert status == 201, made
        Golden.Runtime.close(first)
        second = fresh(store: PostgresStore.new(database()))
        {status, got, _} = call(@app, :get, "/items/#{json(made)["id"]}")
        assert {status, json(got)} == {200, json(made)}
        Golden.Runtime.close(second)
      end
    end
  end
end
