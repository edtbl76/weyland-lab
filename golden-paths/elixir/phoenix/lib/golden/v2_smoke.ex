# GENERATED from golden-paths-shared/elixir/lib/golden/v2_smoke.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# The deep contract v2 smoke sequence (B267; the Elixir twin of v2_smoke.py), run inside the release image:
#   bin/<app> eval 'Golden.V2Smoke.main(["bin/<app>", "start"])'
# starts the server, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope ->
# X-Request-ID echo. Raw HTTP/1.1 over :gen_tcp (no client in the release). Halts 0 every step held, 1 otherwise.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.V2Smoke do
  @moduledoc false

  def main([cmd | args]) do
    port = String.to_integer(System.get_env("PORT", "8080"))
    server = Port.open({:spawn_executable, System.find_executable(cmd) || Path.expand(cmd)}, [:exit_status, args: args])
    problem = wait(server, port, 120)
    {:os_pid, os_pid} = Port.info(server, :os_pid)
    # the shell's builtin kill: the slim runtime image has no /bin/kill (procps)
    System.cmd("sh", ["-c", "kill -TERM #{os_pid}"])
    receive do
      {^server, {:exit_status, _}} -> :ok
    after
      40_000 -> :ok
    end

    # a release's standard output is not set to Unicode by default (the em dash printed as \x{2014})
    :io.setopts(:standard_io, encoding: :unicode)

    if problem do
      IO.puts(:stderr, "SMOKE FAIL: #{problem}")
      System.halt(1)
    else
      IO.puts("SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence")
      System.halt(0)
    end
  end

  defp wait(_server, _port, 0), do: "/ready never became ready"

  defp wait(server, port, tries) do
    receive do
      {^server, {:exit_status, _}} -> "server exited during startup"
    after
      0 ->
        if match?({200, _, _}, call(port, "GET", "/ready")),
          do: sequence(port),
          else: (Process.sleep(500) && wait(server, port, tries - 1))
    end
  end

  defp sequence(port) do
    with {:hello, {200, t, _}} <- {:hello, call(port, "GET", "/hello")},
         true <- Jason.decode!(t)["message"] == "hello, weyland" || {:hello, t},
         {:create, {201, made, _}} <- {:create, call(port, "POST", "/items", ~s({"name":"smoke","tags":["v2"]}))},
         item = Jason.decode!(made),
         {:get, {200, got, _}} <- {:get, call(port, "GET", "/items/#{item["id"]}")},
         true <- Jason.decode!(got) == item || {:get, got},
         {:list, {200, page, _}} <- {:list, call(port, "GET", "/items?limit=100")},
         true <- item in Jason.decode!(page)["items"] || {:list, page},
         {:not_found, {404, nf, _}} <- {:not_found, call(port, "GET", "/items/999999999")},
         true <- code(nf) == "not_found" || {:not_found, nf},
         {:invalid, {422, inv, _}} <- {:invalid, call(port, "POST", "/items", ~s({"name":""}))},
         true <- code(inv) == "validation_failed" || {:invalid, inv},
         {_, _, "smoke-rid"} <- call(port, "GET", "/health", nil, "smoke-rid") do
      nil
    else
      {step, detail} -> "#{step} failed: #{inspect(detail)}"
      other -> "X-Request-ID was not echoed: #{inspect(other)}"
    end
  end

  defp code(text), do: get_in(Jason.decode!(text), ["error", "code"])

  defp call(port, method, path, body \\ nil, rid \\ nil) do
    {:ok, s} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 2_000)
    headers = "host: localhost\r\nconnection: close\r\ncontent-type: application/json\r\n" <>
      if(rid, do: "x-request-id: #{rid}\r\n", else: "") <> "content-length: #{byte_size(body || "")}\r\n"
    :ok = :gen_tcp.send(s, "#{method} #{path} HTTP/1.1\r\n#{headers}\r\n#{body}")
    answer = recv_all(s, "")
    :gen_tcp.close(s)
    [head, rest] = String.split(answer, "\r\n\r\n", parts: 2)
    [_, status | _] = String.split(head, " ", parts: 3)
    echoed = Regex.run(~r/x-request-id:\s*(\S+)/i, head, capture: :all_but_first)
    {String.to_integer(status), String.trim(rest), echoed && hd(echoed)}
  rescue
    _ -> {0, "", nil}
  catch
    _, _ -> {0, "", nil}
  end

  defp recv_all(s, acc) do
    case :gen_tcp.recv(s, 0, 5_000) do
      {:ok, data} -> recv_all(s, acc <> data)
      {:error, _} -> acc
    end
  end
end
