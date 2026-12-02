# Deep contract v2 (B268) for the Julia / Oxygen golden path. Two halves:
#
#   "contract"  the minimal contract and C1-C8 + C10 in-process, through Oxygen's own request path
#               (`OxygenGolden.handle` = `Oxygen.internalrequest` with this path's middleware): every row, each test
#               on a freshly installed runtime (store, settings, metrics, captured log).
#   "for real"  `julia --project main.jl` as a child process: start and graceful stop (SIGUSR2, the image's
#               STOPSIGNAL), the startup refusals (C6) and the drain (C8).
#
# Selfcheck (`GOLDEN_SELFCHECK=1 Pkg.test()`): a deliberately failing test also runs, so the lane is proven to
# propagate a failure. C11 is a recorded skip for Julia (owner, 2026-12-01).
using Test
using OxygenGolden
using HTTP
using JSON3
using Sockets

const OG = OxygenGolden
selfcheck = get(ENV, "GOLDEN_SELFCHECK", "") == "1" || ("selfcheck" in ARGS)

# A fresh runtime, installed, with its log captured.
function fresh(; env = Dict{String,String}(), store = OG.MemoryStore())
    lines = String[]
    rt = OG.Runtime(OG.settings_from_env(env), store; log = line -> push!(lines, line))
    OG.install!(rt; test_routes = true)
    OG.open!(rt)
    return rt, lines
end

# One request through the handler: (status, decoded body or raw text, response, raw body).
function call(method, target, body = ""; rid = nothing)
    headers = rid === nothing ? Pair{String,String}[] : ["X-Request-ID" => rid]
    resp = OG.handle(HTTP.Request(method, target, headers, body))
    raw = String(copy(resp.body))
    decoded = try
        JSON3.read(raw)
    catch
        raw
    end
    return resp.status, decoded, resp, raw
end

code(b) = b isa JSON3.Object && haskey(b, :error) ? b.error.code : nothing
names_field(b, f) =
    b isa JSON3.Object &&
    haskey(b, :error) &&
    haskey(b.error, :fields) &&
    any(x -> x.field == f, b.error.fields)

# A store whose every call fails (C3): the detail must reach the log, never the client.
struct BrokenStore <: OG.AbstractStore end
OG.create!(::BrokenStore, name, tags) = error("store detail: connection reset")
OG.get_item(::BrokenStore, id) = error("store detail: connection reset")
OG.list_items(::BrokenStore, limit, offset) = error("store detail: connection reset")

@testset "contract" begin
    @testset "the minimal contract: /health, /hello and /metrics" begin
        fresh()
        @test call("GET", "/health")[1:2] == (200, JSON3.read("""{"status":"ok"}"""))
        _, b = call("GET", "/hello")
        @test b.service == "golden-julia-oxygen" && b.message == "hello, weyland"
        @test OG.SERVICE_NAME == "golden-julia-oxygen"
        @test occursin("\ngolden_hello_requests_total 1\n", call("GET", "/metrics")[4])
    end

    @testset "C1: create, get and list" begin
        fresh()
        s, made = call("POST", "/items", """{"name":"widget","tags":["a"]}""")
        @test s == 201 &&
              made.id == 1 &&
              made.name == "widget" &&
              collect(made.tags) == ["a"]
        @test call("GET", "/items/1")[2] == made
        _, page = call("GET", "/items")
        @test page.limit == 20 &&
              page.offset == 0 &&
              length(page.items) == 1 &&
              page.items[1] == made
    end

    @testset "C1: limit and offset page the list" begin
        fresh()
        for n in ("a", "b", "c")
            call("POST", "/items", JSON3.write(Dict("name" => n)))
        end
        _, page, _, raw = call("GET", "/items?limit=1&offset=1")
        @test length(page.items) == 1 && page.items[1].id == 2 && page.items[1].name == "b"
        @test (page.limit, page.offset) == (1, 1)
        @test occursin("\"tags\":[]", raw)
    end

    @testset "C2: an invalid body is a 422 naming the field" begin
        fresh()
        for (body, field) in [
            ("""{"name":""}""", "name"),
            (JSON3.write(Dict("name" => "x"^65)), "name"),
            ("""{"tags":[]}""", "name"),
            ("""{"name":"ok","tags":["1","2","3","4","5","6"]}""", "tags"),
            ("""{"name":"ok","tags":[1]}""", "tags"),
            ("""{"name":"ok","tags":"not-a-list"}""", "tags"),
            ("""{"name":1}""", "name"),
            ("""[1]""", "body"),
        ]
            s, b = call("POST", "/items", body)
            @test (s, code(b), names_field(b, field)) == (422, "validation_failed", true)
        end
        # 64 characters, not bytes: a multi-byte name at the limit is valid
        @test call("POST", "/items", JSON3.write(Dict("name" => "é"^64)))[1] == 201
    end

    @testset "C2: an invalid query or id is a 422 naming it" begin
        fresh()
        for (target, field) in [
            ("/items?limit=0", "limit"),
            ("/items?limit=101", "limit"),
            ("/items?offset=-1", "offset"),
            ("/items?limit=x", "limit"),
            ("/items/abc", "id"),
            ("/items/0", "id"),
        ]
            s, b = call("GET", target)
            @test (s, names_field(b, field)) == (422, true)
        end
    end

    @testset "C2: malformed JSON is a 422" begin
        fresh()
        s, b = call("POST", "/items", """{"name":""")
        @test (s, code(b)) == (422, "validation_failed")
    end

    @testset "C3: an unknown id is a 404 envelope with the request id" begin
        fresh()
        s, b = call("GET", "/items/999"; rid = "rid-404")
        @test s == 404
        @test b == JSON3.read(
            """{"error":{"code":"not_found","message":"item 999 not found","request_id":"rid-404"}}""",
        )
    end

    @testset "C3: an unknown route is a 404 envelope" begin
        fresh()
        s, b = call("GET", "/nope"; rid = "rid-nope")
        @test (s, code(b), b.error.request_id) == (404, "not_found", "rid-nope")
    end

    @testset "C3: a method the route does not take is an envelope" begin
        fresh()
        s, b = call("DELETE", "/health"; rid = "rid-method")
        @test s in (404, 405)
        @test b.error.request_id == "rid-method"
    end

    @testset "C3: an unhandled error is a 500 that hides the detail" begin
        _, lines = fresh()
        s, b, _, raw = call("GET", "/boom"; rid = "rid-boom")
        @test (s, code(b), b.error.request_id) == (500, "internal", "rid-boom")
        @test !occursin("secret detail", raw)
        @test any(l -> occursin("secret detail", l), lines)
        @test call("GET", "/health")[1] == 200
    end

    @testset "C3: a store failure is a 500 on every items route" begin
        _, lines = fresh(; store = BrokenStore())
        for (m, t, body) in [
            ("POST", "/items", """{"name":"x"}"""),
            ("GET", "/items/1", ""),
            ("GET", "/items", ""),
        ]
            s, b, _, raw = call(m, t, body)
            @test (s, code(b), occursin("store detail", raw)) == (500, "internal", false)
        end
        @test count(l -> occursin("store detail", l), lines) == 3
    end

    @testset "C4: the request id is echoed or generated" begin
        fresh()
        @test HTTP.header(call("GET", "/health"; rid = "abc-123")[3], "X-Request-ID") ==
              "abc-123"
        @test occursin(
            r"^[0-9a-f]{32}$",
            HTTP.header(call("GET", "/health")[3], "X-Request-ID"),
        )
    end

    @testset "C4: one JSON access-log line per request" begin
        _, lines = fresh()
        call("GET", "/items/42"; rid = "log-rid")
        mine = filter(l -> occursin("\"path\":\"/items/42\"", l), lines)
        @test length(mine) == 1
        @test occursin(
            r"^\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+\}$",
            mine[1],
        )
    end

    @testset "C5: per-route counter and histogram by template" begin
        fresh()
        call("GET", "/items/12345")
        raw = call("GET", "/metrics")[4]
        @test occursin(
            "\nhttp_requests_total{route=\"/items/{id}\",status=\"404\"} 1\n",
            raw,
        )
        @test occursin("\nhttp_request_duration_seconds_bucket{", raw)
        @test !occursin("route=\"/items/12345\"", raw)
    end

    @testset "C6: the greeting shapes /hello, and an empty one is refused" begin
        fresh(; env = Dict("GOLDEN_GREETING" => "hi there"))
        @test call("GET", "/hello")[2].message == "hi there"
        err = try
            OG.settings_from_env(Dict("GOLDEN_GREETING" => " "))
            nothing
        catch e
            e
        end
        @test err !== nothing && occursin(OG.EMPTY_GREETING, sprint(showerror, err))
    end

    @testset "C6: a backend without the integration packages is refused" begin
        @test !isempty(OG.missing_backends())   # the unit lane runs WITHOUT LibPQ: it never reaches the image
        err = try
            OG.store_from_env(Dict("GOLDEN_DATABASE_URL" => "postgresql://x"))
            nothing
        catch e
            e
        end
        @test err !== nothing && occursin(OG.WITHOUT_BACKENDS, sprint(showerror, err))
    end

    @testset "C7: the injected store serves the routes" begin
        store = OG.MemoryStore()
        OG.create!(store, "pre-seeded", ["di"])
        fresh(; store)
        @test call("GET", "/items/1")[2].name == "pre-seeded"
    end

    @testset "C8: /ready is 503 once draining, and closing closes the store" begin
        store = OG.MemoryStore()
        rt, _ = fresh(; store)
        @test call("GET", "/ready")[1] == 200
        OG.draining!(rt)
        s, b = call("GET", "/ready")
        @test (s, code(b)) == (503, "not_ready")
        OG.close!(rt)
        @test store.closed
    end

    @testset "C10: Oxygen's own OpenAPI document describes the routes" begin
        fresh()
        s, doc = call("GET", "/openapi.json")
        @test s == 200 && startswith(String(doc.openapi), "3.")
        @test haskey(doc.paths, Symbol("/items")) &&
              haskey(doc.paths, Symbol("/items/{id}"))
        @test haskey(doc.paths[Symbol("/items")], :post)
    end
end

# ── for real: main.jl in a child process ─────────────────────────────────────────────────────────────────────────
const PATH_DIR = dirname(@__DIR__)

free_port() = (s = listen(ip"127.0.0.1", 0); p = Int(getsockname(s)[2]); close(s); p)

function start(env::Dict{String,String} = Dict{String,String}())
    port = free_port()
    out = tempname()
    cmd = addenv(
        `$(Base.julia_cmd()) --project=$PATH_DIR $(joinpath(PATH_DIR, "main.jl"))`,
        "PORT" => string(port),
        env...,
    )
    proc = run(pipeline(cmd; stdout = out, stderr = out); wait = false)
    return (; port, out, proc)
end
output(s) = isfile(s.out) ? read(s.out, String) : ""
function get_status(port, path; timeout = 2)
    try
        HTTP.get(
            "http://127.0.0.1:$port$path";
            retry = false,
            status_exception = false,
            connect_timeout = timeout,
            readtimeout = timeout,
        ).status
    catch
        0
    end
end
function wait_ready(s; seconds = 180)
    deadline = time() + seconds
    while time() < deadline
        process_exited(s.proc) && return false
        get_status(s.port, "/ready") == 200 && return true
        sleep(0.25)
    end
    return false
end
function wait_exit(s; seconds = 60)
    deadline = time() + seconds
    while time() < deadline
        process_exited(s.proc) && return true
        sleep(0.1)
    end
    return false
end
stop!(s) = process_exited(s.proc) || kill(s.proc, Base.SIGKILL)

@testset "for real" begin
    @testset "C8: serves until stopped (SIGUSR2), then closes the store" begin
        s = start()
        try
            @test wait_ready(s)
            @test occursin("\"event\":\"started\"", output(s))
            kill(s.proc, 12)   # SIGUSR2: the image's STOPSIGNAL (Julia's runtime ends on SIGTERM without a hook)
            @test wait_exit(s)
            @test s.proc.exitcode == 0
            @test occursin("\"event\":\"store_closed\"", output(s))
        finally
            stop!(s)
        end
    end

    @testset "C6: startup refuses bad configuration and exits" begin
        for (k, v, says) in [
            ("GOLDEN_GREETING", " ", "GOLDEN_GREETING must not be empty"),
            (
                "GOLDEN_DATABASE_URL",
                "postgresql://x",
                "integration packages are not installed",
            ),
        ]
            s = start(Dict(k => v))
            try
                @test wait_exit(s; seconds = 180)
                @test s.proc.exitcode == 1
                @test occursin(says, output(s))
                @test !occursin("\"event\":\"started\"", output(s))
            finally
                stop!(s)
            end
        end
    end

    @testset "C8: a graceful stop drains an in-flight request before the store closes" begin
        gate = mktempdir()
        s = start(Dict("GOLDEN_TEST_ROUTES" => "1", "GOLDEN_SLOW_GATE" => gate))
        try
            @test wait_ready(s)
            slow = @async HTTP.get(
                "http://127.0.0.1:$(s.port)/slow";
                retry = false,
                status_exception = false,
                readtimeout = 60,
            )
            deadline = time() + 20
            while !isfile(joinpath(gate, "entered")) && time() < deadline
                sleep(0.05)
            end
            @test isfile(joinpath(gate, "entered"))
            kill(s.proc, 12)
            sleep(1)
            @test !occursin("store_closed", output(s))   # the store stays open while a request is in flight
            touch(joinpath(gate, "release"))
            r = fetch(slow)
            @test (r.status, String(r.body)) == (200, """{"done":true}""")
            @test wait_exit(s)
            @test occursin("store_closed", output(s))
        finally
            stop!(s)
        end
    end
end

if selfcheck
    @testset "selfcheck" begin
        @test false   # deliberate: proves Pkg.test() surfaces a failing @test as a non-zero exit
    end
end
